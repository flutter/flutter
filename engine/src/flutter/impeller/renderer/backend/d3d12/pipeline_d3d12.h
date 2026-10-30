// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_D3D12_H_

#include <memory>
#include <string>
#include <vector>

#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/pipeline.h"
#include "impeller/renderer/pipeline_descriptor.h"

namespace impeller {

class ShaderCompilerD3D12;
class ShaderFunctionD3D12;

/// Formats specialization constants as the macros SPIRV-Cross declared for
/// them, so a pipeline variant is a recompile with different defines.
std::vector<std::pair<std::string, std::string>> SpecializationMacrosD3D12(
    const std::vector<Scalar>& constants);

class PipelineD3D12 final
    : public Pipeline<PipelineDescriptor>,
      public BackendCast<PipelineD3D12, Pipeline<PipelineDescriptor>> {
 public:
  static std::unique_ptr<PipelineD3D12> Create(
      const PipelineDescriptor& desc,
      const ComPtr<ID3D12Device>& device,
      ShaderCompilerD3D12& compiler,
      RootSignatureCacheD3D12& root_signatures,
      const std::weak_ptr<PipelineLibrary>& library);

  ~PipelineD3D12() override;

  // |Pipeline|
  bool IsValid() const override;

  /// The pipeline state for a draw. Strip topologies read the primitive
  /// restart index, whose width is only known at draw time, so those keep
  /// one state per index type.
  ///
  /// TODO(d3d12): the restart variants are created on first use on the
  /// raster thread. Measure whether they should be built eagerly instead.
  ID3D12PipelineState* GetPipelineState(IndexType index_type) const;

  const std::shared_ptr<RootSignatureD3D12>& GetRootSignature() const;

  D3D_PRIMITIVE_TOPOLOGY GetTopology() const;

  /// The vertex stride of an input slot, zero when the slot is unused.
  uint32_t GetVertexStride(uint32_t slot) const;

 private:
  struct VariantSource;

  std::shared_ptr<RootSignatureD3D12> root_signature_;
  ComPtr<ID3D12PipelineState> pipeline_state_;
  D3D_PRIMITIVE_TOPOLOGY topology_ = D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
  std::vector<uint32_t> strides_;
  std::unique_ptr<VariantSource> variant_source_;
  mutable Mutex variants_mutex_;
  mutable ComPtr<ID3D12PipelineState> strip_cut_16_
      IPLR_GUARDED_BY(variants_mutex_);
  mutable ComPtr<ID3D12PipelineState> strip_cut_32_
      IPLR_GUARDED_BY(variants_mutex_);
  bool is_valid_ = false;

  PipelineD3D12(std::weak_ptr<PipelineLibrary> library,
                const PipelineDescriptor& desc,
                std::shared_ptr<RootSignatureD3D12> root_signature,
                ComPtr<ID3D12PipelineState> pipeline_state,
                std::unique_ptr<VariantSource> variant_source,
                std::vector<uint32_t> strides);

  PipelineD3D12(const PipelineD3D12&) = delete;
  PipelineD3D12& operator=(const PipelineD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_D3D12_H_
