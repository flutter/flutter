// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/swapchain/swapchain_vk.h"

#include "flutter/fml/trace_event.h"
#include "impeller/core/gpu_submission_tracker.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/fence_waiter_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/khr/khr_swapchain_vk.h"
#include "impeller/renderer/backend/vulkan/vk.h"

#if FML_OS_ANDROID
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_vk.h"
#endif  // FML_OS_ANDROID

namespace impeller {

std::shared_ptr<SwapchainVK> SwapchainVK::Create(
    const std::shared_ptr<Context>& context,
    vk::UniqueSurfaceKHR surface,
    const ISize& size,
    bool enable_msaa) {
  auto swapchain = std::shared_ptr<KHRSwapchainVK>(
      new KHRSwapchainVK(context, std::move(surface), size, enable_msaa));
  if (!swapchain->IsValid()) {
    VALIDATION_LOG << "Could not create valid swapchain.";
    return nullptr;
  }
  return swapchain;
}

#if FML_OS_ANDROID
std::shared_ptr<SwapchainVK> SwapchainVK::Create(
    const std::shared_ptr<Context>& context,
    ANativeWindow* p_window,
    const CreateTransactionCB& cb,
    bool enable_msaa) {
  TRACE_EVENT0("impeller", "CreateAndroidSwapchain");
  if (!context) {
    return nullptr;
  }

  android::NativeWindow window(p_window);
  if (!window.IsValid()) {
    return nullptr;
  }

  // Use AHB Swapchains if they are opted in.
  if (ContextVK::Cast(*context).GetShouldEnableSurfaceControlSwapchain() &&
      AHBSwapchainVK::IsAvailableOnPlatform()) {
    CreateTransactionCB callback =
        android_get_device_api_level() >= 34 ? cb : CreateTransactionCB({});
    auto surface_control = std::shared_ptr(
        android::SurfaceControl::Create(window.GetHandle(), "ImpellerSurface"));
    auto ahb_swapchain =
        std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(context,           //
                                                           surface_control,   //
                                                           callback,          //
                                                           window.GetSize(),  //
                                                           enable_msaa        //
                                                           ));

    if (ahb_swapchain->IsValid()) {
      return ahb_swapchain;
    } else {
      VALIDATION_LOG
          << "Could not create AHB swapchain. Falling back to KHR variant.";
    }
  }

  vk::AndroidSurfaceCreateInfoKHR surface_info;
  surface_info.setWindow(window.GetHandle());
  auto [result, surface] =
      ContextVK::Cast(*context).GetInstance().createAndroidSurfaceKHRUnique(
          surface_info);
  if (result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not create KHR Android Surface: "
                   << vk::to_string(result);
    return nullptr;
  }

  // Fallback to KHR swapchains if AHB swapchains aren't available.
  return Create(context, std::move(surface), window.GetSize(), enable_msaa);
}
#endif  // FML_OS_ANDROID

SwapchainVK::SwapchainVK() = default;

SwapchainVK::~SwapchainVK() = default;

std::shared_ptr<fml::ManualResetWaitableEvent> SubmitSwapchainCommandBuffer(
    const ContextVK& context,
    const vk::SubmitInfo& submit_info,
    PendingGpuSubmission submission) {
  auto fence_result = context.GetDevice().createFenceUnique({});
  if (fence_result.result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not create swapchain fence: "
                   << vk::to_string(fence_result.result);
    return nullptr;
  }
  struct SwapchainSubmissionState {
    PendingGpuSubmission submission;
    fml::ManualResetWaitableEvent event;
  };
  auto state = std::make_shared<SwapchainSubmissionState>();
  state->submission = std::move(submission);
  auto submit_callback = [&context, &submit_info](vk::Fence fence) {
    auto status = context.GetGraphicsQueue()->Submit(submit_info, fence);
    if (status != vk::Result::eSuccess) {
      VALIDATION_LOG << "Could not submit swapchain command buffer: "
                     << vk::to_string(status);
      return absl::Status(absl::StatusCode::kCancelled,
                          "Failed to submit swapchain command buffer.");
    }
    return absl::OkStatus();
  };
  auto status = context.GetFenceWaiter()->AddFence(
      std::move(fence_result.value), submit_callback, [state](bool) {
        state->submission.Complete();
        state->event.Signal();
      });
  if (!status.ok()) {
    return nullptr;
  }
  return std::shared_ptr<fml::ManualResetWaitableEvent>(state, &state->event);
}

}  // namespace impeller
