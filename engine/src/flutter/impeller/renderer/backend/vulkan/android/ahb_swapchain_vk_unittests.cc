// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <functional>
#include <thread>
#include <vector>

#include "fml/synchronization/count_down_latch.h"
#include "fml/synchronization/waitable_event.h"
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
      if (instance_->complete_on_apply_) {
        instance_->CompletePendingTransactions();
      }
    };
    table_.ASurfaceTransactionStats_getPreviousReleaseFenceFd.proc =
        [](auto*, auto*) -> int {
      if (instance_->get_fence_hook_) {
        return instance_->get_fence_hook_();
      }
      return -1;
    };
  }

  ~ScopedFakeSurfaceTransactions() {
    get_fence_hook_ = nullptr;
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

  void SetGetPreviousReleaseFenceHook(std::function<int()> hook) {
    get_fence_hook_ = std::move(hook);
  }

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
  std::function<int()> get_fence_hook_;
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

TEST(AndroidAHBSwapchainTest,
     AHBSwapchainTeardownWaitsForInFlightBinderCallback) {
  ScopedFakeSurfaceTransactions transactions(/*complete_on_apply=*/false);

  std::atomic<bool> saw_swapchain_wait_idle = false;
  std::thread::id wait_idle_thread_id;
  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kAndroidDeviceExtensions)
                     .SetDeviceWaitIdleCallback([&](VkDevice) -> VkResult {
                       if (!saw_swapchain_wait_idle.exchange(
                               true, std::memory_order_acq_rel)) {
                         wait_idle_thread_id = std::this_thread::get_id();
                       }
                       return VK_SUCCESS;
                     })
                     .Build();

  auto ahb_swapchain = std::shared_ptr<AHBSwapchainVK>(new AHBSwapchainVK(
      context, std::make_shared<FakeSurfaceControl>(), {}, {100, 100}, false));
  std::weak_ptr<AHBSwapchainImplVK> weak_impl = ahb_swapchain->impl_;

  // Present and complete a first frame so `currently_displayed_texture_` is
  // populated and the second callback exercises displacement and `pool_->Push`
  // while teardown waits.
  auto weak_first_texture = AcquireAndPresentFrame(context, ahb_swapchain);
  ASSERT_TRUE(transactions.HasPendingTransactions());
  transactions.CompletePendingTransactions();

  auto weak_second_texture = AcquireAndPresentFrame(context, ahb_swapchain);
  ASSERT_TRUE(transactions.HasPendingTransactions());
  ASSERT_FALSE(weak_impl.expired());
  ASSERT_FALSE(weak_first_texture.expired());
  ASSERT_FALSE(weak_second_texture.expired());

  fml::AutoResetWaitableEvent binder_in_callback;
  fml::AutoResetWaitableEvent allow_binder_finish;

  transactions.SetGetPreviousReleaseFenceHook([&]() {
    binder_in_callback.Signal();
    allow_binder_finish.Wait();
    return -1;
  });

  std::thread binder_thread(
      [&]() { transactions.CompletePendingTransactions(); });

  binder_in_callback.Wait();

  // Tear down the swapchain while the binder thread is paused inside the
  // completion callback. Teardown must wait for the in-flight callback to exit
  // so AHBSwapchainImplVK and its Vulkan texture wrappers are destroyed on the
  // raster thread before ahb_swapchain.reset() returns.
  fml::AutoResetWaitableEvent teardown_started;
  fml::AutoResetWaitableEvent teardown_finished;
  std::thread::id raster_thread_id;
  bool impl_expired_on_teardown = false;
  bool first_texture_expired_on_teardown = false;
  bool second_texture_expired_on_teardown = false;

  std::thread raster_thread([&]() {
    raster_thread_id = std::this_thread::get_id();
    teardown_started.Signal();
    ahb_swapchain.reset();
    impl_expired_on_teardown = weak_impl.expired();
    first_texture_expired_on_teardown = weak_first_texture.expired();
    second_texture_expired_on_teardown = weak_second_texture.expired();
    teardown_finished.Signal();
  });

  teardown_started.Wait();
  // Give raster_thread time to run past reset() if synchronization regresses;
  // this cannot flake on passing code because allow_binder_finish is still
  // unsignaled.
  EXPECT_TRUE(
      teardown_finished.WaitWithTimeout(fml::TimeDelta::FromMilliseconds(50)));

  allow_binder_finish.Signal();
  binder_thread.join();
  raster_thread.join();

  EXPECT_TRUE(saw_swapchain_wait_idle.load(std::memory_order_acquire));
  EXPECT_EQ(wait_idle_thread_id, raster_thread_id);
  EXPECT_TRUE(impl_expired_on_teardown);
  EXPECT_TRUE(first_texture_expired_on_teardown);
  EXPECT_TRUE(second_texture_expired_on_teardown);
  EXPECT_TRUE(weak_impl.expired());
  EXPECT_TRUE(weak_first_texture.expired());
  EXPECT_TRUE(weak_second_texture.expired());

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

}  // namespace impeller::android::testing
