// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "fml/synchronization/waitable_event.h"
#include "gtest/gtest.h"  // IWYU pragma: keep
#include "impeller/renderer/backend/vulkan/fence_waiter_vk.h"  // IWYU pragma: keep
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"

namespace impeller {
namespace testing {

namespace {
auto default_submit_callback = [](vk::Fence) { return absl::OkStatus(); };
}  // namespace

TEST(FenceWaiterVKTest, IgnoresNullFence) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const waiter = context->GetFenceWaiter();
  const auto add_status =
      waiter->AddFence(vk::UniqueFence(), default_submit_callback, []() {});
  EXPECT_EQ(add_status.code(), absl::StatusCode::kInvalidArgument);
}

TEST(FenceWaiterVKTest, IgnoresNullCallback) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto fence = device.createFenceUnique({}).value;
  const auto add_status =
      waiter->AddFence(std::move(fence), default_submit_callback, nullptr);
  EXPECT_EQ(add_status.code(), absl::StatusCode::kInvalidArgument);
}

TEST(FenceWaiterVKTest, ReturnsSubmitError) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto submit_callback = [&](vk::Fence) {
    return absl::Status(absl::StatusCode::kCancelled, "Submit failed");
  };

  auto fence = device.createFenceUnique({}).value;
  const auto add_status =
      waiter->AddFence(std::move(fence), submit_callback, []() {});
  EXPECT_EQ(add_status.code(), absl::StatusCode::kCancelled);
}

TEST(FenceWaiterVKTest, ExecutesFenceCallback) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  bool submit_called = false;
  auto submit_callback = [&](vk::Fence) {
    submit_called = true;
    return absl::OkStatus();
  };

  auto signal = fml::ManualResetWaitableEvent();
  auto fence = device.createFenceUnique({}).value;
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());
  EXPECT_TRUE(submit_called);

  signal.Wait();
}

TEST(FenceWaiterVKTest, ExecutesFenceCallbackX2) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto signal = fml::ManualResetWaitableEvent();
  auto fence = device.createFenceUnique({}).value;
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), default_submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());

  auto signal2 = fml::ManualResetWaitableEvent();
  auto fence2 = device.createFenceUnique({}).value;
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence2), default_submit_callback,
                             [&signal2]() { signal2.Signal(); })
                  .ok());

  signal.Wait();
  signal2.Wait();
}

TEST(FenceWaiterVKTest, ExecutesNewFenceThenOldFence) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto signal = fml::ManualResetWaitableEvent();
  auto fence = device.createFenceUnique({}).value;
  MockFence::SetStatus(fence, vk::Result::eNotReady);
  auto raw_fence = MockFence::GetRawPointer(fence);
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), default_submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());

  // The easiest way to verify that the callback was _not_ called is to wait
  // for a timeout, but that could introduce flakiness. Instead, we'll add a
  // second fence that will signal immediately, and wait for that one instead.
  {
    auto signal2 = fml::ManualResetWaitableEvent();
    auto fence2 = device.createFenceUnique({}).value;
    MockFence::SetStatus(fence2, vk::Result::eSuccess);
    EXPECT_TRUE(waiter
                    ->AddFence(std::move(fence2), default_submit_callback,
                               [&signal2]() { signal2.Signal(); })
                    .ok());
    signal2.Wait();
  }

  // Now, we'll signal the first fence, and wait for the callback to be called.
  raw_fence->SetStatus(vk::Result::eSuccess);

  // Now, we'll signal the first fence, and wait for the callback to be called.
  signal.Wait();
}

TEST(FenceWaiterVKTest, AddFenceDoesNothingIfTerminating) {
  auto signal = fml::ManualResetWaitableEvent();

  {
    auto const context = MockVulkanContextBuilder().Build();
    auto const device = context->GetDevice();
    auto const waiter = context->GetFenceWaiter();
    waiter->Terminate();

    auto fence = device.createFenceUnique({}).value;
    absl::Status status =
        waiter->AddFence(std::move(fence), default_submit_callback,
                         [&signal]() { signal.Signal(); });
    EXPECT_EQ(status.code(), absl::StatusCode::kCancelled);
  }

  // Ensure the fence did _not_ signal.
  EXPECT_TRUE(signal.WaitWithTimeout(fml::TimeDelta::FromMilliseconds(100)));
}

TEST(FenceWaiterVKTest, InProgressFencesStillWaitIfTerminated) {
  MockFence* raw_fence = nullptr;
  auto signal = fml::ManualResetWaitableEvent();

  auto const context = MockVulkanContextBuilder().Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  // Add a fence that isn't signalled yet.
  auto fence = device.createFenceUnique({}).value;

  // Even if the fence is eSuccess, it's not guaranteed to be called in time.
  MockFence::SetStatus(fence, vk::Result::eNotReady);
  raw_fence = MockFence::GetRawPointer(fence);
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), default_submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());

  // Signal the fence after a delay.
  std::thread thread([&]() {
    std::this_thread::sleep_for(std::chrono::milliseconds{100u});
    raw_fence->SetStatus(vk::Result::eSuccess);
  });

  // Terminate the waiter.  This will block until all pending fences are
  // signalled.
  waiter->Terminate();

  // This will hang if the fence was not signalled.
  signal.Wait();

  thread.join();
}

TEST(FenceWaiterVKTest, WaitErrorTerminatesAndRunsPendingCallbacks) {
  auto const context =
      MockVulkanContextBuilder()
          .SetWaitForFencesCallback(
              [](VkDevice, uint32_t, const VkFence*, VkBool32,
                 uint64_t) -> VkResult { return VK_ERROR_DEVICE_LOST; })
          .Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto signal = fml::ManualResetWaitableEvent();
  auto fence = device.createFenceUnique({}).value;
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), default_submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());

  // When vkWaitForFences fails, FenceWaiterVK tears down and drains remaining
  // callbacks so callers waiting on completion events do not deadlock.
  signal.Wait();

  auto fence2 = device.createFenceUnique({}).value;
  EXPECT_EQ(
      waiter->AddFence(std::move(fence2), default_submit_callback, []() {})
          .code(),
      absl::StatusCode::kCancelled);

  waiter->Terminate();
}

TEST(FenceWaiterVKTest, WaitErrorDuringTerminateRunsPendingCallbacks) {
  std::atomic<bool> fail_next_wait{false};
  fml::ManualResetWaitableEvent in_first_wait;
  fml::ManualResetWaitableEvent release_first_wait;
  auto const context =
      MockVulkanContextBuilder()
          .SetWaitForFencesCallback([&](VkDevice, uint32_t, const VkFence*,
                                        VkBool32, uint64_t) -> VkResult {
            if (!fail_next_wait.load()) {
              in_first_wait.Signal();
              release_first_wait.Wait();
              return VK_TIMEOUT;
            }
            return VK_ERROR_DEVICE_LOST;
          })
          .Build();
  auto const device = context->GetDevice();
  auto const waiter = context->GetFenceWaiter();

  auto signal = fml::ManualResetWaitableEvent();
  auto fence = device.createFenceUnique({}).value;
  MockFence::SetStatus(fence, vk::Result::eNotReady);
  EXPECT_TRUE(waiter
                  ->AddFence(std::move(fence), default_submit_callback,
                             [&signal]() { signal.Signal(); })
                  .ok());

  in_first_wait.Wait();
  fail_next_wait.store(true);

  std::thread terminate_thread([&]() { waiter->Terminate(); });
  // Wait until Terminate() has set terminate_ before releasing the first wait,
  // so Main() enters WaitUntilEmpty() and hits VK_ERROR_DEVICE_LOST there.
  while (true) {
    auto probe = device.createFenceUnique({}).value;
    auto status = waiter->AddFence(
        std::move(probe),
        [](vk::Fence) { return absl::InternalError("not terminated yet"); },
        []() {});
    if (status.code() == absl::StatusCode::kCancelled) {
      break;
    }
    std::this_thread::yield();
  }
  release_first_wait.Signal();

  // WaitUntilEmpty() must drain remaining entries when Wait() fails so callers
  // waiting on completion events do not deadlock.
  signal.Wait();
  terminate_thread.join();
}

}  // namespace testing
}  // namespace impeller
