// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/texture_source_vk.h"

#include <cstddef>
#include <utility>

namespace impeller {

TextureSourceVK::TextureSourceVK(TextureDescriptor desc) : desc_(desc) {}

TextureSourceVK::~TextureSourceVK() = default;

const TextureDescriptor& TextureSourceVK::GetTextureDescriptor() const {
  return desc_;
}

std::shared_ptr<YUVConversionVK> TextureSourceVK::GetYUVConversion() const {
  return nullptr;
}

vk::ImageView TextureSourceVK::GetBaseMipImageView() const {
  return VK_NULL_HANDLE;
}

vk::ImageLayout TextureSourceVK::GetLayout() const {
  return layout_;
}

vk::ImageLayout TextureSourceVK::SetLayoutWithoutEncoding(
    vk::ImageLayout layout) const {
  const auto old_layout = layout_;
  layout_ = layout;
  return old_layout;
}

absl::Status TextureSourceVK::SetLayout(const BarrierVK& barrier) const {
  vk::Image image = GetImage();
  if (!image) {
    return absl::FailedPreconditionError("Texture image is null.");
  }
  const vk::ImageLayout old_layout =
      SetLayoutWithoutEncoding(barrier.new_layout);
  vk::ImageMemoryBarrier image_barrier;
  image_barrier.srcAccessMask = barrier.src_access;
  image_barrier.dstAccessMask = barrier.dst_access;
  image_barrier.oldLayout = old_layout;
  image_barrier.newLayout = barrier.new_layout;
  image_barrier.image = image;
  image_barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  image_barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  image_barrier.subresourceRange.aspectMask = ToImageAspectFlags(desc_.format);
  image_barrier.subresourceRange.baseMipLevel = barrier.base_mip_level;
  image_barrier.subresourceRange.levelCount =
      desc_.mip_count - barrier.base_mip_level;
  image_barrier.subresourceRange.baseArrayLayer = 0u;
  image_barrier.subresourceRange.layerCount = ToArrayLayerCount(desc_);

  barrier.cmd_buffer.pipelineBarrier(barrier.src_stage,  // src stage
                                     barrier.dst_stage,  // dst stage
                                     {},                 // dependency flags
                                     nullptr,            // memory barriers
                                     nullptr,            // buffer barriers
                                     image_barrier       // image barriers
  );

  return {};
}

bool FramebufferAttachmentVK::IsSameAttachment(
    const FramebufferAttachmentVK& other) const {
  // `owner_before` compares control blocks, so a released source never
  // matches a new one that happens to live at the same address.
  return mip_level == other.mip_level && slice == other.slice &&
         !source.expired() && !source.owner_before(other.source) &&
         !other.source.owner_before(source);
}

namespace {

bool IsSameAttachments(const FramebufferAttachmentsVK& a,
                       const FramebufferAttachmentsVK& b) {
  if (a.size() != b.size()) {
    return false;
  }
  for (size_t i = 0; i < a.size(); i++) {
    if (!a[i].IsSameAttachment(b[i])) {
      return false;
    }
  }
  return true;
}

bool HasReleasedAttachment(const FramebufferAttachmentsVK& attachments) {
  for (const FramebufferAttachmentVK& attachment : attachments) {
    if (attachment.source.expired()) {
      return true;
    }
  }
  return false;
}

/// Moves `item` to the back of `items`, past any element `matches`, and drops
/// the front elements past `max_size`.
template <typename T, typename Matches>
void StoreMostRecent(std::vector<T>& items,
                     T item,
                     const Matches& matches,
                     size_t max_size) {
  std::erase_if(items, matches);
  items.push_back(std::move(item));
  if (items.size() > max_size) {
    items.erase(items.begin(), items.begin() + static_cast<ptrdiff_t>(
                                                   items.size() - max_size));
  }
}

}  // namespace

const TextureSourceVK::CachedFrameDataEntry* TextureSourceVK::FindFrameData(
    const std::vector<CachedFrameDataEntry>& entries,
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice) {
  for (const auto& entry : entries) {
    if (entry.sample_count == sample_count && entry.mip_level == mip_level &&
        entry.slice == slice) {
      return &entry;
    }
  }
  return nullptr;
}

void TextureSourceVK::SetCachedFrameData(
    const FramebufferAndRenderPass& data,
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassDescriptionVK& description,
    const FramebufferAttachmentsVK& attachments) {
  Lock lock(frame_data_->mutex);
  CachedFrameDataEntry* entry = nullptr;
  for (auto& existing : frame_data_->entries) {
    if (existing.sample_count == sample_count &&
        existing.mip_level == mip_level && existing.slice == slice) {
      entry = &existing;
      break;
    }
  }
  if (!entry) {
    entry = &frame_data_->entries.emplace_back();
    entry->sample_count = sample_count;
    entry->mip_level = mip_level;
    entry->slice = slice;
  }
  if (data.render_pass) {
    StoreMostRecent(
        entry->render_passes,
        CachedRenderPass{.description = description,
                         .render_pass = data.render_pass},
        [&description](const CachedRenderPass& cached) {
          return cached.description == description;
        },
        kMaxCachedPerSubresource);
  }

  if (data.framebuffer) {
    // Framebuffers that view a released texture can never be matched again.
    StoreMostRecent(
        entry->framebuffers,
        CachedFramebuffer{.attachments = attachments,
                          .framebuffer = data.framebuffer},
        [&attachments](const CachedFramebuffer& cached) {
          return HasReleasedAttachment(cached.attachments) ||
                 IsSameAttachments(cached.attachments, attachments);
        },
        kMaxCachedPerSubresource);
  }
}

FramebufferAndRenderPass TextureSourceVK::GetCachedFrameData(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassDescriptionVK& description,
    const FramebufferAttachmentsVK& attachments) const {
  Lock lock(frame_data_->mutex);
  FramebufferAndRenderPass result;
  const CachedFrameDataEntry* entry =
      FindFrameData(frame_data_->entries, sample_count, mip_level, slice);
  if (!entry) {
    return result;
  }
  for (const CachedRenderPass& cached : entry->render_passes) {
    if (cached.description == description) {
      result.render_pass = cached.render_pass;
      break;
    }
  }
  for (const CachedFramebuffer& cached : entry->framebuffers) {
    if (IsSameAttachments(cached.attachments, attachments)) {
      result.framebuffer = cached.framebuffer;
      break;
    }
  }
  return result;
}

FramebufferAndRenderPass TextureSourceVK::GetCachedFrameData(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice) const {
  Lock lock(frame_data_->mutex);
  FramebufferAndRenderPass result;
  const CachedFrameDataEntry* entry =
      FindFrameData(frame_data_->entries, sample_count, mip_level, slice);
  if (!entry) {
    return result;
  }
  // The newest entries are at the back.
  if (!entry->framebuffers.empty()) {
    result.framebuffer = entry->framebuffers.back().framebuffer;
  }
  if (!entry->render_passes.empty()) {
    result.render_pass = entry->render_passes.back().render_pass;
  }
  return result;
}

}  // namespace impeller
