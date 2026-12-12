// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_VK_IMPELLER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_VK_IMPELLER_H_

#include <memory>

#include "flutter/fml/concurrent_message_loop.h"
#include "flutter/fml/macros.h"
#include "flutter/impeller/display_list/aiks_context.h"
#include "flutter/impeller/renderer/backend/vulkan/surface_context_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/swapchain/swapchain_vk.h"
#include "flutter/shell/platform/android/android_context_vk_impeller.h"
#include "flutter/shell/platform/android/external_view_embedder/surface_transaction_router.h"
#include "flutter/shell/platform/android/surface/android_native_window.h"
#include "flutter/shell/platform/android/surface/android_surface.h"
#include "shell/gpu/gpu_surface_vulkan_impeller.h"

namespace flutter {

class AndroidSurfaceVKImpeller : public AndroidSurface {
 public:
  AndroidSurfaceVKImpeller(
      const std::shared_ptr<AndroidContextVKImpeller>& android_context,
      std::shared_ptr<SurfaceTransactionRouter> transaction_router);

  ~AndroidSurfaceVKImpeller() override;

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
  std::shared_ptr<impeller::Context> GetImpellerContext() override;

  // |AndroidSurface|
  bool SetNativeWindow(
      fml::RefPtr<AndroidNativeWindow> window,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) override;

  //----------------------------------------------------------------------------
  /// @brief      Creates the AHB swapchain transaction factory for an Android
  ///             Vulkan surface.
  ///
  ///             When |transaction_router| is non-null and latched to
  ///             |SurfaceTransactionRouter::Route::kDirect|, the callback
  ///             returns a natively owned |SurfaceTransaction| tracked via
  ///             |SurfaceTransactionRouter::OnDirectFrameSubmitted| /
  ///             |OnDirectFrameCommitted| without calling into |jni_facade|.
  ///             Otherwise it borrows a Java-managed transaction via
  ///             |jni_facade->createTransaction|.
  ///
  static impeller::CreateTransactionCB MakeCreateTransactionCB(
      std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
      std::shared_ptr<SurfaceTransactionRouter> transaction_router);

 private:
  std::shared_ptr<impeller::SurfaceContextVK> surface_context_vk_;
  const std::shared_ptr<SurfaceTransactionRouter> transaction_router_;
  fml::RefPtr<AndroidNativeWindow> native_window_;
  bool is_valid_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(AndroidSurfaceVKImpeller);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_SURFACE_VK_IMPELLER_H_
