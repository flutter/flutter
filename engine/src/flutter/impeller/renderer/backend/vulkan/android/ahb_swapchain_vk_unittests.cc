// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <unistd.h>

#include <algorithm>
#include <vector>

#include "gtest/gtest.h"

#include "impeller/renderer/backend/vulkan/android/android_test_utils.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/gpu_tracer_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "impeller/renderer/backend/vulkan/texture_vk.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/toolkit/android/hardware_buffer.h"
#include "impeller/toolkit/android/proc_table.h"
#include "impeller/toolkit/android/surface_control.h"

namespace impeller::android::testing {

using impeller::testing::GetMockVulkanFunctions;
using impeller::testing::MockVulkanContextBuilder;

class FakeSurfaceControl : public SurfaceControl {
 public:
  bool IsValid() const override { return true; }

  ASurfaceControl* GetHandle() const override { return nullptr; }

  bool RemoveFromParent() const override { return true; }
};

// The completion callback registered on a fake transaction.
struct TransactionCallback {
  void* context = nullptr;
  ASurfaceTransaction_OnComplete func = nullptr;
};

// Replaces the `ASurfaceTransaction` procs with fakes while in scope. If
// `complete_on_apply` is false, completion callbacks are held until
// `CompletePendingTransactions` is called.
class ScopedFakeSurfaceTransactions {
 public:
  explicit ScopedFakeSurfaceTransactions(bool complete_on_apply)
      : table_(GetMutableProcTable()),
        create_(table_.ASurfaceTransaction_create.proc),
        delete_(table_.ASurfaceTransaction_delete.proc),
        set_buffer_(table_.ASurfaceTransaction_setBuffer.proc),
        set_on_complete_(table_.ASurfaceTransaction_setOnComplete.proc),
        apply_(table_.ASurfaceTransaction_apply.proc),
        get_fence_(
            table_.ASurfaceTransactionStats_getPreviousReleaseFenceFd.proc),
        complete_on_apply_(complete_on_apply) {
    instance_ = this;

    table_.ASurfaceTransaction_create.proc = []() -> ASurfaceTransaction* {
      return reinterpret_cast<ASurfaceTransaction*>(0x1);
    };
    table_.ASurfaceTransaction_delete.proc = [](ASurfaceTransaction*) {};
    table_.ASurfaceTransaction_setBuffer.proc = [](auto*, auto*, auto*,
                                                   int acquire_fence_fd) {
      if (acquire_fence_fd >= 0) {
        ::close(acquire_fence_fd);
      }
    };
    table_.ASurfaceTransaction_setOnComplete.proc =
        [](ASurfaceTransaction*, void* ctx, ASurfaceTransaction_OnComplete fn) {
          instance_->pending_.push_back({ctx, fn});
        };
    table_.ASurfaceTransaction_apply.proc = [](ASurfaceTransaction*) {
      if (instance_->complete_on_apply_) {
        instance_->CompletePendingTransactions();
      }
    };
    table_.ASurfaceTransactionStats_getPreviousReleaseFenceFd.proc =
        [](auto*, auto*) -> int { return -1; };
  }

  ~ScopedFakeSurfaceTransactions() {
    // The callbacks own their context, so invoke any that are still pending.
    CompletePendingTransactions();
    table_.ASurfaceTransaction_create.proc = create_;
    table_.ASurfaceTransaction_delete.proc = delete_;
    table_.ASurfaceTransaction_setBuffer.proc = set_buffer_;
    table_.ASurfaceTransaction_setOnComplete.proc = set_on_complete_;
    table_.ASurfaceTransaction_apply.proc = apply_;
    table_.ASurfaceTransactionStats_getPreviousReleaseFenceFd.proc = get_fence_;
    instance_ = nullptr;
  }

  ScopedFakeSurfaceTransactions(const ScopedFakeSurfaceTransactions&) = delete;

  ScopedFakeSurfaceTransactions& operator=(
      const ScopedFakeSurfaceTransactions&) = delete;

  bool HasPendingTransactions() const { return !pending_.empty(); }

  void CompletePendingTransactions() {
    std::vector<TransactionCallback> pending;
    pending.swap(pending_);
    for (const TransactionCallback& callback : pending) {
      callback.func(callback.context,
                    reinterpret_cast<ASurfaceTransactionStats*>(0x1));
    }
  }

 private:
  // The fake procs are plain function pointers, so they reach the active
  // instance through this pointer.
  static inline ScopedFakeSurfaceTransactions* instance_ = nullptr;

  ProcTable& table_;
  decltype(&ASurfaceTransaction_create) create_;
  decltype(&ASurfaceTransaction_delete) delete_;
  decltype(&ASurfaceTransaction_setBuffer) set_buffer_;
  decltype(&ASurfaceTransaction_setOnComplete) set_on_complete_;
  decltype(&ASurfaceTransaction_apply) apply_;
  decltype(&ASurfaceTransactionStats_getPreviousReleaseFenceFd) get_fence_;
  const bool complete_on_apply_;
  std::vector<TransactionCallback> pending_;
};

std::weak_ptr<const TextureSourceVK> AcquireAndPresentFrame(
    const std::shared_ptr<ContextVK>& context,
    const std::shared_ptr<AHBSwapchainVK>& swapchain,
    bool expect_present = true) {
  auto surface = swapchain->AcquireNextDrawable();
  EXPECT_TRUE(surface);
  if (!surface) {
    return {};
  }
  std::weak_ptr<const TextureSourceVK> weak_texture =
      TextureVK::Cast(*surface->GetRenderTarget().GetRenderTargetTexture())
          .GetTextureSource();
  auto cmd_buffer = context->CreateCommandBuffer();
  EXPECT_TRUE(cmd_buffer);
  swapchain->AddFinalCommandBuffer(std::move(cmd_buffer));
  EXPECT_EQ(surface->Present(), expect_present);
  surface.reset();
  return weak_texture;
}
TEST(AndroidAHBSwapchainTest,
     AHBSwapchainNoFenceWaitAfterAcquireNextImageFailure) {
  bool wait_for_fences_called = false;
  auto const context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetAcquireNextImageCallback(
              [](VkDevice, VkSwapchainKHR, uint64_t, VkSemaphore, VkFence,
                 uint32_t*) -> VkResult { return VK_ERROR_SURFACE_LOST_KHR; })
          .SetWaitForFencesCallback([&](VkDevice, uint32_t, const VkFence*,
                                        VkBool32, uint64_t) -> VkResult {
            wait_for_fences_called = true;
            return VK_SUCCESS;
          })
          .Build();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));

  // Acquire a drawable but do not present it.
  auto image = ahb_swapchain->AcquireNextDrawable();
  EXPECT_TRUE(image);

  // Call AcquireNextDrawable again.  vkWaitForFences should not be called
  // because no command was submitted and no fences are pending.
  ahb_swapchain->AcquireNextDrawable();
  EXPECT_FALSE(wait_for_fences_called);
}

TEST(AndroidAHBSwapchainTest, AHBSwapchainDtorCallsWaitIdle) {
  const auto context = MockVulkanContextBuilder()
                           .SetDeviceExtensions(kAndroidDeviceExtensions)
                           .Build();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));

  ahb_swapchain.reset();

  auto called_functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_NE(std::find(called_functions->begin(), called_functions->end(),
                      "vkDeviceWaitIdle"),
            called_functions->end());
}

#ifdef IMPELLER_DEBUG
TEST(AndroidAHBSwapchainTest, TracesOnscreenCommandBufferStartAndEnd) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/true);

  auto const context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  ASSERT_TRUE(context->GetGPUTracer()->IsEnabled());

  auto surface_control = std::make_shared<FakeSurfaceControl>();
  auto ahb_swapchain = AHBSwapchainImplVK::Create(
      context, surface_control, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(ahb_swapchain, nullptr);
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // Render 3 frames so the first frame's synchronizer slot
  // (kMaxFramesInFlight == 2) is reused and its GPUProbe completes.
  for (size_t i = 0; i < 3u; ++i) {
    auto drawable = ahb_swapchain->AcquireNextDrawable();
    ASSERT_NE(drawable, nullptr);

    auto command_buffer = context->CreateCommandBuffer();
    ASSERT_NE(command_buffer, nullptr);
    VkCommandBuffer vk_cmd_buffer =
        CommandBufferVK::Cast(*command_buffer).GetCommandBuffer();

    auto render_pass =
        command_buffer->CreateRenderPass(drawable->GetRenderTarget());
    ASSERT_NE(render_pass, nullptr);
    ASSERT_TRUE(render_pass->EncodeCommands());

    ahb_swapchain->AddFinalCommandBuffer(command_buffer);
    command_buffer.reset();

    ASSERT_TRUE(drawable->Present());

    const auto& stages =
        impeller::testing::GetRecordedTimestamps(vk_cmd_buffer);
    ASSERT_EQ(stages.size(), 2u);
    EXPECT_EQ(stages[0], VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT);
    EXPECT_EQ(stages[1], VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT);
  }

  ahb_swapchain.reset();

  auto query_counts =
      impeller::testing::GetQueryPoolResultCounts(context->GetDevice());
  ASSERT_EQ(query_counts.size(), 3u);
  for (uint32_t count : query_counts) {
    EXPECT_EQ(count, 2u);
  }
}
#endif  // IMPELLER_DEBUG

// Renders an empty frame into the next drawable of the swapchain and presents
// it. Returns false if no drawable could be acquired.
static bool RenderAndPresentFrame(const std::shared_ptr<ContextVK>& context,
                                  AHBSwapchainImplVK& swapchain) {
  auto drawable = swapchain.AcquireNextDrawable();
  if (!drawable) {
    return false;
  }
  auto command_buffer = context->CreateCommandBuffer();
  auto render_pass =
      command_buffer->CreateRenderPass(drawable->GetRenderTarget());
  EXPECT_TRUE(render_pass->EncodeCommands());
  swapchain.AddFinalCommandBuffer(command_buffer);
  command_buffer.reset();
  EXPECT_TRUE(drawable->Present());
  return true;
}

// Regression test for https://github.com/flutter/flutter/issues/197221.
TEST(AndroidAHBSwapchainTest, StopsAcquiringAtMaxOutstandingPresents) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto const context = MockVulkanContextBuilder()
                           .SetDeviceExtensions(kAndroidDeviceExtensions)
                           .Build();
  auto surface_control = std::make_shared<FakeSurfaceControl>();
  auto swapchain = AHBSwapchainImplVK::Create(
      context, surface_control, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(swapchain, nullptr);

  // None of the transactions for these presents complete.
  for (size_t i = 0; i < kMaxOutstandingPresents; ++i) {
    ASSERT_TRUE(RenderAndPresentFrame(context, *swapchain));
  }

  // No more drawables are handed out, so no more images are allocated.
  EXPECT_EQ(swapchain->AcquireNextDrawable(), nullptr);
  EXPECT_EQ(swapchain->AcquireNextDrawable(), nullptr);

  // Once the transactions complete, drawables are handed out again.
  transactions.CompletePendingTransactions();
  EXPECT_TRUE(RenderAndPresentFrame(context, *swapchain));
}

TEST(AndroidAHBSwapchainTest, KeepsAcquiringWhilePresentsComplete) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/true);

  auto const context = MockVulkanContextBuilder()
                           .SetDeviceExtensions(kAndroidDeviceExtensions)
                           .Build();
  auto surface_control = std::make_shared<FakeSurfaceControl>();
  auto swapchain = AHBSwapchainImplVK::Create(
      context, surface_control, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(swapchain, nullptr);

  for (size_t i = 0; i < 2 * kMaxOutstandingPresents; ++i) {
    ASSERT_TRUE(RenderAndPresentFrame(context, *swapchain));
  }
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainTeardownReleasesVulkanResourcesWithPendingCallback) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }

  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();
  const vk::Device device = context->GetDevice();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));

  auto weak_texture = AcquireAndPresentFrame(context, ahb_swapchain);

  ASSERT_TRUE(transactions.HasPendingTransactions());
  ASSERT_FALSE(weak_texture.expired());

  // Destroy the swapchain before SurfaceFlinger invokes the transaction
  // completion callback. All Vulkan child objects owned by AHBTextureSourceVK
  // must be destroyed before vkDestroyDevice runs during context shutdown.
  ahb_swapchain.reset();
  EXPECT_TRUE(weak_texture.expired());

  context->Shutdown();

  auto called_functions = GetMockVulkanFunctions(device);
  EXPECT_EQ(std::count(called_functions->begin(), called_functions->end(),
                       "vkDestroyImage"),
            2);
  EXPECT_EQ(std::count(called_functions->begin(), called_functions->end(),
                       "vkDestroyImageView"),
            3);

  context.reset();

  // Invoking the retained completion callback after swapchain and context
  // teardown should safely no-op.
  transactions.CompletePendingTransactions();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainRecyclesTextureWhenCallbackCompletes) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }

  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();
  const vk::Device device = context->GetDevice();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));

  // Present two frames and fire each completion callback while the swapchain is
  // alive. The second completion displaces the first texture from
  // currently_displayed_texture_ and recycles it into the pool.
  for (int i = 0; i < 2; ++i) {
    AcquireAndPresentFrame(context, ahb_swapchain);

    ASSERT_TRUE(transactions.HasPendingTransactions());
    transactions.CompletePendingTransactions();
  }

  auto called_before = GetMockVulkanFunctions(device);
  const auto create_image_count_before =
      std::count(called_before->begin(), called_before->end(), "vkCreateImage");

  auto recycled_surface = ahb_swapchain->AcquireNextDrawable();
  ASSERT_TRUE(recycled_surface);

  auto called_after = GetMockVulkanFunctions(device);
  const auto create_image_count_after =
      std::count(called_after->begin(), called_after->end(), "vkCreateImage");
  EXPECT_EQ(create_image_count_after, create_image_count_before);

  recycled_surface.reset();
  ahb_swapchain.reset();
  context->Shutdown();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainResizeReleasesOldTexturesWithPendingCallback) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }

  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));

  auto weak_texture = AcquireAndPresentFrame(context, ahb_swapchain);

  ASSERT_TRUE(transactions.HasPendingTransactions());
  ASSERT_FALSE(weak_texture.expired());

  // Resizing replaces the swapchain impl and must release the old impl's
  // in-flight AHB texture immediately, even with the callback still pending.
  ahb_swapchain->UpdateSurfaceSize({200, 200});
  EXPECT_TRUE(weak_texture.expired());

  ahb_swapchain.reset();
  context->Shutdown();
  context.reset();

  transactions.CompletePendingTransactions();
}

TEST(AndroidAHBSwapchainTest, AHBSwapchainFailedApplyRemovesInFlightTexture) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }

  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      []() { return SurfaceTransaction(nullptr, {}); }, {100, 100}, false));

  auto weak_texture =
      AcquireAndPresentFrame(context, ahb_swapchain, /*expect_present=*/false);

  EXPECT_TRUE(weak_texture.expired());

  ahb_swapchain.reset();
  context->Shutdown();
}

}  // namespace impeller::android::testing
