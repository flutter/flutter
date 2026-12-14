// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_EXTERNAL_TEXTURE_VK_IMPELLER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_EXTERNAL_TEXTURE_VK_IMPELLER_H_

#include <memory>

#include "flutter/display_list/geometry/dl_geometry_types.h"
#include "flutter/impeller/renderer/backend/vulkan/android/ahb_texture_source_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/context_vk.h"
#include "flutter/impeller/toolkit/egl/context.h"
#include "flutter/impeller/toolkit/egl/display.h"
#include "flutter/impeller/toolkit/egl/surface.h"
#include "flutter/impeller/toolkit/glvk/trampoline.h"
#include "flutter/shell/platform/android/surface_texture_external_texture.h"

namespace flutter {

//------------------------------------------------------------------------------
/// @brief      An external texture implementation for Vulkan that uses OpenGL
///             to Vulkan texture interop to read SurfaceTexture based image
///             data and render it into a Vulkan texture.
///
///             Unlike other zero-copy implementations, the OpenGL to Vulkan
///             texture interop has the additional overhead of one device-device
///             copy and allocates one offscreen texture. For this reason, one
///             of the "Image" based external texture implementations are a
///             recommended replacement for this class. For example
///             `ImageExternalTextureVKImpeller`.
///
///             This implementation is used only as a fallback during the
///             migration away from the SurfaceTexture based plugin APIs. For
///             more information about the plugin API migration, see
///             https://docs.flutter.dev/release/breaking-changes/android-surface-plugins.
///
/// @see        `ImageExternalTextureVKImpeller`
///
class SurfaceTextureExternalTextureVKImpeller final
    : public SurfaceTextureExternalTexture {
 public:
  SurfaceTextureExternalTextureVKImpeller(
      std::shared_ptr<impeller::ContextVK> context,
      int64_t id,
      const fml::jni::ScopedJavaGlobalRef<jobject>& surface_texture,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade);

  ~SurfaceTextureExternalTextureVKImpeller() override;

  SurfaceTextureExternalTextureVKImpeller(
      const SurfaceTextureExternalTextureVKImpeller&) = delete;

  SurfaceTextureExternalTextureVKImpeller& operator=(
      const SurfaceTextureExternalTextureVKImpeller&) = delete;

  //----------------------------------------------------------------------------
  /// @brief      Computes the size, in physical pixels, of the intermediate
  ///             texture that the SurfaceTexture contents are copied into.
  ///
  /// @param[in]  bounds  The bounds of the texture in local coordinates.
  /// @param[in]  matrix  The current canvas transform.
  ///
  /// @return     The transformed bounds' size, rounded to whole pixels, or an
  ///             empty size if the transformed bounds are not finite.
  ///
  static impeller::ISize ComputeTextureSize(const DlRect& bounds,
                                            const DlMatrix& matrix);

 private:
  std::shared_ptr<impeller::ContextVK> context_;
  std::shared_ptr<impeller::glvk::Trampoline> trampoline_;
  std::shared_ptr<impeller::AHBTextureSourceVK> cached_texture_source_;
  bool is_valid_ = false;

  // |SurfaceTextureExternalTexture|
  void ProcessFrame(PaintContext& context, const SkRect& bounds) override;

  // |SurfaceTextureExternalTexture|
  void Detach() override;

  // |SurfaceTextureExternalTexture|
  void DrawFrame(PaintContext& context,
                 const SkRect& bounds,
                 const DlImageSampling sampling) const override;

  // |SurfaceTextureExternalTexture|
  bool NeedsReprocess(const PaintContext& context,
                      const SkRect& bounds) const override;

  std::shared_ptr<impeller::AHBTextureSourceVK> GetCachedTextureSource(
      const std::shared_ptr<impeller::Context>& context,
      const impeller::ISize& size);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_EXTERNAL_TEXTURE_VK_IMPELLER_H_
