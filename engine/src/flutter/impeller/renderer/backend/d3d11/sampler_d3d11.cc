// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/sampler_d3d11.h"

#include <algorithm>
#include <ios>

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/formats_d3d11.h"

namespace impeller {

SamplerD3D11::SamplerD3D11(ID3D11Device* device, const SamplerDescriptor& desc)
    : Sampler(desc) {
  if (device == nullptr) {
    return;
  }
  const uint32_t max_anisotropy =
      std::clamp<uint32_t>(desc.max_anisotropy, 1u, D3D11_REQ_MAXANISOTROPY);

  D3D11_SAMPLER_DESC sampler_desc = {};
  sampler_desc.Filter = ToD3D11Filter(desc.min_filter, desc.mag_filter,
                                      desc.mip_filter, max_anisotropy);
  sampler_desc.AddressU = ToD3D11AddressMode(desc.width_address_mode);
  sampler_desc.AddressV = ToD3D11AddressMode(desc.height_address_mode);
  sampler_desc.AddressW = ToD3D11AddressMode(desc.depth_address_mode);
  sampler_desc.MipLODBias = 0.0f;
  sampler_desc.MaxAnisotropy = max_anisotropy;
  sampler_desc.ComparisonFunc = D3D11_COMPARISON_NEVER;
  // Transparent black border for the decal address mode.
  sampler_desc.BorderColor[0] = 0.0f;
  sampler_desc.BorderColor[1] = 0.0f;
  sampler_desc.BorderColor[2] = 0.0f;
  sampler_desc.BorderColor[3] = 0.0f;
  sampler_desc.MinLOD = 0.0f;
  // MipFilter::kBase only ever samples the base level.
  sampler_desc.MaxLOD =
      desc.mip_filter == MipFilter::kBase ? 0.0f : D3D11_FLOAT32_MAX;

  HRESULT hr =
      device->CreateSamplerState(&sampler_desc, sampler_state_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create D3D11 sampler state. HRESULT: 0x"
                   << std::hex << hr;
    sampler_state_.Reset();
    return;
  }
  SetD3D11DebugName(sampler_state_.Get(), desc.label);
}

// |Sampler|
SamplerD3D11::~SamplerD3D11() = default;

ID3D11SamplerState* SamplerD3D11::GetSamplerState() const {
  return sampler_state_.Get();
}

}  // namespace impeller
