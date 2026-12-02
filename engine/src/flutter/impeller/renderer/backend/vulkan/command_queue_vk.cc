// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "third_party/abseil-cpp/absl/status/status.h"

#include "impeller/renderer/backend/vulkan/command_queue_vk.h"

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/fence_waiter_vk.h"
#include "impeller/renderer/backend/vulkan/tracked_objects_vk.h"
#include "impeller/renderer/command_buffer.h"

namespace impeller {

CommandQueueVK::CommandQueueVK(const std::weak_ptr<ContextVK>& context)
    : context_(context) {}

CommandQueueVK::~CommandQueueVK() = default;

absl::Status CommandQueueVK::Submit(
    const std::vector<std::shared_ptr<CommandBuffer>>& buffers,
    const CompletionCallback& completion_callback) {
  if (buffers.empty()) {
    return absl::Status(absl::StatusCode::kInvalidArgument,
                        "No command buffers provided.");
  }
  // Success or failure, you only get to submit once.
  fml::ScopedCleanupClosure reset([&]() {
    if (completion_callback) {
      completion_callback(CommandBuffer::Status::kError);
    }
  });

  auto context = context_.lock();
  if (!context || !context->IsValid()) {
    return absl::CancelledError("Vulkan context is no longer valid.");
  }

  std::vector<vk::CommandBuffer> vk_buffers;
  std::vector<std::shared_ptr<TrackedObjectsVK>> tracked_objects;
  vk_buffers.reserve(buffers.size());
  tracked_objects.reserve(buffers.size());
  for (const std::shared_ptr<CommandBuffer>& buffer : buffers) {
    CommandBufferVK& command_buffer = CommandBufferVK::Cast(*buffer);
    if (!command_buffer.EndCommandBuffer()) {
      return absl::Status(absl::StatusCode::kCancelled,
                          "Failed to end command buffer.");
    }
    vk_buffers.push_back(command_buffer.GetCommandBuffer());
    tracked_objects.push_back(std::move(command_buffer.tracked_objects_));
  }

  auto [fence_result, fence] = context->GetDevice().createFenceUnique({});
  if (fence_result != vk::Result::eSuccess) {
    if (fence_result == vk::Result::eErrorDeviceLost) {
      context->MarkDeviceLost();
    }
    VALIDATION_LOG << "Failed to create fence: " << vk::to_string(fence_result);
    return absl::Status(absl::StatusCode::kCancelled,
                        "Failed to create fence.");
  }

  // This will be called immediately by FenceWaiterVK::AddFence.
  auto submit_callback = [&context, &vk_buffers](vk::Fence submit_fence) {
    if (!context->IsValid()) {
      return absl::CancelledError("Vulkan context is no longer valid.");
    }
    vk::SubmitInfo submit_info;
    submit_info.setCommandBuffers(vk_buffers);
    auto status =
        context->GetGraphicsQueue()->Submit(submit_info, submit_fence);
    if (status != vk::Result::eSuccess) {
      if (status == vk::Result::eErrorDeviceLost) {
        context->MarkDeviceLost();
      }
      std::string submit_error =
          "Failed to submit command: " + vk::to_string(status);
      VALIDATION_LOG << submit_error;
      return absl::Status(absl::StatusCode::kCancelled, submit_error);
    }
    return absl::OkStatus();
  };

  std::shared_ptr<GpuSubmissionTracker> tracker =
      context->GetMutableSubmissionTracker();
  uint64_t submission_id = tracker->RecordSubmission();

  // This will be called later when the command completes.
  auto fence_complete_callback =
      [completion_callback, tracker, submission_id,
       tracked_objects = std::move(tracked_objects)](bool signaled) mutable {
        // Ensure tracked objects are destructed before calling any final
        // callbacks.
        tracked_objects.clear();
        tracker->RecordCompletion(submission_id);
        if (completion_callback) {
          completion_callback(signaled ? CommandBuffer::Status::kCompleted
                                       : CommandBuffer::Status::kError);
        }
      };

  // Submit will proceed, call callback with true when it is done and do not
  // call when `reset` is collected.
  auto fence_status = context->GetFenceWaiter()->AddFence(
      std::move(fence), submit_callback, std::move(fence_complete_callback));
  if (!fence_status.ok()) {
    tracker->RecordCompletion(submission_id);
    return fence_status;
  }
  reset.Release();
  return absl::OkStatus();
}

CommandQueue::SubmitResult CommandQueueVK::SubmitWithReceipt(
    const std::shared_ptr<CommandBuffer>& buffer,
    const CompletionCallback& completion_callback) {
  return {
      .status = Submit({buffer}, completion_callback),
  };
}

}  // namespace impeller
