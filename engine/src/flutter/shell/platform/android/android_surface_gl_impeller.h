// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_GL_IMPELLER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_GL_IMPELLER_H_

#include <memory>
#include <string>
#include <string_view>

#include "flutter/fml/macros.h"
#include "flutter/impeller/renderer/context.h"
#include "flutter/shell/gpu/gpu_surface_gl_delegate.h"
#include "flutter/shell/platform/android/android_context_gl_impeller.h"
#include "flutter/shell/platform/android/surface/android_native_window.h"
#include "flutter/shell/platform/android/surface/android_surface.h"

namespace flutter {

/// Device properties used to decide whether the onscreen EGL context must be
/// cleared between frames. See |ShouldClearContextBetweenFrames|.
struct ClearContextBetweenFramesInputs {
  /// The value of `ro.build.version.sdk`, or 0 if unknown.
  int sdk_version = 0;
  /// The `GL_RENDERER` string of the Impeller OpenGL ES context.
  std::string_view gl_renderer;
  /// The value of `ro.board.platform`.
  std::string_view board_platform;
  /// The value of `ro.vendor.mediatek.platform`.
  std::string_view mediatek_platform;
};

//------------------------------------------------------------------------------
/// @brief      Whether the onscreen EGL context should be cleared at the end of
///             every frame to work around a driver crash.
///
///             On older devices running Android 10 or below with PowerVR Rogue
///             GE8xxx GPUs (e.g. MediaTek MT6739, MT6761, MT6762, MT6765,
///             MT8766 and Unisoc SC9863A), keeping the EGL context current on
///             the raster thread while the thread is idle triggers a crash
///             inside the system RenderThread's eglMakeCurrent call during
///             activity transitions or platform view rendering.
///
///             See:
///             https://github.com/flutter/flutter/issues/166248
///             https://github.com/flutter/flutter/issues/192230
///             https://github.com/flutter/flutter/issues/197723
///
bool ShouldClearContextBetweenFrames(
    const ClearContextBetweenFramesInputs& inputs);

//------------------------------------------------------------------------------
/// @brief      Returns the `GL_RENDERER` string of |context|, or an empty
///             string if |context| is null or not an OpenGL ES context.
///
std::string GetGLRendererString(
    const std::shared_ptr<impeller::Context>& context);

class AndroidSurfaceGLImpeller final : public GPUSurfaceGLDelegate,
                                       public AndroidSurface {
 public:
  explicit AndroidSurfaceGLImpeller(
      const std::shared_ptr<AndroidContextGLImpeller>& android_context);

  // |AndroidSurface|
  ~AndroidSurfaceGLImpeller() override;

  // |AndroidSurface|
  bool IsValid() const override;

  // |AndroidSurface|
  std::unique_ptr<Surface> CreateGPUSurface(
      GrDirectContext* gr_context) override;

  // |AndroidSurface|
  void TeardownOnScreenContext() override;

  // |AndroidSurface|
  bool OnScreenSurfaceResize(const DlISize& size) override;

  // |AndroidSurface|
  bool ResourceContextMakeCurrent() override;

  // |AndroidSurface|
  bool ResourceContextClearCurrent() override;

  // |AndroidSurface|
  bool SetNativeWindow(
      fml::RefPtr<AndroidNativeWindow> window,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) override;

  // |AndroidSurface|
  std::unique_ptr<Surface> CreateSnapshotSurface() override;

  // |AndroidSurface|
  std::shared_ptr<impeller::Context> GetImpellerContext() override;

  // |GPUSurfaceGLDelegate|
  std::unique_ptr<GLContextResult> GLContextMakeCurrent() override;

  // |GPUSurfaceGLDelegate|
  bool GLContextClearCurrent() override;

  // |GPUSurfaceGLDelegate|
  SurfaceFrame::FramebufferInfo GLContextFramebufferInfo() const override;

  // |GPUSurfaceGLDelegate|
  void GLContextSetDamageRegion(const std::optional<DlIRect>& region) override;

  // |GPUSurfaceGLDelegate|
  bool GLContextPresent(const GLPresentInfo& present_info) override;

  // |GPUSurfaceGLDelegate|
  GLFBOInfo GLContextFBO(GLFrameInfo frame_info) const override;

  // |GPUSurfaceGLDelegate|
  sk_sp<const GrGLInterface> GetGLInterface() const override;

 private:
  std::shared_ptr<AndroidContextGLImpeller> android_context_;
  std::unique_ptr<impeller::egl::Surface> onscreen_surface_;
  std::unique_ptr<impeller::egl::Surface> offscreen_surface_;
  fml::RefPtr<AndroidNativeWindow> native_window_;

  bool is_valid_ = false;
  std::optional<bool> should_clear_context_between_frames_;

  bool OnGLContextMakeCurrent();

  bool RecreateOnscreenSurfaceAndMakeOnscreenContextCurrent();

  FML_DISALLOW_COPY_AND_ASSIGN(AndroidSurfaceGLImpeller);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_GL_IMPELLER_H_
