// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_VK_H_

#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_impl_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/swapchain_vk.h"
#include "impeller/toolkit/android/native_window.h"
#include "impeller/toolkit/android/surface_control.h"
#include "impeller/toolkit/android/surface_transaction.h"

namespace impeller {

namespace android::testing {
FML_TEST_CLASS(AndroidAHBSwapchainTest, AHBSwapchainDtorCallsWaitIdle);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainNoFenceWaitAfterAcquireNextImageFailure);
FML_TEST_CLASS(AndroidAHBSwapchainTest, AHBSwapchainTracksOnscreenSubmissions);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainPresentFailureCompletesSubmission);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainTeardownReleasesVulkanResourcesWithPendingCallback);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainRecyclesTextureWhenCallbackCompletes);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainResizeReleasesOldTexturesWithPendingCallback);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainFailedApplyRemovesInFlightTexture);
FML_TEST_CLASS(AndroidAHBSwapchainTest,
               AHBSwapchainCanceledBorrowedPresentsRecycleTextureAndDoNotWedge);
FML_TEST_CLASS(
    AndroidAHBSwapchainTest,
    AHBSwapchainCanceledBorrowedPresentImportsDuplicatedCloexecFence);
FML_TEST_CLASS(
    AndroidAHBSwapchainTest,
    AHBSwapchainTeardownClosesDuplicatedFenceFDAndRetiresPendingHandle);
FML_TEST_CLASS(
    AndroidAHBSwapchainTest,
    AHBSwapchainPresentFailsWithoutApplyingOrPublishingWhenFenceExportFails);
FML_TEST_CLASS(
    AndroidAHBSwapchainTest,
    AHBSwapchainPublishFailureDecrementsOutstandingOnceAndRecyclesTexture);
}  // namespace android::testing

using CreateTransactionCB = std::function<android::SurfaceTransaction()>;

//------------------------------------------------------------------------------
/// @brief      The implementation of a swapchain that uses hardware buffers
///             presented to a given surface control on Android.
///
/// @warning    This swapchain implementation is not available on all Android
///             versions supported by Flutter. Perform the
///             `IsAvailableOnPlatform` check and fallback to KHR swapchains if
///             this type of swapchain cannot be created. The available building
///             blocks for these kinds of swapchains are only available on
///             Android API levels >= 29.
///
class AHBSwapchainVK final : public SwapchainVK {
 public:
  static bool IsAvailableOnPlatform();

  // |SwapchainVK|
  ~AHBSwapchainVK() override;

  AHBSwapchainVK(const AHBSwapchainVK&) = delete;

  AHBSwapchainVK& operator=(const AHBSwapchainVK&) = delete;

  // |SwapchainVK|
  bool IsValid() const override;

  // |SwapchainVK|
  std::unique_ptr<Surface> AcquireNextDrawable() override;

  // |SwapchainVK|
  vk::Format GetSurfaceFormat() const override;

  // |SwapchainVK|
  void UpdateSurfaceSize(const ISize& size) override;

  // |SwapchainVK|
  void AddFinalCommandBuffer(
      std::shared_ptr<CommandBuffer> cmd_buffer) const override;

 private:
  friend class SwapchainVK;
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainDtorCallsWaitIdle);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainNoFenceWaitAfterAcquireNextImageFailure);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainTracksOnscreenSubmissions);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainPresentFailureCompletesSubmission);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainTeardownReleasesVulkanResourcesWithPendingCallback);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainRecyclesTextureWhenCallbackCompletes);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainResizeReleasesOldTexturesWithPendingCallback);
  FML_FRIEND_TEST(android::testing::AndroidAHBSwapchainTest,
                  AHBSwapchainFailedApplyRemovesInFlightTexture);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainCanceledBorrowedPresentsRecycleTextureAndDoNotWedge);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainCanceledBorrowedPresentImportsDuplicatedCloexecFence);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainTeardownClosesDuplicatedFenceFDAndRetiresPendingHandle);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainPresentFailsWithoutApplyingOrPublishingWhenFenceExportFails);
  FML_FRIEND_TEST(
      android::testing::AndroidAHBSwapchainTest,
      AHBSwapchainPublishFailureDecrementsOutstandingOnceAndRecyclesTexture);

  std::weak_ptr<Context> context_;
  std::shared_ptr<android::SurfaceControl> surface_control_;
  const bool enable_msaa_;
  CreateTransactionCB cb_;
  std::shared_ptr<AHBSwapchainImplVK> impl_;

  explicit AHBSwapchainVK(
      const std::shared_ptr<Context>& context,
      const std::shared_ptr<android::SurfaceControl>& surface_control,
      const CreateTransactionCB& cb,
      const ISize& size,
      bool enable_msaa);
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_VK_H_
