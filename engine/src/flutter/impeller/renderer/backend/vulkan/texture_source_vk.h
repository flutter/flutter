// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEXTURE_SOURCE_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEXTURE_SOURCE_VK_H_

#include <cstdint>
#include <memory>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/backend/vulkan/barrier_vk.h"
#include "impeller/renderer/backend/vulkan/formats_vk.h"
#include "impeller/renderer/backend/vulkan/shared_object_vk.h"
#include "impeller/renderer/backend/vulkan/vk.h"
#include "impeller/renderer/backend/vulkan/yuv_conversion_vk.h"
#include "third_party/abseil-cpp/absl/container/inlined_vector.h"
#include "third_party/abseil-cpp/absl/status/status.h"

namespace impeller {

class TextureSourceVK;

// These types should only be used by render_pass_vk.h
struct FramebufferAndRenderPass {
  SharedHandleVK<vk::Framebuffer> framebuffer = nullptr;
  SharedHandleVK<vk::RenderPass> render_pass = nullptr;
};

/// Everything a render pass is built from. These determine each attachment's
/// load and store ops and layouts, so a cached `VkRenderPass` is only reused
/// by a pass with an equal key.
struct RenderPassKeyVK {
  struct Attachment {
    /// The color attachment's bind point. Unused for depth and stencil.
    uint32_t index = 0u;
    PixelFormat format = PixelFormat::kUnknown;
    SampleCount sample_count = SampleCount::kCount1;
    LoadAction load_action = LoadAction::kDontCare;
    StoreAction store_action = StoreAction::kDontCare;
    /// The layout before the pass. Only a loading pass starts from it, so it
    /// is `eUndefined` otherwise.
    vk::ImageLayout initial_layout = vk::ImageLayout::eUndefined;

    bool operator==(const Attachment& other) const = default;
  };

  enum class DepthStencilKind : uint8_t {
    kNone,
    kDepthStencil,
    kStencil,
  };

  /// In bind point order. Building one for a single color attachment does not
  /// allocate.
  absl::InlinedVector<Attachment, 1> colors;
  Attachment depth_stencil;
  DepthStencilKind depth_stencil_kind = DepthStencilKind::kNone;
  bool is_swapchain = false;

  bool operator==(const RenderPassKeyVK& other) const = default;
};

/// One image view held by a framebuffer, identified by the texture source and
/// subresource it views.
///
/// Sources are identified by `TextureSourceVK::GetUniqueID`, which is never
/// reused, so once a source is released no entry can match it again, even if
/// a new texture is allocated at the same address.
struct FramebufferAttachmentVK {
  uint64_t source_id = 0u;
  uint32_t mip_level = 0u;
  uint32_t slice = 0u;

  bool operator==(const FramebufferAttachmentVK& other) const = default;
};

/// Every image view of a framebuffer, in attachment order. Building one for a
/// typical render target does not allocate.
using FramebufferAttachmentsVK =
    absl::InlinedVector<FramebufferAttachmentVK, 4>;

//------------------------------------------------------------------------------
/// @brief      Abstract base class that represents a vkImage and an
///             vkImageView.
///
///             This is intended to be used with an impeller::TextureVK. Example
///             implementations represent swapchain images, uploaded textures,
///             Android Hardware Buffer backend textures, etc...
///
class TextureSourceVK {
 public:
  virtual ~TextureSourceVK();

  //----------------------------------------------------------------------------
  /// @brief      Gets the texture descriptor for this image source.
  ///
  /// @warning    Texture descriptors from texture sources whose capabilities
  ///             are a superset of those that can be expressed with Vulkan
  ///             (like Android Hardware Buffer) are inferred. Stuff like size,
  ///             mip-counts, types is reliable. So use these descriptors as
  ///             advisory. Creating copies of texture sources from these
  ///             descriptors is usually not possible and  depends on the
  ///             allocator used.
  ///
  /// @return     The texture descriptor.
  ///
  const TextureDescriptor& GetTextureDescriptor() const;

  /// @brief      Returns whether the backing Vulkan image and views are still
  ///             valid. Returns false after context teardown invalidation.
  virtual bool IsValid() const { return true; }

  /// An ID that no other texture source in this process has or will have.
  uint64_t GetUniqueID() const { return unique_id_; }

  //----------------------------------------------------------------------------
  /// @brief      Get the image handle for this texture source.
  ///
  /// @return     The image.
  ///
  virtual vk::Image GetImage() const = 0;

  //----------------------------------------------------------------------------
  /// @brief      Retrieve the image view used for sampling/blitting/compute
  ///             with this texture source.
  ///
  /// @return     The image view.
  ///
  virtual vk::ImageView GetImageView() const = 0;

  //----------------------------------------------------------------------------
  /// @brief      Retrieve a view of this texture source covering only the base
  ///             mip level.
  ///
  ///             Only created on drivers that generate corrupt mip levels, and
  ///             only for textures that can be sampled. A null handle means
  ///             the view from `GetImageView` is the only one.
  ///
  /// @return     The base mip level view, or a null handle.
  ///
  virtual vk::ImageView GetBaseMipImageView() const;

  //----------------------------------------------------------------------------
  /// @brief      Retrieve the image view used to attach a specific
  ///             subresource of this texture as a render target.
  ///
  ///             The returned view covers a single mip level and a single
  ///             array layer (or cube map face), since attachment views cannot
  ///             span multiple levels or layers.
  ///
  /// @param[in]  mip_level    The mip level to attach.
  /// @param[in]  array_layer  The array layer or cube map face to attach.
  ///
  /// @return     The render target view.
  ///
  virtual vk::ImageView GetRenderTargetView(uint32_t mip_level,
                                            uint32_t array_layer) const = 0;

  //----------------------------------------------------------------------------
  /// @brief      Encodes the layout transition `barrier` to
  ///             `barrier.cmd_buffer` for the image.
  ///
  ///             The transition is from the layout stored via
  ///             `SetLayoutWithoutEncoding` to `barrier.new_layout`.
  ///
  /// @param[in]  barrier  The barrier.
  ///
  /// @return     If the layout transition was successfully made.
  ///
  absl::Status SetLayout(const BarrierVK& barrier) const;

  //----------------------------------------------------------------------------
  /// @brief      Store the layout of the image.
  ///
  ///             This just is bookkeeping on the CPU, to actually set the
  ///             layout use `SetLayout`.
  ///
  /// @param[in]  layout  The new layout.
  ///
  /// @return     The old layout.
  ///
  vk::ImageLayout SetLayoutWithoutEncoding(vk::ImageLayout layout) const;

  //----------------------------------------------------------------------------
  /// @brief      Get the last layout assigned to the TextureSourceVK.
  ///
  ///             This value is synchronized with the GPU via SetLayout so it
  ///             may not reflect the actual layout.
  ///
  /// @return     The last known layout of the texture source.
  ///
  vk::ImageLayout GetLayout() const;

  //----------------------------------------------------------------------------
  /// @brief      When sampling from textures whose formats are not known to
  ///             Vulkan, a custom conversion is necessary to setup custom
  ///             samplers. This accessor provides this conversion if one is
  ///             present. Most texture source have none.
  ///
  /// @return     The sampler conversion.
  ///
  virtual std::shared_ptr<YUVConversionVK> GetYUVConversion() const;

  //----------------------------------------------------------------------------
  /// @brief      Determines if swapchain image. That is, an image used as the
  ///             root render target.
  ///
  /// @return     Whether or not this is a swapchain image.
  ///
  virtual bool IsSwapchainImage() const = 0;

  // These methods should only be used by render_pass_vk.h

  /// Store the framebuffer and render pass used to render into the
  /// `(sample_count, mip_level, slice)` subresource of this texture.
  ///
  /// This is only called when this texture is being used as the resolve (or
  /// non-MSAA color) target of a render pass. The render pass is cached under
  /// `key` and the framebuffer under `attachments`, so each is only
  /// handed out again to a render pass it was made for.
  void SetCachedFrameData(const FramebufferAndRenderPass& data,
                          SampleCount sample_count,
                          uint32_t mip_level,
                          uint32_t slice,
                          const RenderPassKeyVK& key,
                          const FramebufferAttachmentsVK& attachments);

  /// Retrieve a cached framebuffer and render pass for a render pass into the
  /// `(sample_count, mip_level, slice)` subresource of this texture.
  ///
  /// The render pass is only returned if one was cached under an equal `key`,
  /// and the framebuffer only if one was cached for the same `attachments`.
  /// Either may be null on its own. A framebuffer can be used with any render
  /// pass whose key differs only in load and store ops and layouts, since
  /// those passes are compatible. What is returned
  /// becomes the most recently used entry.
  FramebufferAndRenderPass GetCachedFrameData(
      SampleCount sample_count,
      uint32_t mip_level,
      uint32_t slice,
      const RenderPassKeyVK& key,
      const FramebufferAttachmentsVK& attachments);

  /// Retrieve the framebuffer and render pass most recently stored for the
  /// `(sample_count, mip_level, slice)` subresource, or an empty
  /// `FramebufferAndRenderPass` if none was.
  ///
  /// Visible for testing.
  FramebufferAndRenderPass GetCachedFrameData(SampleCount sample_count,
                                              uint32_t mip_level = 0u,
                                              uint32_t slice = 0u) const;

 protected:
  class FrameDataCache final {
   public:
    FrameDataCache() = default;

    void Set(const FramebufferAndRenderPass& data,
             SampleCount sample_count,
             uint32_t mip_level,
             uint32_t slice,
             const RenderPassKeyVK& key,
             const FramebufferAttachmentsVK& attachments);

    FramebufferAndRenderPass Get(SampleCount sample_count,
                                 uint32_t mip_level,
                                 uint32_t slice,
                                 const RenderPassKeyVK& key,
                                 const FramebufferAttachmentsVK& attachments);

    FramebufferAndRenderPass Get(SampleCount sample_count,
                                 uint32_t mip_level,
                                 uint32_t slice) const;

    void Clear() {
      Lock lock(mutex_);
      entries_.clear();
    }

   private:
    struct CachedRenderPass {
      RenderPassKeyVK key;
      SharedHandleVK<vk::RenderPass> render_pass;
    };

    struct CachedFramebuffer {
      FramebufferAttachmentsVK attachments;
      SharedHandleVK<vk::Framebuffer> framebuffer;
    };

    struct CachedFrameDataEntry {
      SampleCount sample_count = SampleCount::kCount1;
      uint32_t mip_level = 0;
      uint32_t slice = 0;
      std::vector<CachedRenderPass> render_passes;
      std::vector<CachedFramebuffer> framebuffers;
    };

    /// How many render passes and how many framebuffers are kept per
    /// subresource. The least recently used one is dropped past this.
    static constexpr size_t kMaxCachedPerSubresource = 8u;

    /// Returns the cached entry for `(sample_count, mip_level, slice)`, or
    /// null if none exists. The returned pointer is valid only while `mutex_`
    /// remains held and `entries_` is not modified.
    const CachedFrameDataEntry* Find(SampleCount sample_count,
                                     uint32_t mip_level,
                                     uint32_t slice) const
        IPLR_REQUIRES(mutex_);
    CachedFrameDataEntry* Find(SampleCount sample_count,
                               uint32_t mip_level,
                               uint32_t slice) IPLR_REQUIRES(mutex_);

    mutable Mutex mutex_;
    // Linear-scanned because N is typically 1 and bounded by
    // `sample_counts * mip_count * layer_count` for the rare textures that
    // are rendered to across many subresources (e.g. a fully populated cube
    // mip chain).
    std::vector<CachedFrameDataEntry> entries_ IPLR_GUARDED_BY(mutex_);

    FrameDataCache(const FrameDataCache&) = delete;
    FrameDataCache& operator=(const FrameDataCache&) = delete;
  };

  const TextureDescriptor desc_;

  explicit TextureSourceVK(TextureDescriptor desc);

  /// Clear cached framebuffers and render passes before subclass members
  /// release their VkImageView or DeviceHolderVK references.
  void ResetFrameData() { frame_data_->Clear(); }

  std::weak_ptr<FrameDataCache> GetFrameDataCache() const {
    return frame_data_;
  }

 private:
  const uint64_t unique_id_;
  std::shared_ptr<FrameDataCache> frame_data_ =
      std::make_shared<FrameDataCache>();
  mutable vk::ImageLayout layout_ = vk::ImageLayout::eUndefined;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEXTURE_SOURCE_VK_H_
