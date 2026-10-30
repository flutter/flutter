// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_POOL_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_POOL_D3D12_H_

#include <memory>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

/// A command allocator and the list recorded into it. The two travel
/// together, since a list must be reset against an allocator and an
/// allocator may only be reset once its lists have executed.
struct CommandListEntryD3D12 {
  ComPtr<ID3D12CommandAllocator> allocator;
  ComPtr<ID3D12GraphicsCommandList> list;

  bool IsValid() const { return allocator && list; }
};

/// Recycles command allocators and lists. Entries come back to the pool from
/// the fence waiter once the GPU is done with them, so acquiring resets both
/// without checking.
class CommandPoolD3D12 {
 public:
  explicit CommandPoolD3D12(ComPtr<ID3D12Device> device);

  ~CommandPoolD3D12();

  /// A list open for recording, with its allocator reset.
  CommandListEntryD3D12 Acquire();

  void Recycle(CommandListEntryD3D12 entry);

  size_t GetPooledCount() const;

 private:
  ComPtr<ID3D12Device> device_;
  mutable Mutex mutex_;
  std::vector<CommandListEntryD3D12> pool_ IPLR_GUARDED_BY(mutex_);

  CommandPoolD3D12(const CommandPoolD3D12&) = delete;
  CommandPoolD3D12& operator=(const CommandPoolD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_POOL_D3D12_H_
