// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/fence_waiter_d3d12.h"

#include <vector>

#include "flutter/fml/thread.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"

namespace impeller {

std::shared_ptr<FenceWaiterD3D12> FenceWaiterD3D12::Create(
    const ComPtr<ID3D12Device>& device) {
  auto waiter = std::shared_ptr<FenceWaiterD3D12>(new FenceWaiterD3D12(device));
  if (!waiter->IsValid()) {
    return nullptr;
  }
  return waiter;
}

FenceWaiterD3D12::FenceWaiterD3D12(const ComPtr<ID3D12Device>& device) {
  if (!device) {
    return;
  }
  if (HRESULT result =
          device->CreateFence(0u, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence_));
      FAILED(result)) {
    VALIDATION_LOG << "Could not create fence: " << HResultToString(result);
    fence_.Reset();
    return;
  }
  waiter_event_ = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!waiter_event_) {
    VALIDATION_LOG << "Could not create fence event.";
    fence_.Reset();
    return;
  }
  waiter_thread_ = std::make_unique<std::thread>([this]() { Main(); });
}

FenceWaiterD3D12::~FenceWaiterD3D12() {
  Terminate();
  if (waiter_thread_ && waiter_thread_->joinable()) {
    waiter_thread_->join();
  }
  if (waiter_event_) {
    ::CloseHandle(waiter_event_);
  }
}

bool FenceWaiterD3D12::IsValid() const {
  return !!fence_ && waiter_event_ != nullptr;
}

uint64_t FenceWaiterD3D12::Signal(ID3D12CommandQueue* queue,
                                  fml::closure completion) {
  std::scoped_lock lock(mutex_);
  const uint64_t value = ++last_signaled_;
  if (HRESULT result = queue->Signal(fence_.Get(), value); FAILED(result)) {
    VALIDATION_LOG << "Could not signal fence: " << HResultToString(result);
  }
  if (completion) {
    pending_.emplace_back(value, std::move(completion));
    condition_.notify_one();
  }
  return value;
}

uint64_t FenceWaiterD3D12::GetLastSignaledValue() const {
  return last_signaled_.load();
}

uint64_t FenceWaiterD3D12::GetCompletedValue() const {
  return fence_ ? fence_->GetCompletedValue() : 0u;
}

void FenceWaiterD3D12::WaitFor(uint64_t value) const {
  if (!fence_) {
    return;
  }
  TRACE_EVENT0("impeller", "FenceWaiterD3D12::WaitFor");
  if (fence_->GetCompletedValue() < value) {
    HANDLE event = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (event) {
      if (SUCCEEDED(fence_->SetEventOnCompletion(value, event))) {
        ::WaitForSingleObject(event, INFINITE);
      }
      ::CloseHandle(event);
    } else {
      while (fence_->GetCompletedValue() < value) {
        ::Sleep(0);
      }
    }
  }
  // Completion closures release the resources the GPU was using, and callers
  // waiting for idle need those gone too.
  std::unique_lock lock(mutex_);
  processed_condition_.wait(lock, [this, value]() {
    return !running_callbacks_ &&
           (pending_.empty() || pending_.front().first > value);
  });
}

void FenceWaiterD3D12::Terminate() {
  {
    std::scoped_lock lock(mutex_);
    if (terminate_) {
      return;
    }
    terminate_ = true;
  }
  condition_.notify_all();
}

void FenceWaiterD3D12::Main() {
  fml::Thread::SetCurrentThreadName(
      fml::Thread::ThreadConfig("io.flutter.impeller.fence_waiter"));
  while (true) {
    uint64_t value = 0u;
    {
      std::unique_lock lock(mutex_);
      condition_.wait(lock,
                      [this]() { return terminate_ || !pending_.empty(); });
      if (pending_.empty()) {
        // Only reachable on termination with nothing left to wait for.
        return;
      }
      value = pending_.front().first;
    }
    if (fence_->GetCompletedValue() < value) {
      if (SUCCEEDED(fence_->SetEventOnCompletion(value, waiter_event_))) {
        ::WaitForSingleObject(waiter_event_, INFINITE);
      }
    }
    const uint64_t completed = fence_->GetCompletedValue();
    std::vector<fml::closure> callbacks;
    {
      std::scoped_lock lock(mutex_);
      while (!pending_.empty() && pending_.front().first <= completed) {
        callbacks.push_back(std::move(pending_.front().second));
        pending_.pop_front();
      }
      running_callbacks_ = !callbacks.empty();
    }
    for (auto& callback : callbacks) {
      callback();
    }
    {
      std::scoped_lock lock(mutex_);
      running_callbacks_ = false;
    }
    processed_condition_.notify_all();
  }
}

}  // namespace impeller
