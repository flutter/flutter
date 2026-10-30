// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DESCRIPTOR_HEAP_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DESCRIPTOR_HEAP_D3D12_H_

#include <cstdint>
#include <optional>
#include <string_view>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

/// A single descriptor in a heap. The GPU handle is zero for heaps that are
/// not shader visible.
struct DescriptorSlotD3D12 {
  D3D12_CPU_DESCRIPTOR_HANDLE cpu = {};
  D3D12_GPU_DESCRIPTOR_HANDLE gpu = {};
  uint32_t index = kInvalidIndex;

  static constexpr uint32_t kInvalidIndex = ~0u;

  bool IsValid() const { return index != kInvalidIndex; }
};

/// A descriptor heap handed out one descriptor at a time from a free list.
///
/// Textures keep their views for their whole life and samplers for the life of
/// the context, so the shader visible heaps hold every view at a fixed index
/// and a draw binds tables that point straight at them. Nothing is copied per
/// draw.
class DescriptorHeapD3D12 {
 public:
  DescriptorHeapD3D12(const ComPtr<ID3D12Device>& device,
                      D3D12_DESCRIPTOR_HEAP_TYPE type,
                      uint32_t capacity,
                      bool shader_visible,
                      std::string_view label);

  ~DescriptorHeapD3D12();

  bool IsValid() const;

  D3D12_DESCRIPTOR_HEAP_TYPE GetType() const;

  ID3D12DescriptorHeap* GetHeap() const;

  bool IsShaderVisible() const;

  uint32_t GetCapacity() const;

  /// Returns the number of descriptors currently handed out.
  uint32_t GetAllocatedCount() const;

  std::optional<DescriptorSlotD3D12> Allocate();

  void Free(const DescriptorSlotD3D12& slot);

 private:
  ComPtr<ID3D12DescriptorHeap> heap_;
  D3D12_DESCRIPTOR_HEAP_TYPE type_;
  uint32_t capacity_ = 0;
  uint32_t increment_ = 0;
  bool shader_visible_ = false;
  D3D12_CPU_DESCRIPTOR_HANDLE cpu_start_ = {};
  D3D12_GPU_DESCRIPTOR_HANDLE gpu_start_ = {};
  mutable Mutex mutex_;
  uint32_t next_unused_ IPLR_GUARDED_BY(mutex_) = 0;
  std::vector<uint32_t> free_list_ IPLR_GUARDED_BY(mutex_);

  DescriptorHeapD3D12(const DescriptorHeapD3D12&) = delete;
  DescriptorHeapD3D12& operator=(const DescriptorHeapD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DESCRIPTOR_HEAP_D3D12_H_
