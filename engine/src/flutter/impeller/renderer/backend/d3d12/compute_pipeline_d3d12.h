// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PIPELINE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PIPELINE_D3D12_H_

#include <memory>

#include "impeller/base/backend_cast.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/compute_pipeline_descriptor.h"
#include "impeller/renderer/pipeline.h"

namespace impeller {

class ShaderCompilerD3D12;

class ComputePipelineD3D12 final
    : public Pipeline<ComputePipelineDescriptor>,
      public BackendCast<ComputePipelineD3D12,
                         Pipeline<ComputePipelineDescriptor>> {
 public:
  /// Compiles the compute shader and builds its root signature and pipeline
  /// state. Returns null, after logging why, when the workgroup size breaks
  /// the device limits or the shader does not compile.
  static std::unique_ptr<ComputePipelineD3D12> Create(
      const ComputePipelineDescriptor& desc,
      const ComPtr<ID3D12Device>& device,
      ShaderCompilerD3D12& compiler,
      RootSignatureCacheD3D12& root_signatures,
      const std::weak_ptr<PipelineLibrary>& library);

  ~ComputePipelineD3D12() override;

  // |Pipeline|
  bool IsValid() const override;

  ID3D12PipelineState* GetPipelineState() const;

  const std::shared_ptr<RootSignatureD3D12>& GetRootSignature() const;

 private:
  std::shared_ptr<RootSignatureD3D12> root_signature_;
  ComPtr<ID3D12PipelineState> pipeline_state_;

  ComputePipelineD3D12(std::weak_ptr<PipelineLibrary> library,
                       const ComputePipelineDescriptor& desc,
                       std::shared_ptr<RootSignatureD3D12> root_signature,
                       ComPtr<ID3D12PipelineState> pipeline_state);

  ComputePipelineD3D12(const ComputePipelineD3D12&) = delete;

  ComputePipelineD3D12& operator=(const ComputePipelineD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PIPELINE_D3D12_H_
