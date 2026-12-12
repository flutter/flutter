// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/sampler_library_d3d11.h"

#include <algorithm>

#include "impeller/renderer/backend/d3d11/sampler_d3d11.h"

namespace impeller {

SamplerLibraryD3D11::SamplerLibraryD3D11(
    Microsoft::WRL::ComPtr<ID3D11Device> device)
    : device_(std::move(device)) {}

SamplerLibraryD3D11::~SamplerLibraryD3D11() = default;

// |SamplerLibrary|
raw_ptr<const Sampler> SamplerLibraryD3D11::GetSampler(
    const SamplerDescriptor& desc) {
  SamplerDescriptor desc_copy = desc;
  desc_copy.max_anisotropy = static_cast<uint8_t>(std::clamp<uint32_t>(
      desc_copy.max_anisotropy, 1u, D3D11_REQ_MAXANISOTROPY));
  const uint64_t key = SamplerDescriptor::ToKey(desc_copy);
  {
    Lock lock(samplers_mutex_);
    if (auto sampler = FindSampler(key)) {
      return sampler;
    }
  }
  if (!device_) {
    return raw_ptr<const Sampler>(nullptr);
  }
  auto sampler = std::make_shared<SamplerD3D11>(device_.Get(), desc_copy);
  if (!sampler->GetSamplerState()) {
    return raw_ptr<const Sampler>(nullptr);
  }
  Lock lock(samplers_mutex_);
  if (auto existing = FindSampler(key)) {
    return existing;
  }
  samplers_.push_back(std::make_pair(key, std::move(sampler)));
  return raw_ptr(samplers_.back().second);
}

raw_ptr<const Sampler> SamplerLibraryD3D11::FindSampler(uint64_t key) const {
  for (const auto& [sampler_key, sampler] : samplers_) {
    if (sampler_key == key) {
      return raw_ptr(sampler);
    }
  }
  return raw_ptr<const Sampler>(nullptr);
}

}  // namespace impeller
