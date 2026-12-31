// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_D3D11_H_

#include <array>
#include <memory>

#include "impeller/base/backend_cast.h"
#include "impeller/core/formats.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/backend/d3d11/shader_function_d3d11.h"
#include "impeller/renderer/pipeline.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      The DXGI format used to read a vertex attribute of the given
///             format, or DXGI_FORMAT_UNKNOWN if D3D11 has no equivalent
///             vertex format (3 component 8 and 16 bit formats).
///
DXGI_FORMAT ToDXGIVertexFormat(VertexAttributeFormat format);

//------------------------------------------------------------------------------
/// @brief      The D3D11 primitive topology for a primitive type, or
///             D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED if it is not supported
///             (triangle fans).
///
D3D11_PRIMITIVE_TOPOLOGY ToD3D11PrimitiveTopology(PrimitiveType type);

D3D11_BLEND ToD3D11Blend(BlendFactor factor, bool is_alpha);

D3D11_BLEND_OP ToD3D11BlendOp(BlendOperation op);

D3D11_COMPARISON_FUNC ToD3D11ComparisonFunc(CompareFunction func);

D3D11_STENCIL_OP ToD3D11StencilOp(StencilOperation op);

//------------------------------------------------------------------------------
/// @brief      A render pipeline: the compiled vertex and pixel shaders and
///             the D3D11 fixed function state objects described by a pipeline
///             descriptor.
///
///             D3D11 state objects do not depend on the render target formats
///             or sample counts, so those parts of the descriptor are unused.
///
class PipelineD3D11 final
    : public Pipeline<PipelineDescriptor>,
      public BackendCast<PipelineD3D11, Pipeline<PipelineDescriptor>> {
 public:
  /// The maximum number of vertex buffer bindings.
  static constexpr size_t kMaxVertexBufferBindings =
      D3D11_IA_VERTEX_INPUT_RESOURCE_SLOT_COUNT;

  //----------------------------------------------------------------------------
  /// @brief      Compiles the shaders and creates the state objects for the
  ///             descriptor. May be called on any thread.
  ///
  /// @return     The pipeline, or nullptr on failure.
  ///
  static std::shared_ptr<PipelineD3D11> Create(
      ID3D11Device* device,
      std::weak_ptr<PipelineLibrary> library,
      const PipelineDescriptor& desc);

  // |Pipeline|
  ~PipelineD3D11() override;

  // |Pipeline|
  bool IsValid() const override;

  ID3D11VertexShader* GetVertexShader() const;

  ID3D11PixelShader* GetPixelShader() const;

  /// May be nullptr if the vertex shader has no inputs.
  ID3D11InputLayout* GetInputLayout() const;

  ID3D11BlendState* GetBlendState() const;

  ID3D11DepthStencilState* GetDepthStencilState() const;

  ID3D11RasterizerState* GetRasterizerState() const;

  D3D11_PRIMITIVE_TOPOLOGY GetPrimitiveTopology() const;

  //----------------------------------------------------------------------------
  /// @return     The stride of the vertex buffer bound at the given index, or
  ///             0 if the vertex descriptor doesn't describe the binding.
  ///
  UINT GetVertexBufferStride(size_t binding) const;

  //----------------------------------------------------------------------------
  /// @return     The resources reflected from the shader for the stage, or
  ///             nullptr if the pipeline has no shader for the stage.
  ///
  const ShaderResourcesD3D11* GetShaderResources(ShaderStage stage) const;

 private:
  std::shared_ptr<const CompiledShaderD3D11> vertex_shader_;
  std::shared_ptr<const CompiledShaderD3D11> fragment_shader_;
  Microsoft::WRL::ComPtr<ID3D11InputLayout> input_layout_;
  Microsoft::WRL::ComPtr<ID3D11BlendState> blend_state_;
  Microsoft::WRL::ComPtr<ID3D11DepthStencilState> depth_stencil_state_;
  Microsoft::WRL::ComPtr<ID3D11RasterizerState> rasterizer_state_;
  D3D11_PRIMITIVE_TOPOLOGY topology_ = D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED;
  std::array<UINT, kMaxVertexBufferBindings> vertex_buffer_strides_ = {};
  bool is_valid_ = false;

  PipelineD3D11(std::weak_ptr<PipelineLibrary> library,
                const PipelineDescriptor& desc);

  bool Setup(ID3D11Device* device);

  PipelineD3D11(const PipelineD3D11&) = delete;

  PipelineD3D11& operator=(const PipelineD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_D3D11_H_
