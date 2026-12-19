// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_VULKAN_H_
#define FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_VULKAN_H_

#include <memory>

#include "flutter/common/graphics/texture.h"
#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/embedder/embedder_external_texture_frames.h"
#if IMPELLER_SUPPORTS_RENDERING
#include "impeller/renderer/backend/vulkan/context_vk.h"         // nogncheck
#include "impeller/renderer/backend/vulkan/texture_source_vk.h"  // nogncheck
#include "impeller/renderer/backend/vulkan/vk.h"                 // nogncheck
#include "impeller/renderer/backend/vulkan/yuv_conversion_vk.h"  // nogncheck
#endif  // IMPELLER_SUPPORTS_RENDERING
#include "third_party/skia/include/core/SkSize.h"

namespace flutter {

#if IMPELLER_SUPPORTS_RENDERING
class EmbedderExternalTextureSourceVulkan final
    : public impeller::TextureSourceVK {
 public:
  EmbedderExternalTextureSourceVulkan(
      const std::shared_ptr<impeller::Context>& context,
      const FlutterVulkanExternalTexture* embedder_desc);

  // |TextureSourceVK|
  ~EmbedderExternalTextureSourceVulkan() override;

  // |TextureSourceVK|
  impeller::vk::Image GetImage() const override;

  // |TextureSourceVK|
  impeller::vk::ImageView GetImageView() const override;

  // |TextureSourceVK|
  impeller::vk::ImageView GetRenderTargetView(
      uint32_t mip_level,
      uint32_t array_layer) const override;

  // |TextureSourceVK|
  bool IsValid() const override;

  // |TextureSourceVK|
  bool IsSwapchainImage() const override;

  // |TextureSourceVK|
  std::shared_ptr<impeller::YUVConversionVK> GetYUVConversion() const override;

 private:
  bool CreateTextureImageView(
      const impeller::vk::Device& device,
      const FlutterVulkanExternalTexture* embedder_desc,
      const std::shared_ptr<impeller::YUVConversionVK>& yuv_conversion_wrapper);
  impeller::TextureDescriptor ToTextureDescriptor(
      const FlutterVulkanExternalTexture* embedder_desc);
  std::shared_ptr<impeller::YUVConversionVK> CreateYUVConversion(
      const impeller::ContextVK& context,
      const FlutterVulkanExternalTexture* embedder_desc);
  std::shared_ptr<impeller::YUVConversionVK> yuv_conversion_ = {};
  bool needs_yuv_conversion_ = false;
  bool is_swapchain_image_ = false;
  bool is_valid_ = false;
  impeller::vk::Image texture_image_;
  impeller::vk::UniqueImageView texture_image_view_ = {};
  VoidCallback destruction_callback_ = nullptr;
  void* user_data_ = nullptr;
  EmbedderExternalTextureSourceVulkan(
      const EmbedderExternalTextureSourceVulkan&) = delete;
  EmbedderExternalTextureSourceVulkan& operator=(
      const EmbedderExternalTextureSourceVulkan&) = delete;
};
#endif  // IMPELLER_SUPPORTS_RENDERING

class EmbedderExternalTextureVulkan : public flutter::Texture {
 public:
  using ExternalTextureCallback = std::function<
      std::unique_ptr<FlutterVulkanExternalTexture>(int64_t, size_t, size_t)>;
  EmbedderExternalTextureVulkan(
      int64_t texture_identifier,
      const ExternalTextureCallback& callback,
      std::shared_ptr<EmbedderExternalTextureFrames> frames = nullptr);

  ~EmbedderExternalTextureVulkan();

 private:
  // The callback is owned by EmbedderExternalTextureResolver (itself owned
  // by EmbedderEngine). It is only invoked from Paint(), which only runs
  // while the engine is alive and the resolver exists, so the reference is
  // always valid when used.
  const ExternalTextureCallback& external_texture_callback_;

  sk_sp<DlImage> last_image_;
  // The frames marked available on this texture, with their damage.
  std::shared_ptr<EmbedderExternalTextureFrames> frames_;
  // The frame of |last_image_| and those before it.
  EmbedderExternalTextureFrames::History history_;

  sk_sp<DlImage> ResolveTexture(int64_t texture_id,
                                GrDirectContext* context,
                                impeller::AiksContext* aiks_context,
                                const SkISize& size);
  sk_sp<DlImage> ResolveTextureSkia(int64_t texture_id,
                                    GrDirectContext* context,
                                    const SkISize& size);
#if IMPELLER_SUPPORTS_RENDERING
  sk_sp<DlImage> ResolveTextureImpeller(int64_t texture_id,
                                        impeller::AiksContext* aiks_context,
                                        const SkISize& size);
#endif  // IMPELLER_SUPPORTS_RENDERING

  // |flutter::Texture|
  void Paint(PaintContext& context,
             const DlRect& bounds,
             bool freeze,
             const DlImageSampling sampling) override;

  // |flutter::Texture|
  void OnGrContextCreated() override;

  // |flutter::Texture|
  void OnGrContextDestroyed() override;

  // |flutter::Texture|
  void MarkNewFrameAvailable() override;

  // |flutter::Texture|
  std::optional<uint64_t> GetFrameId() const override;

  // |flutter::Texture|
  std::optional<Damage> GetDamageSince(uint64_t frame_id) const override;

  // |flutter::Texture|
  void OnTextureUnregistered() override;

  FML_DISALLOW_COPY_AND_ASSIGN(EmbedderExternalTextureVulkan);
};
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_VULKAN_H_
