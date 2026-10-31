// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/command_queue_d3d12.h"

#include "flutter/fml/closure.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/debug_d3d12.h"
#include "impeller/renderer/backend/d3d12/fence_waiter_d3d12.h"

namespace impeller {

CommandQueueD3D12::CommandQueueD3D12(const std::weak_ptr<ContextD3D12>& context)
    : context_(context) {}

CommandQueueD3D12::~CommandQueueD3D12() = default;

absl::Status CommandQueueD3D12::Submit(
    const std::vector<std::shared_ptr<CommandBuffer>>& buffers,
    const CompletionCallback& completion_callback) {
  TRACE_EVENT0("impeller", "CommandQueueD3D12::Submit");
  if (buffers.empty()) {
    return absl::Status(absl::StatusCode::kInvalidArgument,
                        "No command buffers provided.");
  }
  fml::ScopedCleanupClosure reset([&]() {
    if (completion_callback) {
      completion_callback(CommandBuffer::Status::kError);
    }
  });

  auto context = context_.lock();
  if (!context) {
    return absl::Status(absl::StatusCode::kCancelled, "Device lost.");
  }

  std::vector<ID3D12CommandList*> lists;
  std::vector<std::shared_ptr<TrackedObjectsD3D12>> tracked;
  lists.reserve(buffers.size());
  tracked.reserve(buffers.size());
  for (const auto& buffer : buffers) {
    auto& command_buffer = CommandBufferD3D12::Cast(*buffer);
    if (!command_buffer.Close()) {
      return absl::Status(absl::StatusCode::kCancelled,
                          "Failed to close command list.");
    }
    lists.push_back(command_buffer.GetCommandList());
    tracked.push_back(command_buffer.TakeTrackedObjects());
  }

  context->GetQueue()->ExecuteCommandLists(static_cast<UINT>(lists.size()),
                                           lists.data());

  if (const auto& debug = context->GetDebug()) {
    debug->DrainMessages();
  }

  const auto& tracker = context->GetMutableSubmissionTracker();
  const uint64_t submission_id = tracker->RecordSubmission();
  context->GetFenceWaiter()->Signal(
      context->GetQueue(), [completion_callback, tracker, submission_id,
                            tracked = std::move(tracked)]() mutable {
        tracked.clear();
        tracker->RecordCompletion(submission_id);
        if (completion_callback) {
          completion_callback(CommandBuffer::Status::kCompleted);
        }
      });

  reset.Release();
  return absl::OkStatus();
}

// Submissions execute in queue order and never wait on scheduling, so no
// receipt is needed.
CommandQueue::SubmitResult CommandQueueD3D12::SubmitWithReceipt(
    const std::shared_ptr<CommandBuffer>& buffer,
    const CompletionCallback& completion_callback) {
  return {
      .status = Submit({buffer}, completion_callback),
  };
}

}  // namespace impeller
