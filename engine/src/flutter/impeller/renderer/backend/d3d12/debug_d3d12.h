// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEBUG_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEBUG_D3D12_H_

#include <memory>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

/// The debug layer's message queue. Errors become validation failures the way
/// Vulkan validation messages do, so a test fails when the layer objects.
class DebugD3D12 {
 public:
  /// Must run before the device is created for the layer to attach.
  static void EnableDebugLayer();

  static std::shared_ptr<DebugD3D12> Create(const ComPtr<ID3D12Device>& device);

  ~DebugD3D12();

  /// Reports every stored error and clears the queue.
  void DrainMessages();

 private:
  ComPtr<ID3D12InfoQueue> info_queue_;
  Mutex mutex_;

  explicit DebugD3D12(ComPtr<ID3D12InfoQueue> info_queue);

  DebugD3D12(const DebugD3D12&) = delete;
  DebugD3D12& operator=(const DebugD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEBUG_D3D12_H_
