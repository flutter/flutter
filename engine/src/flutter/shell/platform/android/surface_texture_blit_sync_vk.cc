// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_blit_sync_vk.h"

#include <poll.h>

#include <cerrno>
#include <chrono>
#include <utility>

#include "flutter/fml/trace_event.h"
#include "flutter/impeller/base/validation.h"
#include "flutter/impeller/renderer/backend/vulkan/barrier_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/fence_waiter_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/queue_vk.h"

namespace flutter {

using namespace impeller;

SharedHandleVK<vk::Semaphore> ImportSyncFD(const ContextVK& context,
                                           fml::UniqueFD& fd) {
  if (!fd.is_valid()) {
    return nullptr;
  }
  auto semaphore = context.GetDevice().createSemaphoreUnique({});
  if (semaphore.result != vk::Result::eSuccess) {
    return nullptr;
  }
  context.SetDebugName(*semaphore.value, "GLVKBlitCompleteSemaphore");

  vk::ImportSemaphoreFdInfoKHR import_info;
  import_info.semaphore = *semaphore.value;
  import_info.fd = fd.get();
  import_info.handleType = vk::ExternalSemaphoreHandleTypeFlagBits::eSyncFd;
  // From the spec: Sync FDs can only be imported temporarily.
  import_info.flags = vk::SemaphoreImportFlagBitsKHR::eTemporary;
  const auto result = context.GetDevice().importSemaphoreFdKHR(import_info);
  if (result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not import semaphore FD: "
                   << vk::to_string(result);
    return nullptr;
  }
  // From the spec: The application must not perform any operations on the
  // file descriptor after a successful import.
  [[maybe_unused]] auto released = fd.release();
  return MakeSharedVK(std::move(semaphore.value), context.GetDeviceHolder());
}

bool WaitForSyncFD(const fml::UniqueFD& fd) {
  if (!fd.is_valid()) {
    return true;
  }
  TRACE_EVENT0("flutter", __FUNCTION__);
  struct pollfd poll_fd = {.fd = fd.get(), .events = POLLIN};
  int result = 0;
  do {
    result = ::poll(&poll_fd, 1, /*timeout=*/1000);
  } while (result == -1 && (errno == EINTR || errno == EAGAIN));
  if (result != 1) {
    VALIDATION_LOG << "Could not wait for OpenGL blit to complete.";
    return false;
  }
  return true;
}

bool SetTextureLayout(const ContextVK& context,
                      const std::shared_ptr<const TextureSourceVK>& texture,
                      vk::ImageLayout layout,
                      LayoutUpdateMode mode,
                      const SharedHandleVK<vk::Semaphore>& wait_semaphore) {
  TRACE_EVENT0("flutter", __FUNCTION__);
  if (!texture) {
    return true;
  }
  auto command_buffer = context.CreateCommandBuffer();
  if (!command_buffer) {
    VALIDATION_LOG
        << "Could not create command buffer for texture layout update.";
    return false;
  }
  command_buffer->SetLabel("GLVKTextureLayoutUpdateCB");
  CommandBufferVK& encoder = CommandBufferVK::Cast(*command_buffer);
  const auto command_buffer_vk = encoder.GetCommandBuffer();

  // The caller may drop its references while the transition is still pending,
  // for example, if the texture is detached or resized. The command buffer must
  // keep both alive until then.
  if (!encoder.Track(texture) || !encoder.Track(wait_semaphore)) {
    VALIDATION_LOG << "Could not track resources for texture layout update.";
    return false;
  }

  BarrierVK barrier;
  barrier.cmd_buffer = command_buffer_vk;
  barrier.new_layout = layout;
  barrier.src_stage = vk::PipelineStageFlagBits::eColorAttachmentOutput |
                      vk::PipelineStageFlagBits::eFragmentShader;
  barrier.src_access = vk::AccessFlagBits::eColorAttachmentWrite |
                       vk::AccessFlagBits::eShaderRead;
  barrier.dst_stage = vk::PipelineStageFlagBits::eFragmentShader;
  barrier.dst_access = vk::AccessFlagBits::eShaderRead;

  if (!texture->SetLayout(barrier).ok()) {
    VALIDATION_LOG << "Could not encoder layout transition.";
    return false;
  }

  encoder.EndCommandBuffer();

  vk::SubmitInfo submit_info;
  submit_info.setCommandBuffers(command_buffer_vk);

  // Wait on the semaphore at the stages in the barrier's first scope. This
  // chains the semaphore, the layout transition, and later shader reads.
  const vk::PipelineStageFlags wait_stage = barrier.src_stage;
  if (wait_semaphore) {
    submit_info.setWaitSemaphores(wait_semaphore->Get());
    submit_info.setWaitDstStageMask(wait_stage);
  }

  auto fence_pair =
      context.GetDevice().createFenceUnique(vk::FenceCreateFlags{});
  if (fence_pair.result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not create fence.";
    return false;
  }
  vk::UniqueFence fence = std::move(fence_pair.value);

  if (mode == LayoutUpdateMode::kAsync) {
    auto submit = [&](vk::Fence submit_fence) -> absl::Status {
      if (context.GetGraphicsQueue()->Submit(submit_info, submit_fence) !=
          vk::Result::eSuccess) {
        return absl::InternalError("Could not submit layout transition.");
      }
      return absl::OkStatus();
    };
    // The command buffer, and the resources it tracks, must outlive the
    // submission. Release them only once the fence signals.
    auto status = context.GetFenceWaiter()->AddFence(
        std::move(fence), submit,
        [command_buffer = std::move(command_buffer)](bool) mutable {
          command_buffer.reset();
        });
    if (!status.ok()) {
      VALIDATION_LOG << "Could not submit layout transition: " << status;
      return false;
    }
    return true;
  }

  if (context.GetGraphicsQueue()->Submit(submit_info, fence.get()) !=
      vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not submit layout transition fence.";
    return false;
  }

  using namespace std::chrono_literals;

  if (context.GetDevice().waitForFences(
          fence.get(),                                                      //
          VK_TRUE,                                                          //
          std::chrono::duration_cast<std::chrono::nanoseconds>(1s).count()  //
          ) != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not perform sync wait on fence.";
    return false;
  }

  return true;
}

}  // namespace flutter
