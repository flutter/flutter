// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/sampler_d3d12.h"

namespace impeller {

SamplerD3D12::SamplerD3D12(const SamplerDescriptor& desc,
                           DescriptorSlotD3D12 slot)
    : Sampler(desc), slot_(slot) {}

SamplerD3D12::~SamplerD3D12() = default;

bool SamplerD3D12::IsValid() const {
  return slot_.IsValid();
}

D3D12_GPU_DESCRIPTOR_HANDLE SamplerD3D12::GetGPUHandle() const {
  return slot_.gpu;
}

const DescriptorSlotD3D12& SamplerD3D12::GetSlot() const {
  return slot_;
}

}  // namespace impeller
