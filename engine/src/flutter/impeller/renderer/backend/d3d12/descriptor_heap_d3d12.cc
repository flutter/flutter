// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/descriptor_heap_d3d12.h"

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "impeller/base/validation.h"

namespace impeller {

DescriptorHeapD3D12::DescriptorHeapD3D12(const ComPtr<ID3D12Device>& device,
                                         D3D12_DESCRIPTOR_HEAP_TYPE type,
                                         uint32_t capacity,
                                         bool shader_visible,
                                         std::string_view label)
    : type_(type), capacity_(capacity), shader_visible_(shader_visible) {
  if (!device || capacity == 0) {
    return;
  }
  D3D12_DESCRIPTOR_HEAP_DESC desc = {};
  desc.Type = type;
  desc.NumDescriptors = capacity;
  desc.Flags = shader_visible ? D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE
                              : D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
  if (HRESULT result =
          device->CreateDescriptorHeap(&desc, IID_PPV_ARGS(&heap_));
      FAILED(result)) {
    VALIDATION_LOG << "Could not create descriptor heap " << label << ": "
                   << HResultToString(result);
    heap_.Reset();
    return;
  }
  heap_->SetName(fml::Utf8ToWideString(std::string(label)).c_str());
  increment_ = device->GetDescriptorHandleIncrementSize(type);
  cpu_start_ = heap_->GetCPUDescriptorHandleForHeapStart();
  if (shader_visible) {
    gpu_start_ = heap_->GetGPUDescriptorHandleForHeapStart();
  }
}

DescriptorHeapD3D12::~DescriptorHeapD3D12() = default;

bool DescriptorHeapD3D12::IsValid() const {
  return !!heap_;
}

D3D12_DESCRIPTOR_HEAP_TYPE DescriptorHeapD3D12::GetType() const {
  return type_;
}

ID3D12DescriptorHeap* DescriptorHeapD3D12::GetHeap() const {
  return heap_.Get();
}

bool DescriptorHeapD3D12::IsShaderVisible() const {
  return shader_visible_;
}

uint32_t DescriptorHeapD3D12::GetCapacity() const {
  return capacity_;
}

uint32_t DescriptorHeapD3D12::GetAllocatedCount() const {
  Lock lock(mutex_);
  return next_unused_ - static_cast<uint32_t>(free_list_.size());
}

std::optional<DescriptorSlotD3D12> DescriptorHeapD3D12::Allocate() {
  if (!heap_) {
    return std::nullopt;
  }
  uint32_t index = DescriptorSlotD3D12::kInvalidIndex;
  {
    Lock lock(mutex_);
    if (!free_list_.empty()) {
      index = free_list_.back();
      free_list_.pop_back();
    } else if (next_unused_ < capacity_) {
      index = next_unused_++;
    }
  }
  if (index == DescriptorSlotD3D12::kInvalidIndex) {
    VALIDATION_LOG << "Descriptor heap exhausted (capacity " << capacity_
                   << ").";
    return std::nullopt;
  }
  DescriptorSlotD3D12 slot;
  slot.index = index;
  slot.cpu.ptr = cpu_start_.ptr + static_cast<SIZE_T>(index) * increment_;
  if (shader_visible_) {
    slot.gpu.ptr = gpu_start_.ptr + static_cast<UINT64>(index) * increment_;
  }
  return slot;
}

void DescriptorHeapD3D12::Free(const DescriptorSlotD3D12& slot) {
  if (!slot.IsValid()) {
    return;
  }
  Lock lock(mutex_);
  free_list_.push_back(slot.index);
}

}  // namespace impeller
