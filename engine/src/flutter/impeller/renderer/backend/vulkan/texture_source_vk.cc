// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/texture_source_vk.h"

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <utility>

namespace impeller {

namespace {

uint64_t NextTextureSourceID() {
  static std::atomic<uint64_t> next_id{1};
  return next_id.fetch_add(1, std::memory_order_relaxed);
}

}  // namespace

TextureSourceVK::TextureSourceVK(TextureDescriptor desc)
    : desc_(desc), unique_id_(NextTextureSourceID()) {}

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

namespace {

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

/// Returns the last element of `items` that `matches`, after moving it to the
/// back, or null if none does.
template <typename T, typename Matches>
T* UseMostRecent(std::vector<T>& items, const Matches& matches) {
  for (size_t i = items.size(); i-- > 0;) {
    if (matches(items[i])) {
      std::rotate(items.begin() + static_cast<ptrdiff_t>(i),
                  items.begin() + static_cast<ptrdiff_t>(i + 1), items.end());
      return &items.back();
    }
  }
  return nullptr;
}

}  // namespace

const TextureSourceVK::FrameDataCache::CachedFrameDataEntry*
TextureSourceVK::FrameDataCache::Find(SampleCount sample_count,
                                      uint32_t mip_level,
                                      uint32_t slice) const {
  for (const auto& entry : entries_) {
    if (entry.sample_count == sample_count && entry.mip_level == mip_level &&
        entry.slice == slice) {
      return &entry;
    }
  }
  return nullptr;
}

TextureSourceVK::FrameDataCache::CachedFrameDataEntry*
TextureSourceVK::FrameDataCache::Find(SampleCount sample_count,
                                      uint32_t mip_level,
                                      uint32_t slice) {
  return const_cast<CachedFrameDataEntry*>(
      static_cast<const FrameDataCache&>(*this).Find(sample_count, mip_level,
                                                     slice));
}

void TextureSourceVK::FrameDataCache::Set(
    const FramebufferAndRenderPass& data,
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassKeyVK& key,
    const FramebufferAttachmentsVK& attachments) {
  Lock lock(mutex_);
  CachedFrameDataEntry* entry = Find(sample_count, mip_level, slice);
  if (!entry) {
    entry = &entries_.emplace_back();
    entry->sample_count = sample_count;
    entry->mip_level = mip_level;
    entry->slice = slice;
  }
  if (data.render_pass) {
    StoreMostRecent(
        entry->render_passes,
        CachedRenderPass{.key = key, .render_pass = data.render_pass},
        [&key](const CachedRenderPass& cached) { return cached.key == key; },
        kMaxCachedPerSubresource);
  }

  if (data.framebuffer) {
    StoreMostRecent(
        entry->framebuffers,
        CachedFramebuffer{.attachments = attachments,
                          .framebuffer = data.framebuffer},
        [&attachments](const CachedFramebuffer& cached) {
          return cached.attachments == attachments;
        },
        kMaxCachedPerSubresource);
  }
}

FramebufferAndRenderPass TextureSourceVK::FrameDataCache::Get(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassKeyVK& key,
    const FramebufferAttachmentsVK& attachments) {
  Lock lock(mutex_);
  FramebufferAndRenderPass result;
  CachedFrameDataEntry* entry = Find(sample_count, mip_level, slice);
  if (!entry) {
    return result;
  }
  if (const CachedRenderPass* cached = UseMostRecent(
          entry->render_passes, [&key](const CachedRenderPass& cached) {
            return cached.key == key;
          })) {
    result.render_pass = cached->render_pass;
  }
  if (const CachedFramebuffer* cached = UseMostRecent(
          entry->framebuffers, [&attachments](const CachedFramebuffer& cached) {
            return cached.attachments == attachments;
          })) {
    result.framebuffer = cached->framebuffer;
  }
  return result;
}

FramebufferAndRenderPass TextureSourceVK::FrameDataCache::Get(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice) const {
  Lock lock(mutex_);
  FramebufferAndRenderPass result;
  const CachedFrameDataEntry* entry = Find(sample_count, mip_level, slice);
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

void TextureSourceVK::SetCachedFrameData(
    const FramebufferAndRenderPass& data,
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassKeyVK& key,
    const FramebufferAttachmentsVK& attachments) {
  frame_data_->Set(data, sample_count, mip_level, slice, key, attachments);
}

FramebufferAndRenderPass TextureSourceVK::GetCachedFrameData(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice,
    const RenderPassKeyVK& key,
    const FramebufferAttachmentsVK& attachments) {
  return frame_data_->Get(sample_count, mip_level, slice, key, attachments);
}

FramebufferAndRenderPass TextureSourceVK::GetCachedFrameData(
    SampleCount sample_count,
    uint32_t mip_level,
    uint32_t slice) const {
  return frame_data_->Get(sample_count, mip_level, slice);
}

}  // namespace impeller
