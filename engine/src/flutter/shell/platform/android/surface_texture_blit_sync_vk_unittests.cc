// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_blit_sync_vk.h"

#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/time/time_delta.h"
#include "flutter/impeller/base/validation.h"
#include "flutter/impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace vk = impeller::vk;

using impeller::ContextVK;
using impeller::SharedHandleVK;
using impeller::testing::GetMockVulkanFunctions;
using impeller::testing::GetRecordedBarrierSrcStages;
using impeller::testing::MockFence;
using impeller::testing::MockVulkanContextBuilder;

namespace {

// The device extensions that `CapabilitiesVK` requires on Android.
const std::vector<std::string> kDeviceExtensions = {
    "VK_KHR_swapchain",
    "VK_ANDROID_external_memory_android_hardware_buffer",
    "VK_KHR_sampler_ycbcr_conversion",
    "VK_KHR_external_memory",
    "VK_EXT_queue_family_foreign",
    "VK_KHR_dedicated_allocation",
};

// A texture source that signals an event when it is destroyed.
class FakeTextureSource final : public impeller::TextureSourceVK {
 public:
  explicit FakeTextureSource(fml::ManualResetWaitableEvent& destroyed)
      : TextureSourceVK(MakeDescriptor()), destroyed_(destroyed) {}

  ~FakeTextureSource() override { destroyed_.Signal(); }

  // |TextureSourceVK|
  vk::Image GetImage() const override {
    return vk::Image(reinterpret_cast<VkImage>(0x1234));
  }

  // |TextureSourceVK|
  vk::ImageView GetImageView() const override { return {}; }

  // |TextureSourceVK|
  vk::ImageView GetRenderTargetView(uint32_t mip_level,
                                    uint32_t array_layer) const override {
    return {};
  }

  // |TextureSourceVK|
  bool IsSwapchainImage() const override { return false; }

 private:
  static impeller::TextureDescriptor MakeDescriptor() {
    impeller::TextureDescriptor desc;
    desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
    desc.size = impeller::ISize{1, 1};
    return desc;
  }

  fml::ManualResetWaitableEvent& destroyed_;
};

// A copy of the arguments of a `vkQueueSubmit` call.
struct Submission {
  std::vector<VkSemaphore> wait_semaphores;
  std::vector<VkPipelineStageFlags> wait_stages;
  std::vector<VkPipelineStageFlags> barrier_src_stages;
  VkFence fence = VK_NULL_HANDLE;
};

// Returns a `vkQueueSubmit` implementation that records submissions, and leaves
// their fences unsignaled if `signal_fences` is false.
impeller::testing::QueueSubmitCallback RecordSubmissions(
    std::vector<Submission>& submissions,
    bool signal_fences) {
  return [&submissions, signal_fences](VkQueue queue, uint32_t submit_count,
                                       const VkSubmitInfo* submits,
                                       VkFence fence) {
    for (uint32_t i = 0; i < submit_count; i++) {
      const VkSubmitInfo& info = submits[i];
      Submission submission;
      submission.fence = fence;
      for (uint32_t j = 0; j < info.waitSemaphoreCount; j++) {
        submission.wait_semaphores.push_back(info.pWaitSemaphores[j]);
        submission.wait_stages.push_back(info.pWaitDstStageMask[j]);
      }
      for (uint32_t j = 0; j < info.commandBufferCount; j++) {
        const auto& stages =
            GetRecordedBarrierSrcStages(info.pCommandBuffers[j]);
        submission.barrier_src_stages.insert(
            submission.barrier_src_stages.end(), stages.begin(), stages.end());
      }
      submissions.push_back(std::move(submission));
    }
    if (!signal_fences && fence != VK_NULL_HANDLE) {
      reinterpret_cast<MockFence*>(fence)->SetStatus(vk::Result::eNotReady);
    }
    return VK_SUCCESS;
  };
}

// Creates a pipe. Its read end stands in for a sync file descriptor: polling it
// for input blocks until something is written to the other end.
std::pair<fml::UniqueFD, fml::UniqueFD> CreatePipe() {
  int fds[2] = {-1, -1};
  EXPECT_EQ(::pipe(fds), 0);
  return {fml::UniqueFD{fds[0]}, fml::UniqueFD{fds[1]}};
}

bool IsOpen(int fd) {
  return ::fcntl(fd, F_GETFD) != -1;
}

SharedHandleVK<vk::Semaphore> CreateSemaphore(const ContextVK& context) {
  auto semaphore = context.GetDevice().createSemaphoreUnique({});
  EXPECT_EQ(semaphore.result, vk::Result::eSuccess);
  return impeller::MakeSharedVK(std::move(semaphore.value),
                                context.GetDeviceHolder());
}

}  // namespace

TEST(SurfaceTextureBlitSyncVK, AsyncLayoutTransitionWaitsOnSemaphore) {
  std::vector<Submission> submissions;
  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kDeviceExtensions)
                     .SetQueueSubmitCallback(
                         RecordSubmissions(submissions, /*signal_fences=*/true))
                     .Build();
  ASSERT_TRUE(context);
  submissions.clear();

  fml::ManualResetWaitableEvent texture_destroyed;
  auto texture = std::make_shared<FakeTextureSource>(texture_destroyed);
  auto semaphore = CreateSemaphore(*context);
  const VkSemaphore raw_semaphore = semaphore->Get();
  ASSERT_NE(raw_semaphore, static_cast<VkSemaphore>(VK_NULL_HANDLE));

  ASSERT_TRUE(SetTextureLayout(*context, texture,
                               vk::ImageLayout::eShaderReadOnlyOptimal,
                               LayoutUpdateMode::kAsync, semaphore));

  ASSERT_EQ(submissions.size(), 1u);
  const Submission& submission = submissions[0];
  EXPECT_NE(submission.fence, static_cast<VkFence>(VK_NULL_HANDLE));
  ASSERT_EQ(submission.wait_semaphores.size(), 1u);
  EXPECT_EQ(submission.wait_semaphores[0], raw_semaphore);
  // The wait only chains with the layout transition if its stages are in the
  // barrier's first synchronization scope.
  ASSERT_EQ(submission.barrier_src_stages.size(), 1u);
  EXPECT_NE(submission.barrier_src_stages[0], 0u);
  EXPECT_EQ(submission.wait_stages[0], submission.barrier_src_stages[0]);
  EXPECT_EQ(texture->GetLayout(), vk::ImageLayout::eShaderReadOnlyOptimal);

  context->Shutdown();
}

TEST(SurfaceTextureBlitSyncVK,
     AsyncLayoutTransitionKeepsResourcesAliveUntilFenceSignals) {
  std::vector<Submission> submissions;
  auto context = MockVulkanContextBuilder()
                     .SetDeviceExtensions(kDeviceExtensions)
                     .SetQueueSubmitCallback(RecordSubmissions(
                         submissions, /*signal_fences=*/false))
                     .Build();
  ASSERT_TRUE(context);
  submissions.clear();
  const auto called = GetMockVulkanFunctions(context->GetDevice());
  const auto semaphore_destroyed = [&called]() {
    return std::find(called->begin(), called->end(), "vkDestroySemaphore") !=
           called->end();
  };

  fml::ManualResetWaitableEvent texture_destroyed;
  auto texture = std::make_shared<FakeTextureSource>(texture_destroyed);
  auto semaphore = CreateSemaphore(*context);

  ASSERT_TRUE(SetTextureLayout(*context, texture,
                               vk::ImageLayout::eShaderReadOnlyOptimal,
                               LayoutUpdateMode::kAsync, semaphore));
  ASSERT_EQ(submissions.size(), 1u);
  ASSERT_NE(submissions[0].fence, static_cast<VkFence>(VK_NULL_HANDLE));

  // Drop the caller's references while the transition is still pending. This is
  // what happens when the external texture is detached or resized.
  texture.reset();
  semaphore.reset();
  EXPECT_FALSE(texture_destroyed.IsSignaledForTest());
  EXPECT_FALSE(semaphore_destroyed());

  // Both are released once the transition completes.
  reinterpret_cast<MockFence*>(submissions[0].fence)
      ->SetStatus(vk::Result::eSuccess);
  EXPECT_FALSE(
      texture_destroyed.WaitWithTimeout(fml::TimeDelta::FromSeconds(10)))
      << "Timed out waiting for the texture to be released.";

  // Join the fence waiter's thread before reading the called functions again.
  context->Shutdown();
  EXPECT_TRUE(semaphore_destroyed());
}

TEST(SurfaceTextureBlitSyncVK, ImportSyncFDTakesOwnershipOnSuccess) {
  int imported_fd = -1;
  VkSemaphore imported_semaphore = VK_NULL_HANDLE;
  VkSemaphoreImportFlags import_flags = 0;
  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kDeviceExtensions)
          .SetImportSemaphoreFdCallback(
              [&](VkDevice device, const VkImportSemaphoreFdInfoKHR* info) {
                imported_fd = info->fd;
                imported_semaphore = info->semaphore;
                import_flags = info->flags;
                return VK_SUCCESS;
              })
          .Build();
  ASSERT_TRUE(context);

  auto [fd, write_end] = CreatePipe();
  const int raw_fd = fd.get();

  auto semaphore = ImportSyncFD(*context, fd);
  ASSERT_TRUE(semaphore);
  EXPECT_EQ(imported_fd, raw_fd);
  EXPECT_EQ(imported_semaphore, static_cast<VkSemaphore>(semaphore->Get()));
  // Sync file descriptors can only be imported temporarily.
  EXPECT_EQ(import_flags, static_cast<VkSemaphoreImportFlags>(
                              VK_SEMAPHORE_IMPORT_TEMPORARY_BIT));

  // The semaphore owns the descriptor now, so it must not have been closed.
  EXPECT_FALSE(fd.is_valid());
  EXPECT_TRUE(IsOpen(raw_fd));

  // The mocked import doesn't close the descriptor.
  ::close(raw_fd);
  semaphore.reset();
  context->Shutdown();
}

TEST(SurfaceTextureBlitSyncVK, FailedImportFallsBackToWaitingOnDescriptor) {
  std::vector<Submission> submissions;
  int import_count = 0;
  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kDeviceExtensions)
          .SetQueueSubmitCallback(
              RecordSubmissions(submissions, /*signal_fences=*/true))
          .SetImportSemaphoreFdCallback(
              [&](VkDevice device, const VkImportSemaphoreFdInfoKHR* info) {
                import_count++;
                return VK_ERROR_INVALID_EXTERNAL_HANDLE;
              })
          .Build();
  ASSERT_TRUE(context);
  submissions.clear();

  auto [fd, write_end] = CreatePipe();
  const int raw_fd = fd.get();

  SharedHandleVK<vk::Semaphore> semaphore;
  {
    impeller::ScopedValidationDisable disable_validation;
    semaphore = ImportSyncFD(*context, fd);
  }
  EXPECT_EQ(import_count, 1);
  EXPECT_FALSE(semaphore);

  // The caller still owns the descriptor, and can wait on it.
  ASSERT_EQ(fd.get(), raw_fd);
  ASSERT_TRUE(IsOpen(raw_fd));
  ASSERT_EQ(::write(write_end.get(), "x", 1), 1);
  EXPECT_TRUE(WaitForSyncFD(fd));

  // The semaphore that was created for the import must not leak.
  const auto called = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_EQ(std::count(called->begin(), called->end(), "vkDestroySemaphore"),
            1);

  // The layout transition is still submitted, but has nothing to wait on.
  fml::ManualResetWaitableEvent texture_destroyed;
  auto texture = std::make_shared<FakeTextureSource>(texture_destroyed);
  ASSERT_TRUE(SetTextureLayout(*context, texture,
                               vk::ImageLayout::eShaderReadOnlyOptimal,
                               LayoutUpdateMode::kAsync, semaphore));
  ASSERT_EQ(submissions.size(), 1u);
  EXPECT_TRUE(submissions[0].wait_semaphores.empty());
  EXPECT_NE(submissions[0].fence, static_cast<VkFence>(VK_NULL_HANDLE));

  context->Shutdown();
}

TEST(SurfaceTextureBlitSyncVK, InvalidDescriptorIsNotImported) {
  int import_count = 0;
  auto context =
      MockVulkanContextBuilder()
          .SetDeviceExtensions(kDeviceExtensions)
          .SetImportSemaphoreFdCallback(
              [&](VkDevice device, const VkImportSemaphoreFdInfoKHR* info) {
                import_count++;
                return VK_SUCCESS;
              })
          .Build();
  ASSERT_TRUE(context);

  // The trampoline doesn't return a descriptor if the blit already completed.
  fml::UniqueFD fd;
  EXPECT_FALSE(ImportSyncFD(*context, fd));
  EXPECT_EQ(import_count, 0);
  EXPECT_TRUE(WaitForSyncFD(fd));

  context->Shutdown();
}

}  // namespace testing
}  // namespace flutter
