// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_D3D11_H_

#include "impeller/base/backend_cast.h"
#include "impeller/core/sampler.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A sampler backed by an ID3D11SamplerState.
///
class SamplerD3D11 final : public Sampler,
                           public BackendCast<SamplerD3D11, Sampler> {
 public:
  SamplerD3D11(ID3D11Device* device, const SamplerDescriptor& desc);

  // |Sampler|
  ~SamplerD3D11() override;

  //----------------------------------------------------------------------------
  /// @return     The sampler state, or nullptr if creation failed.
  ///
  ID3D11SamplerState* GetSamplerState() const;

 private:
  Microsoft::WRL::ComPtr<ID3D11SamplerState> sampler_state_;

  SamplerD3D11(const SamplerD3D11&) = delete;

  SamplerD3D11& operator=(const SamplerD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_D3D11_H_
