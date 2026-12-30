// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_context_dynamic_impeller.h"

#include <android/api-level.h>
#include <sys/system_properties.h>
#include <cstdlib>
#include <memory>

#include "flutter/impeller/base/validation.h"
#include "shell/platform/android/android_rendering_selector.h"

namespace fs = std::filesystem;

namespace flutter {

namespace {

static const constexpr char* kAndroidHuawei = "android-huawei";

static constexpr const char* kBadSocs[] = {
    // Most Exynos Series SoC. These are SoCs that crash when using AHB imports.
    "exynos7870",  //
    "exynos7880",  //
    "exynos7872",  //
    "exynos7884",  //
    "exynos7885",  //
    "exynos7904",  //
    // Mongoose line.
    "exynos8890",  //
    "exynos8895",  //
    "exynos9609",  //
    "exynos9610",  //
    "exynos9611",  //
    "exynos9810",  //
    // `exynos9820` and `exynos9825` have graphical errors:
    // https://github.com/flutter/flutter/issues/171992.
    "exynos9820",  //
    "exynos9825",  //
    "rk30sdk"      // https://github.com/flutter/flutter/issues/183510
};

static bool IsDeviceEmulator() {
  char property[PROP_VALUE_MAX];

  __system_property_get("ro.hardware", property);
  std::string_view hardware_prop(property);
  if (hardware_prop == "goldfish" || hardware_prop == "ranchu" ||
      hardware_prop == "qemu") {
    return true;
  }

  __system_property_get("ro.product.model", property);
  std::string_view model_prop(property);
  if (model_prop.find("gphone") != std::string::npos) {
    return true;
  }

  if (::access("/dev/qemu_pipe", F_OK) == 0) {
    return true;
  }

  return false;
}

static bool IsKnownBadSOC(std::string_view hardware) {
  // TODO(jonahwilliams): if the list gets too long (> 16), convert
  // to a hash map first.
  for (const auto& board : kBadSocs) {
    if (strcmp(board, hardware.data()) == 0) {
      return true;
    }
  }
  return false;
}

static std::shared_ptr<AndroidContextVKImpeller>
GetActualRenderingAPIForImpeller(
    int api_level,
    const AndroidContext::ContextSettings& settings) {
  // Compared against the vendor partition's API level. Devices rarely rebuild
  // their vendor partition, so MediaTek devices that launched on API 31 keep
  // reporting it after OS updates. Many of those work with Vulkan, see
  // https://github.com/flutter/flutter/issues/193148. SoCs with known Vulkan
  // defects at this level are blocked by GPU in
  // |impeller::DriverInfoVK::IsKnownBadDriver|.
  constexpr int kMinimumAndroidApiLevelForMediaTekVulkan = 31;

  // have requisite features to support platform views.
  //
  // Even if this check returns true, Impeller may determine it cannot use
  // Vulkan for some other reason, such as a missing required extension or
  // feature. In these cases it will use OpenGLES.
  if (IsDeviceEmulator()) {
    // Avoid using Vulkan on known emulators.
    FML_LOG(INFO) << "Emulator detected, falling back to OpenGLES.";
    return nullptr;
  }

  char property[PROP_VALUE_MAX];
  __system_property_get("ro.com.google.clientidbase", property);
  if (strcmp(property, kAndroidHuawei) == 0) {
    // Avoid using Vulkan on Huawei as AHB imports do not
    // consistently work.
    FML_LOG(INFO) << "Huawei device detected (ro.com.google.clientidbase="
                  << kAndroidHuawei << "), falling back to OpenGLES.";
    return nullptr;
  }

  int vendor_api_level = api_level;
  if (__system_property_get("ro.vendor.build.version.sdk", property) > 0) {
    vendor_api_level = std::atoi(property);
  }

  if (vendor_api_level < kMinimumAndroidApiLevelForMediaTekVulkan &&
      __system_property_find("ro.vendor.mediatek.platform") != nullptr) {
    // Probably MediaTek. Avoid Vulkan if older than
    // kMinimumAndroidApiLevelForMediaTekVulkan to work around crashes when
    // importing AHB.
    __system_property_get("ro.vendor.mediatek.platform", property);
    FML_LOG(INFO) << "MediaTek vendor API level " << vendor_api_level
                  << " is below " << kMinimumAndroidApiLevelForMediaTekVulkan
                  << " (ro.vendor.mediatek.platform=" << property
                  << "), falling back to OpenGLES.";
    return nullptr;
  }

  __system_property_get("ro.product.board", property);
  if (IsKnownBadSOC(property)) {
    FML_LOG(INFO) << "Known bad SoC encountered (ro.product.board=" << property
                  << "), falling back to OpenGLES.";
    return nullptr;
  }

  // Determine if Vulkan is supported by creating a Vulkan context and
  // checking if it is valid.
  impeller::ScopedValidationDisable disable_validation;
  auto vulkan_backend = std::make_shared<AndroidContextVKImpeller>(
      AndroidContext::ContextSettings{
#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG
          .enable_validation = settings.enable_validation,
#else
          .enable_validation = false,
#endif  // FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG
          .enable_gpu_tracing = settings.enable_gpu_tracing,
          .enable_surface_control = settings.enable_surface_control,
          .impeller_flags = settings.impeller_flags,
      });
  if (!vulkan_backend->IsValid()) {
    FML_LOG(INFO)
        << "Could not create a Vulkan context, falling back to OpenGLES.";
    return nullptr;
  }
  return vulkan_backend;
}
}  // namespace

AndroidContextDynamicImpeller::AndroidContextDynamicImpeller(
    const AndroidContext::ContextSettings& settings,
    std::shared_ptr<fml::BasicTaskRunner> io_task_runner)
    : AndroidContext(AndroidRenderingAPI::kImpellerVulkan),
      settings_(settings),
      io_task_runner_(std::move(io_task_runner)) {}

AndroidContextDynamicImpeller::~AndroidContextDynamicImpeller() = default;

AndroidRenderingAPI AndroidContextDynamicImpeller::RenderingApi() const {
  // Block until the raster thread has chosen a backend. Without this, callers
  // on the platform thread can observe kImpellerAutoselect during startup.
  WaitForSetup();
  if (vk_context_) {
    return AndroidRenderingAPI::kImpellerVulkan;
  }
  if (gl_context_) {
    return AndroidRenderingAPI::kImpellerOpenGLES;
  }
  return AndroidRenderingAPI::kImpellerAutoselect;
}

std::shared_ptr<impeller::Context>
AndroidContextDynamicImpeller::GetImpellerContext() const {
  if (vk_context_) {
    return vk_context_->GetImpellerContext();
  }
  if (gl_context_) {
    return gl_context_->GetImpellerContext();
  }
  return nullptr;
}

std::shared_ptr<AndroidContextGLImpeller>
AndroidContextDynamicImpeller::GetGLContext() const {
  return gl_context_;
}

std::shared_ptr<AndroidContextVKImpeller>
AndroidContextDynamicImpeller::GetVKContext() const {
  return vk_context_;
}

void AndroidContextDynamicImpeller::SetupImpellerContext() {
  if (vk_context_ || gl_context_) {
    return;
  }
  // Recorded before the probe below, which is the slow part and therefore the
  // window in which a re-entrant |WaitForSetup| would deadlock. Wrapped in a
  // DCHECK so this bookkeeping compiles out of release builds along with the
  // assert that consumes it. The store always evaluates to true.
#ifdef FML_DCHECK_IS_ON
  setup_thread_id_.store(std::this_thread::get_id(), std::memory_order_relaxed);
#endif
  vk_context_ = GetActualRenderingAPIForImpeller(android_get_device_api_level(),
                                                 settings_);
  if (!vk_context_) {
    gl_context_ = std::make_shared<AndroidContextGLImpeller>(
        std::make_unique<impeller::egl::Display>(),
        settings_.enable_gpu_tracing, settings_.impeller_flags,
        io_task_runner_);
  }
  // The id is only meaningful while setup is in flight. Cleared before the
  // signal so a waiter can never observe a completed setup alongside a stale
  // id and trip the assert in |WaitForSetup| spuriously. After this point the
  // raster thread may freely call |RenderingApi|, which no longer blocks.
#ifdef FML_DCHECK_IS_ON
  setup_thread_id_.store(std::thread::id(), std::memory_order_relaxed);
#endif
  // Publish the backend selection to any thread blocked in |WaitForSetup|.
  setup_complete_.Signal();
}

void AndroidContextDynamicImpeller::WaitForSetup() const {
  // The thread performing setup cannot wait for setup to finish. Compiled out
  // of release builds.
#ifdef FML_DCHECK_IS_ON
  FML_DCHECK(setup_thread_id_.load(std::memory_order_relaxed) !=
             std::this_thread::get_id())
      << "Deadlock: the thread running SetupImpellerContext() called "
         "RenderingApi(), which waits on that same setup. Read GetGLContext() "
         "or GetVKContext() directly from the raster thread instead.";
#endif
  setup_complete_.Wait();
}

}  // namespace flutter
