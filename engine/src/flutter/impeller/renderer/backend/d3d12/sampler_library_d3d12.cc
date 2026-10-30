// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/sampler_library_d3d12.h"

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/sampler_d3d12.h"

namespace impeller {

SamplerLibraryD3D12::SamplerLibraryD3D12(ComPtr<ID3D12Device> device,
                                         DescriptorHeapD3D12* sampler_heap,
                                         uint32_t max_sampler_anisotropy)
    : device_(std::move(device)),
      sampler_heap_(sampler_heap),
      max_sampler_anisotropy_(max_sampler_anisotropy) {}

SamplerLibraryD3D12::~SamplerLibraryD3D12() {
  Lock lock(samplers_mutex_);
  for (const auto& [key, sampler] : samplers_) {
    sampler_heap_->Free(SamplerD3D12::Cast(*sampler).GetSlot());
  }
}

raw_ptr<const Sampler> SamplerLibraryD3D12::GetSampler(
    const SamplerDescriptor& descriptor) {
  const uint64_t key = SamplerDescriptor::ToKey(descriptor);
  Lock lock(samplers_mutex_);
  for (const auto& [sampler_key, sampler] : samplers_) {
    if (sampler_key == key) {
      return raw_ptr(sampler);
    }
  }
  auto slot = sampler_heap_->Allocate();
  if (!slot.has_value()) {
    VALIDATION_LOG << "Out of sampler descriptors.";
    return raw_ptr<const Sampler>(nullptr);
  }
  const D3D12_SAMPLER_DESC desc =
      ToD3D12SamplerDesc(descriptor, max_sampler_anisotropy_);
  device_->CreateSampler(&desc, slot->cpu);
  auto sampler = std::make_shared<SamplerD3D12>(descriptor, slot.value());
  samplers_.emplace_back(key, sampler);
  return raw_ptr<const Sampler>(sampler);
}

}  // namespace impeller
