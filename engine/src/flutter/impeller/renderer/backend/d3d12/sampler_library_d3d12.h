// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_LIBRARY_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_LIBRARY_D3D12_H_

#include <memory>
#include <utility>
#include <vector>

#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/descriptor_heap_d3d12.h"
#include "impeller/renderer/sampler_library.h"

namespace impeller {

class SamplerLibraryD3D12 final
    : public SamplerLibrary,
      public BackendCast<SamplerLibraryD3D12, SamplerLibrary> {
 public:
  SamplerLibraryD3D12(ComPtr<ID3D12Device> device,
                      DescriptorHeapD3D12* sampler_heap,
                      uint32_t max_sampler_anisotropy);

  ~SamplerLibraryD3D12() override;

  // |SamplerLibrary|
  raw_ptr<const Sampler> GetSampler(
      const SamplerDescriptor& descriptor) override;

 private:
  ComPtr<ID3D12Device> device_;
  DescriptorHeapD3D12* sampler_heap_ = nullptr;
  uint32_t max_sampler_anisotropy_ = 1;
  Mutex samplers_mutex_;
  std::vector<std::pair<uint64_t, std::shared_ptr<const Sampler>>> samplers_
      IPLR_GUARDED_BY(samplers_mutex_);

  SamplerLibraryD3D12(const SamplerLibraryD3D12&) = delete;
  SamplerLibraryD3D12& operator=(const SamplerLibraryD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SAMPLER_LIBRARY_D3D12_H_
