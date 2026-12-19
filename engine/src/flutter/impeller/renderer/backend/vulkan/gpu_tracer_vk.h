// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_GPU_TRACER_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_GPU_TRACER_VK_H_

#include <atomic>
#include <memory>
#include <thread>

#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/device_holder_vk.h"
#include "vulkan/vulkan_handles.hpp"

namespace impeller {

class GPUProbe;

/// @brief A class that uses timestamp queries to record the approximate GPU
/// execution time.
///
/// To enable, add the following metadata to the application's Android manifest:
///   <meta-data
///       android:name="io.flutter.embedding.android.EnableVulkanGPUTracing"
///       android:value="false" />
class GPUTracerVK : public std::enable_shared_from_this<GPUTracerVK> {
 public:
  GPUTracerVK(std::weak_ptr<ContextVK> context, bool enable_gpu_tracing);

  ~GPUTracerVK() = default;

  /// @brief Create a GPUProbe to trace the execution of a command buffer on the
  ///        GPU.
  std::unique_ptr<GPUProbe> CreateGPUProbe();

  /// @brief Move-only RAII scope that balances [MarkFrameStart] and
  ///        [MarkFrameEnd]. Calling [End] closes the scope early and is
  ///        idempotent.
  class FrameScope {
   public:
    FrameScope() = default;
    ~FrameScope();

    FrameScope(FrameScope&& other) noexcept;
    FrameScope& operator=(FrameScope&& other) noexcept;

    FrameScope(const FrameScope&) = delete;
    FrameScope& operator=(const FrameScope&) = delete;

    /// @brief Close this frame scope if still active.
    void End();

   private:
    friend class GPUTracerVK;

    explicit FrameScope(std::weak_ptr<GPUTracerVK> tracer);

    std::weak_ptr<GPUTracerVK> tracer_;
    bool active_ = false;
  };

  /// @brief Start a frame workload and return an RAII [FrameScope] that
  ///        automatically calls [MarkFrameEnd] on [End] or destruction.
  [[nodiscard]] FrameScope StartFrame();

  /// @brief Signal the start of a frame workload.
  ///
  ///        Any cmd buffers that are created after this call and before the
  ///        matching [MarkFrameEnd] will be attributed to the current frame.
  ///        Nested calls (for example, an HCPP overlay surface acquired while
  ///        the root surface is active) extend the active frame until the
  ///        outermost scope ends.
  void MarkFrameStart();

  /// @brief Signal the end of a frame workload.
  void MarkFrameEnd();

  // visible for testing.
  bool IsEnabled() const;

  /// Initialize the set of query pools.
  void InitializeQueryPool(const ContextVK& context);

  /// @brief Hand ownership of [cmd_buffer]'s [GPUProbe] to [FenceWaiterVK]
  ///        via a trailing queue fence so the probe is released on GPU
  ///        completion even if the caller's swapchain goes idle. Does nothing
  ///        if tracing is disabled, [cmd_buffer] has no active probe index, or
  ///        fence submission fails.
  void ReleaseCommandBufferOnFence(const ContextVK& context,
                                   CommandBuffer& cmd_buffer);

 private:
  friend class GPUProbe;

  static const constexpr size_t kTraceStatesSize = 16u;

  /// @brief Signal that the cmd buffer is completed.
  ///
  ///        If [frame_index] is std::nullopt, this frame recording is ignored.
  void OnFenceComplete(size_t frame);

  /// @brief Record a timestamp query into the provided cmd buffer to record
  ///        start time.
  void RecordCmdBufferStart(const vk::CommandBuffer& buffer, GPUProbe& probe);

  /// @brief Record a timestamp query into the provided cmd buffer to record end
  ///        time.
  void RecordCmdBufferEnd(const vk::CommandBuffer& buffer, GPUProbe& probe);

  /// @brief Read back completed timestamps for [frame_index], emit the
  ///        GPUTracer counter event, and schedule the pool for reset.
  void ReadbackQueryPool(size_t frame_index,
                         vk::QueryPool pool,
                         size_t query_count);

  std::weak_ptr<ContextVK> context_;

  struct GPUTraceState {
    size_t current_index = 0;
    size_t pending_buffers = 0;
    size_t dropped_queries = 0;
    bool frame_ended = false;
    vk::UniqueQueryPool query_pool;
  };

  mutable Mutex trace_state_mutex_;
  GPUTraceState trace_states_[kTraceStatesSize] IPLR_GUARDED_BY(
      trace_state_mutex_);
  size_t current_state_ IPLR_GUARDED_BY(trace_state_mutex_) = 0u;
  // Number of active frame scopes. When zero, command buffers are treated as
  // non-frame workloads (such as image decoding) and skipped so idle gaps do
  // not inflate GPU frame times. Nested surfaces (such as HCPP overlays) keep
  // this > 0 until the outermost frame ends.
  size_t active_frames_ IPLR_GUARDED_BY(trace_state_mutex_) = 0u;
  size_t overflow_warnings_ IPLR_GUARDED_BY(trace_state_mutex_) = 0u;
  std::vector<size_t> IPLR_GUARDED_BY(trace_state_mutex_) states_to_reset_ = {};

  // The number of nanoseconds for each timestamp unit.
  float timestamp_period_ = 1;

  // Track the raster thread id to avoid recording mipmap/image cmd buffers
  // that are not guaranteed to start/end according to frame boundaries.
  std::atomic<std::thread::id> raster_thread_id_{};
  bool enabled_ = false;
};

class GPUProbe {
 public:
  explicit GPUProbe(const std::weak_ptr<GPUTracerVK>& tracer);

  GPUProbe(GPUProbe&&) = delete;
  GPUProbe& operator=(GPUProbe&&) = delete;

  ~GPUProbe();

  /// @brief Record a timestamp query into the provided cmd buffer to record
  ///        start time.
  void RecordCmdBufferStart(const vk::CommandBuffer& buffer);

  /// @brief Record a timestamp query into the provided cmd buffer to record end
  ///        time.
  void RecordCmdBufferEnd(const vk::CommandBuffer& buffer);

  /// @brief Returns true if this probe was attached to a traced frame.
  bool HasIndex() const { return index_.has_value(); }

 private:
  friend class GPUTracerVK;

  std::weak_ptr<GPUTracerVK> tracer_;
  std::optional<size_t> index_ = std::nullopt;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_GPU_TRACER_VK_H_
