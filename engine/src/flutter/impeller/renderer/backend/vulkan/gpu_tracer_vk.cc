// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/gpu_tracer_vk.h"

#include <memory>
#include <optional>
#include <thread>
#include <utility>

#include "fml/logging.h"
#include "fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/fence_waiter_vk.h"

namespace impeller {

static constexpr uint32_t kPoolSize = 128u;

GPUTracerVK::GPUTracerVK(std::weak_ptr<ContextVK> context,
                         bool enable_gpu_tracing)
    : context_(std::move(context)) {
  if (!enable_gpu_tracing) {
    return;
  }
  timestamp_period_ = context_.lock()
                          ->GetDeviceHolder()
                          ->GetPhysicalDevice()
                          .getProperties()
                          .limits.timestampPeriod;
  if (timestamp_period_ <= 0) {
    // The device does not support timestamp queries.
    return;
  }
// Disable tracing in release mode.
#ifdef IMPELLER_DEBUG
  enabled_ = true;
#endif  // IMPELLER_DEBUG
}

void GPUTracerVK::InitializeQueryPool(const ContextVK& context) {
  if (!enabled_) {
    return;
  }
  Lock lock(trace_state_mutex_);
  std::shared_ptr<CommandBuffer> buffer = context.CreateCommandBuffer();
  CommandBufferVK& buffer_vk = CommandBufferVK::Cast(*buffer);

  for (auto i = 0u; i < kTraceStatesSize; i++) {
    vk::QueryPoolCreateInfo info;
    info.queryCount = kPoolSize;
    info.queryType = vk::QueryType::eTimestamp;

    auto [status, pool] = context.GetDevice().createQueryPoolUnique(info);
    if (status != vk::Result::eSuccess) {
      VALIDATION_LOG << "Failed to create query pool.";
      return;
    }
    trace_states_[i].query_pool = std::move(pool);
    buffer_vk.GetCommandBuffer().resetQueryPool(
        trace_states_[i].query_pool.get(), 0, kPoolSize);
  }
  if (!context.GetCommandQueue()->Submit({buffer}).ok()) {
    VALIDATION_LOG << "Failed to reset query pool for trace events.";
    enabled_ = false;
  }
}

bool GPUTracerVK::IsEnabled() const {
  return enabled_;
}

GPUTracerVK::FrameScope::FrameScope(std::weak_ptr<GPUTracerVK> tracer)
    : tracer_(std::move(tracer)), active_(true) {}

GPUTracerVK::FrameScope::~FrameScope() {
  End();
}

GPUTracerVK::FrameScope::FrameScope(FrameScope&& other) noexcept
    : tracer_(std::move(other.tracer_)), active_(other.active_) {
  other.active_ = false;
}

GPUTracerVK::FrameScope& GPUTracerVK::FrameScope::operator=(
    FrameScope&& other) noexcept {
  if (this != &other) {
    End();
    tracer_ = std::move(other.tracer_);
    active_ = other.active_;
    other.active_ = false;
  }
  return *this;
}

void GPUTracerVK::FrameScope::End() {
  if (!active_) {
    return;
  }
  active_ = false;
  auto tracer = tracer_.lock();
  tracer_.reset();
  if (tracer) {
    tracer->MarkFrameEnd();
  }
}

GPUTracerVK::FrameScope GPUTracerVK::StartFrame() {
  if (!enabled_) {
    return FrameScope();
  }
  MarkFrameStart();
  return FrameScope(weak_from_this());
}

void GPUTracerVK::MarkFrameStart() {
  if (!enabled_) {
    return;
  }
  const auto caller_thread = std::this_thread::get_id();
  Lock lock(trace_state_mutex_);
  FML_DCHECK(active_frames_ == 0u ||
             raster_thread_id_.load(std::memory_order_relaxed) ==
                 caller_thread);
  raster_thread_id_.store(caller_thread, std::memory_order_relaxed);
  active_frames_ += 1;
}

void GPUTracerVK::MarkFrameEnd() {
  if (!enabled_) {
    return;
  }

  size_t closed_frame_index = 0;
  size_t query_count = 0;
  size_t dropped_queries = 0;
  vk::QueryPool pool;
  bool should_readback = false;
  bool should_log_overflow = false;
  {
    Lock lock(trace_state_mutex_);
    FML_DCHECK(active_frames_ > 0u);
    if (active_frames_ == 0u) {
      return;
    }
    active_frames_ -= 1;
    if (active_frames_ > 0u) {
      return;
    }

    closed_frame_index = current_state_;
    GPUTraceState& closed_state = trace_states_[closed_frame_index];
    if (closed_state.current_index == 0u &&
        closed_state.pending_buffers == 0u) {
      // Empty or unsubmitted frame: leave the slot unused and do not advance
      // the ring so repeated empty frames cannot wrap onto an in-flight slot.
      closed_state.dropped_queries = 0;
      return;
    }

    closed_state.frame_ended = true;
    dropped_queries = closed_state.dropped_queries;
    if (dropped_queries > 0u && overflow_warnings_ < 5u) {
      overflow_warnings_ += 1;
      should_log_overflow = true;
    }
    if (closed_state.pending_buffers == 0u && closed_state.current_index > 0u) {
      should_readback = true;
      query_count = closed_state.current_index;
      pool = closed_state.query_pool.get();
    }

    current_state_ = (current_state_ + 1) % kTraceStatesSize;
    GPUTraceState& next_state = trace_states_[current_state_];
    // If there are still pending buffers on the trace state we're switching to,
    // that means that a cmd buffer we were relying on to signal this likely
    // never finished. This shouldn't happen unless there is a bug in the
    // encoder logic. We set it to zero anyway to prevent a validation error
    // from becoming a memory leak.
    FML_DCHECK(next_state.pending_buffers == 0u);
    next_state.pending_buffers = 0;
    next_state.current_index = 0;
    next_state.dropped_queries = 0;
    next_state.frame_ended = false;
  }

  if (should_log_overflow) {
    FML_LOG(WARNING) << "GPUTracerVK query pool overflow: dropped "
                     << dropped_queries << " timestamp queries in frame.";
  }

  if (should_readback) {
    ReadbackQueryPool(closed_frame_index, pool, query_count);
  }
}

std::unique_ptr<GPUProbe> GPUTracerVK::CreateGPUProbe() {
  return std::make_unique<GPUProbe>(weak_from_this());
}

void GPUTracerVK::RecordCmdBufferStart(const vk::CommandBuffer& buffer,
                                       GPUProbe& probe) {
  if (!enabled_ || std::this_thread::get_id() !=
                       raster_thread_id_.load(std::memory_order_relaxed)) {
    return;
  }
  Lock lock(trace_state_mutex_);
  if (active_frames_ == 0u) {
    return;
  }
  auto& state = trace_states_[current_state_];

  // Reset previously completed queries.
  if (!states_to_reset_.empty()) {
    for (auto i = 0u; i < states_to_reset_.size(); i++) {
      buffer.resetQueryPool(trace_states_[states_to_reset_[i]].query_pool.get(),
                            0, kPoolSize);
    }
    states_to_reset_.clear();
  }

  // We size the query pool to kPoolSize, but Flutter applications can create an
  // unbounded amount of work per frame. If we encounter this, stop recording
  // cmds.
  if (state.current_index >= kPoolSize) {
    state.dropped_queries += 1;
    return;
  }

  buffer.writeTimestamp(vk::PipelineStageFlagBits::eTopOfPipe,
                        trace_states_[current_state_].query_pool.get(),
                        state.current_index);
  state.current_index += 1;
  probe.index_ = current_state_;
  state.pending_buffers += 1;
}

void GPUTracerVK::RecordCmdBufferEnd(const vk::CommandBuffer& buffer,
                                     GPUProbe& probe) {
  if (!enabled_ ||
      std::this_thread::get_id() !=
          raster_thread_id_.load(std::memory_order_relaxed) ||
      !probe.index_.has_value()) {
    return;
  }
  Lock lock(trace_state_mutex_);
  GPUTraceState& state = trace_states_[probe.index_.value()];

  if (state.current_index >= kPoolSize) {
    state.dropped_queries += 1;
    return;
  }

  buffer.writeTimestamp(vk::PipelineStageFlagBits::eBottomOfPipe,
                        state.query_pool.get(), state.current_index);

  state.current_index += 1;
}

void GPUTracerVK::ReleaseCommandBufferOnFence(const ContextVK& context,
                                              CommandBuffer& cmd_buffer) {
  auto& cmd_buffer_vk = CommandBufferVK::Cast(cmd_buffer);
  if (!enabled_ || !cmd_buffer_vk.HasGPUProbeIndex()) {
    return;
  }
  auto [fence_result, fence] = context.GetDevice().createFenceUnique({});
  if (fence_result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Failed to create GPUTracer fence: "
                   << vk::to_string(fence_result);
    return;
  }
  auto probe_slot = std::make_shared<std::unique_ptr<GPUProbe>>();
  auto* probe_slot_ptr = probe_slot.get();
  auto submit_callback = [&context, &cmd_buffer_vk,
                          probe_slot_ptr](vk::Fence submit_fence) {
    auto status = context.GetGraphicsQueue()->Submit(submit_fence);
    if (status != vk::Result::eSuccess) {
      return absl::Status(absl::StatusCode::kCancelled,
                          "Failed to submit GPUTracer fence.");
    }
    *probe_slot_ptr = cmd_buffer_vk.ReleaseGPUProbe();
    return absl::OkStatus();
  };
  auto completion_callback = [probe_slot = std::move(probe_slot)]() {};
  auto add_status = context.GetFenceWaiter()->AddFence(
      std::move(fence), submit_callback, std::move(completion_callback));
  if (!add_status.ok()) {
    VALIDATION_LOG << "Failed to add GPUTracer fence: " << add_status.message();
  }
}

void GPUTracerVK::OnFenceComplete(size_t frame_index) {
  if (!enabled_) {
    return;
  }

  size_t pending = 0;
  size_t query_count = 0;
  bool frame_ended = false;
  vk::QueryPool pool;
  {
    Lock lock(trace_state_mutex_);
    GPUTraceState& state = trace_states_[frame_index];

    FML_DCHECK(state.pending_buffers > 0);
    if (state.pending_buffers == 0u) {
      return;
    }
    state.pending_buffers -= 1;
    pending = state.pending_buffers;
    query_count = state.current_index;
    frame_ended = state.frame_ended;
    pool = state.query_pool.get();
  }

  if (pending == 0 && frame_ended && query_count > 0) {
    ReadbackQueryPool(frame_index, pool, query_count);
  }
}

void GPUTracerVK::ReadbackQueryPool(size_t frame_index,
                                    vk::QueryPool pool,
                                    size_t query_count) {
  std::vector<uint64_t> bits(query_count);
  std::shared_ptr<ContextVK> context = context_.lock();
  if (!context) {
    return;
  }

  auto result = context->GetDevice().getQueryPoolResults(
      pool, 0, query_count, query_count * sizeof(uint64_t), bits.data(),
      sizeof(uint64_t), vk::QueryResultFlagBits::e64);
  // This may return VK_NOT_READY if the query couldn't be completed, or if
  // there are queries still pending. From local testing, this happens
  // occassionally on very expensive frames. Its unclear if we can do anything
  // about this, because by design this should only signal after all cmd
  // buffers have signaled. Adding VK_QUERY_RESULT_WAIT_BIT to the flags
  // passed to getQueryPoolResults seems like it would fix this, but actually
  // seems to result in more stuck query errors. Better to just drop them and
  // move on.
  if (result == vk::Result::eSuccess) {
    uint64_t smallest_timestamp = std::numeric_limits<uint64_t>::max();
    uint64_t largest_timestamp = 0;
    for (auto i = 0u; i < bits.size(); i++) {
      smallest_timestamp = std::min(smallest_timestamp, bits[i]);
      largest_timestamp = std::max(largest_timestamp, bits[i]);
    }
    auto gpu_ms =
        (((largest_timestamp - smallest_timestamp) * timestamp_period_) /
         1000000);
    FML_TRACE_COUNTER("flutter", "GPUTracer",
                      reinterpret_cast<int64_t>(this),  // Trace Counter ID
                      "FrameTimeMS", gpu_ms);
  }

  // Record this query to be reset the next time a command is recorded.
  Lock lock(trace_state_mutex_);
  states_to_reset_.push_back(frame_index);
}

GPUProbe::GPUProbe(const std::weak_ptr<GPUTracerVK>& tracer)
    : tracer_(tracer) {}

GPUProbe::~GPUProbe() {
  if (!index_.has_value()) {
    return;
  }
  auto tracer = tracer_.lock();
  if (!tracer) {
    return;
  }
  tracer->OnFenceComplete(index_.value());
}

void GPUProbe::RecordCmdBufferStart(const vk::CommandBuffer& buffer) {
  auto tracer = tracer_.lock();
  if (!tracer) {
    return;
  }
  tracer->RecordCmdBufferStart(buffer, *this);
}

void GPUProbe::RecordCmdBufferEnd(const vk::CommandBuffer& buffer) {
  auto tracer = tracer_.lock();
  if (!tracer) {
    return;
  }
  tracer->RecordCmdBufferEnd(buffer, *this);
}

}  // namespace impeller
