// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FENCE_WAITER_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FENCE_WAITER_D3D12_H_

#include <atomic>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>

#include "flutter/fml/closure.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

/// One monotonically increasing fence for the whole context. Every submission
/// signals the next value, and a waiter thread runs the submission's
/// completion closure once the GPU has passed it.
class FenceWaiterD3D12 {
 public:
  static std::shared_ptr<FenceWaiterD3D12> Create(
      const ComPtr<ID3D12Device>& device);

  ~FenceWaiterD3D12();

  bool IsValid() const;

  /// Signals the fence on `queue` after the work already enqueued on it and
  /// returns the value signaled. `completion` runs on the waiter thread.
  uint64_t Signal(ID3D12CommandQueue* queue, fml::closure completion);

  uint64_t GetLastSignaledValue() const;

  uint64_t GetCompletedValue() const;

  /// Blocks the calling thread until the GPU passes `value` and every
  /// completion closure up to it has run.
  void WaitFor(uint64_t value) const;

  void Terminate();

 private:
  ComPtr<ID3D12Fence> fence_;
  HANDLE waiter_event_ = nullptr;
  std::unique_ptr<std::thread> waiter_thread_;
  mutable std::mutex mutex_;
  std::condition_variable condition_;
  mutable std::condition_variable processed_condition_;
  std::deque<std::pair<uint64_t, fml::closure>> pending_;
  std::atomic<uint64_t> last_signaled_ = 0u;
  // Set while the waiter thread is running a batch of completion closures,
  // which happens outside the lock.
  bool running_callbacks_ = false;
  bool terminate_ = false;

  explicit FenceWaiterD3D12(const ComPtr<ID3D12Device>& device);

  void Main();

  FenceWaiterD3D12(const FenceWaiterD3D12&) = delete;
  FenceWaiterD3D12& operator=(const FenceWaiterD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FENCE_WAITER_D3D12_H_
