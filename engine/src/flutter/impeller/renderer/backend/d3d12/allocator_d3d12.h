// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ALLOCATOR_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ALLOCATOR_D3D12_H_

#include <atomic>
#include <memory>

#include "impeller/core/allocator.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

class Context;

/// Allocates committed resources. Buffers that the host writes live in upload
/// heaps and stay mapped for life, readback buffers in readback heaps, and
/// everything else in default heaps.
///
/// TODO(d3d12): move to placed resources through a sub allocator (D3D12MA)
/// once the backend renders correctly, so small buffers and transient
/// attachments stop paying for a heap each.
class AllocatorD3D12 final : public Allocator {
 public:
  AllocatorD3D12(std::weak_ptr<Context> context, ComPtr<ID3D12Device> device);

  ~AllocatorD3D12() override;

  bool IsValid() const;

  // |Allocator|
  ISize GetMaxTextureSizeSupported() const override;

  // |Allocator|
  Bytes DebugGetHeapUsage() const override;

  // |Allocator|
  void DebugTraceMemoryStatistics() const override;

 private:
  std::weak_ptr<Context> context_;
  ComPtr<ID3D12Device> device_;
  std::atomic<uint64_t> allocated_bytes_ = 0u;

  // |Allocator|
  std::shared_ptr<DeviceBuffer> OnCreateBuffer(
      const DeviceBufferDescriptor& desc) override;

  // |Allocator|
  std::shared_ptr<Texture> OnCreateTexture(const TextureDescriptor& desc,
                                           bool threadsafe) override;

  AllocatorD3D12(const AllocatorD3D12&) = delete;
  AllocatorD3D12& operator=(const AllocatorD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ALLOCATOR_D3D12_H_
