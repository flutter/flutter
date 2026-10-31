// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"

#include <cstring>

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "impeller/base/validation.h"

namespace impeller {

DeviceBufferD3D12::DeviceBufferD3D12(DeviceBufferDescriptor desc,
                                     ComPtr<ID3D12Resource> resource,
                                     D3D12_HEAP_TYPE heap_type,
                                     uint8_t* mapped,
                                     D3D12_RESOURCE_STATES state)
    : DeviceBuffer(desc),
      resource_(std::move(resource)),
      heap_type_(heap_type),
      mapped_(mapped),
      state_(state) {}

DeviceBufferD3D12::~DeviceBufferD3D12() {
  if (resource_ && mapped_) {
    resource_->Unmap(0, nullptr);
  }
}

ID3D12Resource* DeviceBufferD3D12::GetResource() const {
  return resource_.Get();
}

D3D12_GPU_VIRTUAL_ADDRESS DeviceBufferD3D12::GetGPUAddress() const {
  return resource_ ? resource_->GetGPUVirtualAddress() : 0u;
}

D3D12_HEAP_TYPE DeviceBufferD3D12::GetHeapType() const {
  return heap_type_;
}

D3D12_RESOURCE_STATES DeviceBufferD3D12::GetState() const {
  return state_;
}

namespace {

bool IsReadState(D3D12_RESOURCE_STATES state) {
  return state != D3D12_RESOURCE_STATE_COMMON &&
         (state & ~D3D12_RESOURCE_STATE_GENERIC_READ) == 0;
}

}  // namespace

void DeviceBufferD3D12::TransitionTo(ID3D12GraphicsCommandList* list,
                                     D3D12_RESOURCE_STATES state) const {
  if (heap_type_ == D3D12_HEAP_TYPE_UPLOAD ||
      heap_type_ == D3D12_HEAP_TYPE_READBACK) {
    // Upload and readback heaps may not change state.
    return;
  }
  if (!list || state == D3D12_RESOURCE_STATE_COMMON ||
      (state_ & state) == state) {
    return;
  }
  // A buffer is promoted from the common state to any state without a
  // barrier, and a promoted read state widens to further read states the same
  // way. Promotion also keeps command lists correct when they execute in a
  // different order than they were recorded (a root pass records first and
  // runs after its subpasses): a barrier recorded from the common state would
  // not match the state another list promoted the buffer to first.
  // TODO(d3d12): a write recorded after a read of the same buffer but executed
  // before it still records a barrier from the read state. No engine pass
  // writes a buffer the GPU reads elsewhere in the same frame; a Flutter GPU
  // compute pass that does needs its own command buffer and submission.
  if (state_ == D3D12_RESOURCE_STATE_COMMON) {
    state_ = state;
    return;
  }
  if (IsReadState(state_) && IsReadState(state)) {
    state_ |= state;
    return;
  }
  D3D12_RESOURCE_BARRIER barrier = {};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource_.Get();
  barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  barrier.Transition.StateBefore = state_;
  barrier.Transition.StateAfter = state;
  list->ResourceBarrier(1, &barrier);
  state_ = state;
}

void DeviceBufferD3D12::MarkDecayed() const {
  if (heap_type_ == D3D12_HEAP_TYPE_UPLOAD ||
      heap_type_ == D3D12_HEAP_TYPE_READBACK) {
    return;
  }
  state_ = D3D12_RESOURCE_STATE_COMMON;
}

uint8_t* DeviceBufferD3D12::OnGetContents() const {
  return mapped_;
}

bool DeviceBufferD3D12::OnCopyHostBuffer(const uint8_t* source,
                                         Range source_range,
                                         size_t offset) {
  if (!mapped_) {
    VALIDATION_LOG << "Cannot copy into a buffer that is not host visible.";
    return false;
  }
  if (offset + source_range.length > desc_.size) {
    VALIDATION_LOG << "Host copy would overflow the device buffer.";
    return false;
  }
  if (source_range.length == 0u) {
    return true;
  }
  ::memcpy(mapped_ + offset, source + source_range.offset, source_range.length);
  return true;
}

bool DeviceBufferD3D12::SetLabel(std::string_view label) {
#ifdef IMPELLER_DEBUG
  if (resource_ && !label.empty()) {
    resource_->SetName(fml::Utf8ToWideString(std::string(label)).c_str());
  }
#endif  // IMPELLER_DEBUG
  return true;
}

bool DeviceBufferD3D12::SetLabel(std::string_view label, Range range) {
  return SetLabel(label);
}

}  // namespace impeller
