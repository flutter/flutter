// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/command_pool_d3d12.h"

#include "impeller/base/validation.h"

namespace impeller {

CommandPoolD3D12::CommandPoolD3D12(ComPtr<ID3D12Device> device)
    : device_(std::move(device)) {}

CommandPoolD3D12::~CommandPoolD3D12() = default;

CommandListEntryD3D12 CommandPoolD3D12::Acquire() {
  CommandListEntryD3D12 entry;
  {
    Lock lock(mutex_);
    if (!pool_.empty()) {
      entry = std::move(pool_.back());
      pool_.pop_back();
    }
  }
  if (entry.IsValid()) {
    if (FAILED(entry.allocator->Reset())) {
      VALIDATION_LOG << "Could not reset a recycled command allocator.";
      return {};
    }
    if (FAILED(entry.list->Reset(entry.allocator.Get(), nullptr))) {
      VALIDATION_LOG << "Could not reset a recycled command list.";
      return {};
    }
    return entry;
  }
  HRESULT result = device_->CreateCommandAllocator(
      D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&entry.allocator));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create command allocator: "
                   << HResultToString(result);
    return {};
  }
  // Lists are created open for recording.
  result = device_->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                      entry.allocator.Get(), nullptr,
                                      IID_PPV_ARGS(&entry.list));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create command list: "
                   << HResultToString(result);
    return {};
  }
  return entry;
}

void CommandPoolD3D12::Recycle(CommandListEntryD3D12 entry) {
  if (!entry.IsValid()) {
    return;
  }
  Lock lock(mutex_);
  pool_.push_back(std::move(entry));
}

size_t CommandPoolD3D12::GetPooledCount() const {
  Lock lock(mutex_);
  return pool_.size();
}

}  // namespace impeller
