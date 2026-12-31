// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <set>
#include <vector>

#include "fml/synchronization/count_down_latch.h"
#include "gtest/gtest.h"

#include "impeller/renderer/backend/vulkan/android/android_test_utils.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/fence_waiter_vk.h"
#include "impeller/renderer/backend/vulkan/gpu_tracer_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "impeller/renderer/backend/vulkan/texture_vk.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/toolkit/android/proc_table.h"
#include "impeller/toolkit/android/surface_control.h"

namespace impeller::android::testing {

using impeller::testing::GetMockVulkanFunctions;
using impeller::testing::MockVulkanContextBuilder;

class FakeSurfaceControl : public SurfaceControl {
 public:
  bool IsValid() const override { return valid; }

  ASurfaceControl* GetHandle() const override { return nullptr; }

  bool RemoveFromParent() const override { return true; }

  bool valid = true;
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
      instance_->apply_count_++;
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

  int apply_count() const { return apply_count_; }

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
  int apply_count_ = 0;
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
// Flush FenceWaiterVK with two sequential submits so the first batch's
// erased_entries cleanup (including released GPUProbes) has fully completed
// before assertions or subsequent wrap-around frames run.
static void FlushFenceWaiter(const std::shared_ptr<ContextVK>& context) {
  for (int i = 0; i < 2; ++i) {
    auto latch = std::make_shared<fml::CountDownLatch>(1u);
    auto flush_cmd = context->CreateCommandBuffer();
    ASSERT_TRUE(
        context->GetCommandQueue()
            ->Submit({flush_cmd},
                     [latch](CommandBuffer::Status) { latch->CountDown(); })
            .ok());
    latch->Wait();
  }
}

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

  // Render 3 frames and verify each onscreen command buffer records both start
  // and end timestamps and triggers query readback once its fence completes.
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
  FlushFenceWaiter(context);

  auto query_counts =
      impeller::testing::GetQueryPoolResultCounts(context->GetDevice());
  ASSERT_EQ(query_counts.size(), 3u);
  for (uint32_t count : query_counts) {
    EXPECT_EQ(count, 2u);
  }
}

TEST(AndroidAHBSwapchainTest, IdleSwapchainReleasesFinalCmdBufferProbe) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/true);

  auto const context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  ASSERT_TRUE(context->GetGPUTracer()->IsEnabled());

  // Present once on swapchain1, then leave it idle.
  auto surface_control1 = std::make_shared<FakeSurfaceControl>();
  auto swapchain1 = AHBSwapchainImplVK::Create(
      context, surface_control1, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(swapchain1, nullptr);
  ASSERT_TRUE(swapchain1->IsValid());
  auto drawable1 = swapchain1->AcquireNextDrawable();
  ASSERT_NE(drawable1, nullptr);
  auto cmd_buffer1 = context->CreateCommandBuffer();
  ASSERT_NE(cmd_buffer1, nullptr);
  swapchain1->AddFinalCommandBuffer(std::move(cmd_buffer1));
  ASSERT_TRUE(drawable1->Present());

  FlushFenceWaiter(context);
  EXPECT_EQ(
      impeller::testing::GetQueryPoolResultCounts(context->GetDevice()).size(),
      1u);

  // Present 17 frames on swapchain2 (exceeding kTraceStatesSize = 16).
  // If swapchain1 retained its final_cmd_buffer GPUProbe, wrapping back to
  // state 0 trips FML_DCHECK(state.pending_buffers == 0u).
  auto surface_control2 = std::make_shared<FakeSurfaceControl>();
  auto swapchain2 = AHBSwapchainImplVK::Create(
      context, surface_control2, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(swapchain2, nullptr);
  ASSERT_TRUE(swapchain2->IsValid());
  for (int i = 0; i < 17; ++i) {
    auto drawable2 = swapchain2->AcquireNextDrawable();
    ASSERT_NE(drawable2, nullptr);
    auto cmd_buffer2 = context->CreateCommandBuffer();
    ASSERT_NE(cmd_buffer2, nullptr);
    swapchain2->AddFinalCommandBuffer(std::move(cmd_buffer2));
    ASSERT_TRUE(drawable2->Present());
    FlushFenceWaiter(context);
  }
  EXPECT_EQ(
      impeller::testing::GetQueryPoolResultCounts(context->GetDevice()).size(),
      18u);
}

TEST(AndroidAHBSwapchainTest, UnsubmittedDrawableClosesFrameScope) {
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
  auto swapchain = AHBSwapchainImplVK::Create(
      context, surface_control, {}, {100, 100}, /*enable_msaa=*/false);
  ASSERT_NE(swapchain, nullptr);
  ASSERT_TRUE(swapchain->IsValid());

  // Acquire a drawable and drop it without calling Present().
  {
    auto dropped_drawable = swapchain->AcquireNextDrawable();
    ASSERT_NE(dropped_drawable, nullptr);
  }

  // Subsequent frame must still trace cleanly as a single 2-timestamp frame.
  auto drawable = swapchain->AcquireNextDrawable();
  ASSERT_NE(drawable, nullptr);
  auto cmd_buffer = context->CreateCommandBuffer();
  ASSERT_NE(cmd_buffer, nullptr);
  swapchain->AddFinalCommandBuffer(std::move(cmd_buffer));
  ASSERT_TRUE(drawable->Present());

  FlushFenceWaiter(context);
  EXPECT_EQ(impeller::testing::GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({2u}));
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
  EXPECT_FALSE(transactions.HasPendingTransactions());
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainRecyclesTextureWhenCallbackCompletes) {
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
  EXPECT_FALSE(transactions.HasPendingTransactions());
}

TEST(AndroidAHBSwapchainTest, AHBSwapchainFailedApplyRemovesInFlightTexture) {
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

TEST(AndroidAHBSwapchainTest, AHBSwapchainTracksOnscreenSubmissions) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/true);
  const auto context = MockVulkanContextBuilder()
                           .SetDeviceExtensions(kAndroidDeviceExtensions)
                           .Build();
  auto tracker = context->GetSubmissionTracker();
  ASSERT_NE(tracker, nullptr);
  EXPECT_EQ(tracker->LatestSubmission(), 0u);
  EXPECT_EQ(tracker->CompletedThrough(), 0u);

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // Frame 0: AddFinalCommandBuffer + Present() exercises
  // SubmitSignalForPresentReady and FenceWaiterVK async completion.
  auto frame0 = ahb_swapchain->AcquireNextDrawable();
  ASSERT_NE(frame0, nullptr);
  auto cmd0 = context->CreateCommandBuffer();
  ASSERT_NE(cmd0, nullptr);
  ahb_swapchain->AddFinalCommandBuffer(cmd0);
  EXPECT_EQ(tracker->LatestSubmission(), 1u);
  EXPECT_EQ(tracker->CompletedThrough(), 0u);
  EXPECT_TRUE(frame0->Present());

  // Presenting without AddFinalCommandBuffer while FenceWaiterVK is still
  // active must fail rather than reusing a stale final_cmd_buffer.
  auto frame1 = ahb_swapchain->AcquireNextDrawable();
  ASSERT_NE(frame1, nullptr);
  EXPECT_FALSE(frame1->Present());

  // Terminate drains all pending FenceWaiterVK callbacks deterministically.
  context->GetFenceWaiter()->Terminate();
  EXPECT_EQ(tracker->CompletedThrough(), 1u);

  // After FenceWaiterVK terminates, Present() fails cleanly and completes the
  // pending submission immediately.
  auto frame2 = ahb_swapchain->AcquireNextDrawable();
  ASSERT_NE(frame2, nullptr);
  auto cmd2 = context->CreateCommandBuffer();
  ASSERT_NE(cmd2, nullptr);
  ahb_swapchain->AddFinalCommandBuffer(cmd2);
  EXPECT_EQ(tracker->LatestSubmission(), 2u);
  EXPECT_EQ(tracker->CompletedThrough(), 1u);
  EXPECT_FALSE(frame2->Present());
  EXPECT_EQ(tracker->CompletedThrough(), 2u);

  // Destroying the swapchain before Present() completes any pending submission.
  auto frame3 = ahb_swapchain->AcquireNextDrawable();
  ASSERT_NE(frame3, nullptr);
  ahb_swapchain->AddFinalCommandBuffer(context->CreateCommandBuffer());
  EXPECT_EQ(tracker->LatestSubmission(), 3u);
  EXPECT_EQ(tracker->CompletedThrough(), 2u);
  ahb_swapchain.reset();
  EXPECT_EQ(tracker->CompletedThrough(), 3u);
}

TEST(AndroidAHBSwapchainTest, AHBSwapchainPresentFailureCompletesSubmission) {
  const auto context = MockVulkanContextBuilder()
                           .SetDeviceExtensions(kAndroidDeviceExtensions)
                           .Build();
  auto tracker = context->GetSubmissionTracker();
  ASSERT_NE(tracker, nullptr);

  auto surface_control = std::make_shared<FakeSurfaceControl>();
  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(
      new AHBSwapchainVK(context, surface_control, {}, {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  auto frame0 = ahb_swapchain->AcquireNextDrawable();
  ASSERT_NE(frame0, nullptr);
  ahb_swapchain->AddFinalCommandBuffer(context->CreateCommandBuffer());
  EXPECT_EQ(tracker->LatestSubmission(), 1u);
  EXPECT_EQ(tracker->CompletedThrough(), 0u);

  // Invalidating the surface control makes Present() fail before Queue::Submit,
  // which must immediately complete the pending submission.
  surface_control->valid = false;
  EXPECT_FALSE(frame0->Present());
  EXPECT_EQ(tracker->CompletedThrough(), 1u);
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainCanceledBorrowedPresentsRecycleTextureAndDoNotWedge) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();

  std::vector<uint64_t> published_handles;
  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      [&published_handles]() {
        return SurfaceTransaction(reinterpret_cast<ASurfaceTransaction*>(0x2),
                                  [&published_handles](uint64_t cancel_handle) {
                                    EXPECT_NE(cancel_handle, 0u);
                                    published_handles.push_back(cancel_handle);
                                    return true;
                                  });
      },
      {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // Present more than kMaxOutstandingPresents borrowed frames and cancel each
  // one before it is applied. Each cancellation must decrement the outstanding
  // present count and recycle the exact same texture back into the pool so
  // AcquireNextDrawable neither wedges nor drops-and-reallocates.
  constexpr uint64_t kFrames = kMaxOutstandingPresents + 5;
  std::set<const TextureSourceVK*> seen_textures;
  for (uint64_t i = 0; i < kFrames; ++i) {
    auto weak_texture = AcquireAndPresentFrame(context, ahb_swapchain);
    auto locked = weak_texture.lock();
    ASSERT_NE(locked, nullptr);
    seen_textures.insert(locked.get());
    locked.reset();
    ASSERT_EQ(published_handles.size(), i + 1);
    SurfaceTransaction::CancelUnapplied(published_handles.back());
    // Double cancel is a safe no-op.
    SurfaceTransaction::CancelUnapplied(published_handles.back());
  }
  EXPECT_EQ(seen_textures.size(), 1u);

  // Firing any registered fake OnComplete callbacks after cancellation must be
  // a safe no-op (no double-decrement or UAF).
  transactions.CompletePendingTransactions();

  // Subsequent frame reuses the same recycled texture cleanly.
  auto final_texture = AcquireAndPresentFrame(context, ahb_swapchain);
  auto final_locked = final_texture.lock();
  ASSERT_NE(final_locked, nullptr);
  EXPECT_EQ(seen_textures.count(final_locked.get()), 1u);
  final_locked.reset();
  SurfaceTransaction::CancelUnapplied(published_handles.back());

  ahb_swapchain.reset();
  context->Shutdown();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainCanceledBorrowedPresentImportsDuplicatedCloexecFence) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  std::vector<int> imported_fds;
  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetGetSemaphoreFdCallback(
              [](VkDevice, const VkSemaphoreGetFdInfoKHR*, int* pFd) {
                int fds[2] = {-1, -1};
                if (::pipe(fds) != 0) {
                  return VK_ERROR_OUT_OF_HOST_MEMORY;
                }
                ::close(fds[1]);
                *pFd = fds[0];
                return VK_SUCCESS;
              })
          .SetImportSemaphoreFdCallback(
              [&imported_fds](VkDevice,
                              const VkImportSemaphoreFdInfoKHR* info) {
                if (info && info->fd >= 0) {
                  const int flags = ::fcntl(info->fd, F_GETFD);
                  EXPECT_NE(flags, -1);
                  EXPECT_NE(flags & FD_CLOEXEC, 0);
                  imported_fds.push_back(info->fd);
                  ::close(info->fd);
                }
                return VK_SUCCESS;
              })
          .Build();

  std::vector<uint64_t> published_handles;
  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      [&published_handles]() {
        return SurfaceTransaction(reinterpret_cast<ASurfaceTransaction*>(0x2),
                                  [&published_handles](uint64_t cancel_handle) {
                                    published_handles.push_back(cancel_handle);
                                    return true;
                                  });
      },
      {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // Frame 0 exports a real FD; canceling recycles the texture with its
  // FD_CLOEXEC duplicate. Frame 1 acquires the same recycled texture and
  // imports that duplicated fence FD.
  auto weak0 = AcquireAndPresentFrame(context, ahb_swapchain);
  const TextureSourceVK* tex0 = weak0.lock().get();
  ASSERT_NE(tex0, nullptr);
  ASSERT_EQ(published_handles.size(), 1u);
  SurfaceTransaction::CancelUnapplied(published_handles.back());

  auto weak1 = AcquireAndPresentFrame(context, ahb_swapchain);
  EXPECT_EQ(weak1.lock().get(), tex0);
  EXPECT_EQ(imported_fds.size(), 1u);
  SurfaceTransaction::CancelUnapplied(published_handles.back());

  ahb_swapchain.reset();
  context->Shutdown();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainTeardownClosesDuplicatedFenceFDAndRetiresPendingHandle) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  // Use a pipe whose write end stays open only via the duplicated cancel_fence
  // FD inside AHBSwapchainImplVK; once the swapchain tears down, reading from
  // the read end must immediately observe EOF (0 bytes), proving every dup of
  // the write end was closed without leaking into the process-wide registry.
  int pipe_fds[2] = {-1, -1};
  ASSERT_EQ(::pipe(pipe_fds), 0);
  fml::UniqueFD read_end(pipe_fds[0]);
  int raw_write_end = pipe_fds[1];

  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetGetSemaphoreFdCallback(
              [&raw_write_end](VkDevice, const VkSemaphoreGetFdInfoKHR*,
                               int* pFd) {
                EXPECT_GE(raw_write_end, 0);
                *pFd = raw_write_end;
                raw_write_end = -1;
                return VK_SUCCESS;
              })
          .Build();

  std::vector<uint64_t> published_handles;
  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      [&published_handles]() {
        return SurfaceTransaction(reinterpret_cast<ASurfaceTransaction*>(0x2),
                                  [&published_handles](uint64_t cancel_handle) {
                                    published_handles.push_back(cancel_handle);
                                    return true;
                                  });
      },
      {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // Present a borrowed frame (simulating handoff to applyTransactionOnDraw) and
  // neither complete nor cancel it before tearing down the swapchain.
  auto weak_texture = AcquireAndPresentFrame(context, ahb_swapchain);
  ASSERT_EQ(published_handles.size(), 1u);
  // SetBuffer closed the original exported write FD, so only the swapchain's
  // duplicated cancel_fence keeps the pipe write end open. Make the read end
  // non-blocking and confirm EAGAIN while the swapchain is alive.
  ASSERT_EQ(::fcntl(read_end.get(), F_SETFL, O_NONBLOCK), 0);
  char buf = 0;
  EXPECT_EQ(::read(read_end.get(), &buf, 1), -1);
  EXPECT_EQ(errno, EAGAIN);

  // Destroy the swapchain without ever completing or canceling the transaction.
  ahb_swapchain.reset();
  EXPECT_TRUE(weak_texture.expired());
  // The read end now sees EOF (0 bytes): the duplicated fence FD is closed.
  EXPECT_EQ(::read(read_end.get(), &buf, 1), 0);

  // Late OnComplete and late CancelUnapplied after teardown are safe no-ops.
  transactions.CompletePendingTransactions();
  SurfaceTransaction::CancelUnapplied(published_handles.back());

  context->Shutdown();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainPresentFailsWithoutApplyingOrPublishingWhenFenceExportFails) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  bool fail_export = true;
  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kAndroidDeviceExtensions)
          .SetGetSemaphoreFdCallback(
              [&fail_export](VkDevice, const VkSemaphoreGetFdInfoKHR*,
                             int* pFd) {
                if (fail_export) {
                  return VK_ERROR_OUT_OF_HOST_MEMORY;
                }
                *pFd = -1;
                return VK_SUCCESS;
              })
          .Build();

  // 1. Owned (direct) transaction: Vulkan export failure must fail Present()
  // before SetContents / ASurfaceTransaction_apply so no unfenced buffer is
  // exposed, drop the texture, and allow subsequent frames to succeed.
  auto owned_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));
  ASSERT_TRUE(owned_swapchain->IsValid());

  auto weak_owned_failed = AcquireAndPresentFrame(context, owned_swapchain,
                                                  /*expect_present=*/false);
  EXPECT_EQ(transactions.apply_count(), 0);
  EXPECT_TRUE(weak_owned_failed.expired());

  fail_export = false;
  auto weak_owned_ok = AcquireAndPresentFrame(context, owned_swapchain,
                                              /*expect_present=*/true);
  EXPECT_EQ(transactions.apply_count(), 1);
  EXPECT_FALSE(weak_owned_ok.expired());
  transactions.CompletePendingTransactions();
  owned_swapchain.reset();

  // 2. Borrowed (platform) transaction: Vulkan export failure must fail
  // Present() before publication (zero published handles), drop the texture,
  // and allow subsequent frames to succeed.
  fail_export = true;
  std::vector<uint64_t> published_handles;
  auto borrowed_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      [&published_handles]() {
        return SurfaceTransaction(reinterpret_cast<ASurfaceTransaction*>(0x2),
                                  [&published_handles](uint64_t cancel_handle) {
                                    published_handles.push_back(cancel_handle);
                                    return true;
                                  });
      },
      {100, 100}, false));
  ASSERT_TRUE(borrowed_swapchain->IsValid());

  auto weak_borrowed_failed =
      AcquireAndPresentFrame(context, borrowed_swapchain,
                             /*expect_present=*/false);
  EXPECT_TRUE(published_handles.empty());
  EXPECT_TRUE(weak_borrowed_failed.expired());

  fail_export = false;
  auto weak_borrowed_ok = AcquireAndPresentFrame(context, borrowed_swapchain,
                                                 /*expect_present=*/true);
  EXPECT_EQ(published_handles.size(), 1u);
  EXPECT_FALSE(weak_borrowed_ok.expired());
  SurfaceTransaction::CancelUnapplied(published_handles.back());

  borrowed_swapchain.reset();
  context->Shutdown();
}

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainPublishFailureDecrementsOutstandingOnceAndRecyclesTexture) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .Build();

  bool fail_publish = true;
  std::vector<uint64_t> attempted_handles;
  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(),
      [&]() {
        return SurfaceTransaction(reinterpret_cast<ASurfaceTransaction*>(0x2),
                                  [&](uint64_t cancel_handle) {
                                    attempted_handles.push_back(cancel_handle);
                                    return !fail_publish;
                                  });
      },
      {100, 100}, false));
  ASSERT_TRUE(ahb_swapchain->IsValid());

  // More than kMaxOutstandingPresents consecutive publish failures must
  // return false from Present(), decrement outstanding_presents_ exactly once
  // (no underflow or wedging), and recycle the same texture cleanly.
  std::set<const TextureSourceVK*> seen_textures;
  for (uint64_t i = 0; i < kMaxOutstandingPresents + 5; ++i) {
    auto weak_tex = AcquireAndPresentFrame(context, ahb_swapchain,
                                           /*expect_present=*/false);
    auto locked = weak_tex.lock();
    ASSERT_NE(locked, nullptr);
    seen_textures.insert(locked.get());
    locked.reset();
    // Late CancelUnapplied on a publish-failed handle must be a no-op (not a
    // second decrement).
    SurfaceTransaction::CancelUnapplied(attempted_handles.back());
  }
  EXPECT_EQ(seen_textures.size(), 1u);

  // Subsequent successful publish reuses the recycled texture cleanly.
  fail_publish = false;
  auto weak_ok =
      AcquireAndPresentFrame(context, ahb_swapchain, /*expect_present=*/true);
  ASSERT_FALSE(weak_ok.expired());
  SurfaceTransaction::CancelUnapplied(attempted_handles.back());

  ahb_swapchain.reset();
  context->Shutdown();
}

}  // namespace impeller::android::testing
