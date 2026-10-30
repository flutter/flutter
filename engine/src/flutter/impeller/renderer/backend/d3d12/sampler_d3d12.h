// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_D3D12_H_

#include "impeller/base/backend_cast.h"
#include "impeller/core/sampler.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/descriptor_heap_d3d12.h"

namespace impeller {

/// A sampler is one descriptor in the shader visible sampler heap for the life
/// of the library that owns it.
class SamplerD3D12 final : public Sampler,
                           public BackendCast<SamplerD3D12, Sampler> {
 public:
  SamplerD3D12(const SamplerDescriptor& desc, DescriptorSlotD3D12 slot);

  ~SamplerD3D12() override;

  bool IsValid() const;

  D3D12_GPU_DESCRIPTOR_HANDLE GetGPUHandle() const;

  const DescriptorSlotD3D12& GetSlot() const;

 private:
  DescriptorSlotD3D12 slot_;

  SamplerD3D12(const SamplerD3D12&) = delete;
  SamplerD3D12& operator=(const SamplerD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_D3D12_H_
