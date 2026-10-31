// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEVICE_BUFFER_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEVICE_BUFFER_D3D12_H_

#include "impeller/base/backend_cast.h"
#include "impeller/core/device_buffer.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

class DeviceBufferD3D12 final
    : public DeviceBuffer,
      public BackendCast<DeviceBufferD3D12, DeviceBuffer> {
 public:
  DeviceBufferD3D12(DeviceBufferDescriptor desc,
                    ComPtr<ID3D12Resource> resource,
                    D3D12_HEAP_TYPE heap_type,
                    uint8_t* mapped,
                    D3D12_RESOURCE_STATES state);

  ~DeviceBufferD3D12() override;

  ID3D12Resource* GetResource() const;

  D3D12_GPU_VIRTUAL_ADDRESS GetGPUAddress() const;

  D3D12_HEAP_TYPE GetHeapType() const;

  /// Upload and readback heap buffers have one fixed state for life. Other
  /// buffers track theirs here in recording order, as the union of the read
  /// states used since the last write or decay.
  D3D12_RESOURCE_STATES GetState() const;

  /// Makes the buffer usable in `state`. Reads are reached by promotion from
  /// the common state and by widening, so only a write state, or leaving one,
  /// records a barrier.
  void TransitionTo(ID3D12GraphicsCommandList* list,
                    D3D12_RESOURCE_STATES state) const;

  /// Records that the batch the buffer was used in has been submitted, after
  /// which the buffer is back in the common state.
  void MarkDecayed() const;

  // |DeviceBuffer|
  uint8_t* OnGetContents() const override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label) override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label, Range range) override;

 private:
  ComPtr<ID3D12Resource> resource_;
  D3D12_HEAP_TYPE heap_type_;
  uint8_t* mapped_ = nullptr;
  mutable D3D12_RESOURCE_STATES state_;

  // |DeviceBuffer|
  bool OnCopyHostBuffer(const uint8_t* source,
                        Range source_range,
                        size_t offset) override;

  DeviceBufferD3D12(const DeviceBufferD3D12&) = delete;
  DeviceBufferD3D12& operator=(const DeviceBufferD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_DEVICE_BUFFER_D3D12_H_
