// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_LIBRARY_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_LIBRARY_D3D11_H_

#include <memory>
#include <utility>
#include <vector>

#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/sampler_library.h"

namespace impeller {

class SamplerLibraryD3D11 final
    : public SamplerLibrary,
      public BackendCast<SamplerLibraryD3D11, SamplerLibrary> {
 public:
  explicit SamplerLibraryD3D11(Microsoft::WRL::ComPtr<ID3D11Device> device);

  // |SamplerLibrary|
  ~SamplerLibraryD3D11() override;

  // |SamplerLibrary|
  raw_ptr<const Sampler> GetSampler(
      const SamplerDescriptor& descriptor) override;

 private:
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Mutex samplers_mutex_;
  std::vector<std::pair<uint64_t, std::shared_ptr<const Sampler>>> samplers_
      IPLR_GUARDED_BY(samplers_mutex_);

  raw_ptr<const Sampler> FindSampler(uint64_t key) const
      IPLR_REQUIRES(samplers_mutex_);

  SamplerLibraryD3D11(const SamplerLibraryD3D11&) = delete;

  SamplerLibraryD3D11& operator=(const SamplerLibraryD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SAMPLER_LIBRARY_D3D11_H_
