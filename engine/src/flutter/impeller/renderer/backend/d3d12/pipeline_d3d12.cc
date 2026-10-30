// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/pipeline_d3d12.h"

#include <cmath>
#include <cstdio>

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"
#include "impeller/renderer/backend/d3d12/stage_linkage_d3d12.h"
#include "impeller/renderer/vertex_descriptor.h"

namespace impeller {

/// Everything needed to rebuild the state object with a different strip cut
/// value. Kept only for strip topologies.
struct PipelineD3D12::VariantSource {
  ComPtr<ID3D12Device> device;
  ComPtr<ID3DBlob> vertex_shader;
  ComPtr<ID3DBlob> fragment_shader;
  std::vector<D3D12_INPUT_ELEMENT_DESC> input_elements;
  D3D12_GRAPHICS_PIPELINE_STATE_DESC desc = {};
  std::string label;
};

std::vector<std::pair<std::string, std::string>> SpecializationMacrosD3D12(
    const std::vector<Scalar>& constants) {
  std::vector<std::pair<std::string, std::string>> macros;
  macros.reserve(constants.size());
  for (size_t i = 0; i < constants.size(); i++) {
    char value[64];
    ::snprintf(value, sizeof(value), "%.9g", static_cast<double>(constants[i]));
    std::string text(value);
    const bool has_fraction = text.find_first_of(".eEn") != std::string::npos;
    if (!has_fraction) {
      text += ".0";
    }
    text += "f";
    macros.emplace_back("SPIRV_CROSS_CONSTANT_ID_" + std::to_string(i), text);
  }
  return macros;
}

static std::vector<ShaderCompilerD3D12::Macro> ToCompilerMacros(
    const std::vector<std::pair<std::string, std::string>>& macros) {
  std::vector<ShaderCompilerD3D12::Macro> result;
  result.reserve(macros.size());
  for (const auto& [name, value] : macros) {
    result.push_back({name, value});
  }
  return result;
}

static ComPtr<ID3D12PipelineState> CreateStateObject(
    const ComPtr<ID3D12Device>& device,
    D3D12_GRAPHICS_PIPELINE_STATE_DESC desc,
    const std::vector<D3D12_INPUT_ELEMENT_DESC>& input_elements,
    D3D12_INDEX_BUFFER_STRIP_CUT_VALUE strip_cut,
    const std::string& label) {
  TRACE_EVENT1("impeller", "CreateGraphicsPipelineState", "label",
               label.c_str());
  desc.InputLayout.pInputElementDescs =
      input_elements.empty() ? nullptr : input_elements.data();
  desc.InputLayout.NumElements = static_cast<UINT>(input_elements.size());
  desc.IBStripCutValue = strip_cut;
  ComPtr<ID3D12PipelineState> state;
  const HRESULT result =
      device->CreateGraphicsPipelineState(&desc, IID_PPV_ARGS(&state));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create pipeline state for " << label << ": "
                   << HResultToString(result);
    return nullptr;
  }
#ifdef IMPELLER_DEBUG
  state->SetName(fml::Utf8ToWideString(label).c_str());
#endif  // IMPELLER_DEBUG
  return state;
}

std::unique_ptr<PipelineD3D12> PipelineD3D12::Create(
    const PipelineDescriptor& desc,
    const ComPtr<ID3D12Device>& device,
    ShaderCompilerD3D12& compiler,
    RootSignatureCacheD3D12& root_signatures,
    const std::weak_ptr<PipelineLibrary>& library) {
  TRACE_EVENT1("impeller", "PipelineD3D12::Create", "label",
               desc.GetLabel().data());
  const std::string label(desc.GetLabel());

  const ShaderFunctionD3D12* vertex_function = nullptr;
  const ShaderFunctionD3D12* fragment_function = nullptr;
  for (const auto& [stage, function] : desc.GetStageEntrypoints()) {
    switch (stage) {
      case ShaderStage::kVertex:
        vertex_function = ShaderFunctionD3D12::Cast(function.get());
        break;
      case ShaderStage::kFragment:
        fragment_function = ShaderFunctionD3D12::Cast(function.get());
        break;
      case ShaderStage::kCompute:
      case ShaderStage::kUnknown:
        VALIDATION_LOG << "Unsupported shader stage in render pipeline "
                       << label;
        return nullptr;
    }
  }
  if (!vertex_function) {
    VALIDATION_LOG << "Render pipeline " << label << " has no vertex shader.";
    return nullptr;
  }

  const auto macros = ToCompilerMacros(
      SpecializationMacrosD3D12(desc.GetSpecializationConstants()));

  std::string error;
  auto variant = std::make_unique<VariantSource>();
  variant->device = device;
  variant->label = label;
  variant->vertex_shader = compiler.Compile(*vertex_function, macros, &error);
  if (!variant->vertex_shader) {
    VALIDATION_LOG << error;
    return nullptr;
  }
  if (fragment_function) {
    // Both stages are in hand here, so the fragment inputs can be laid out to
    // match the vertex outputs register for register.
    const std::string fragment_source = AlignFragmentInputsD3D12(
        vertex_function->GetSource(), fragment_function->GetSource());
    variant->fragment_shader =
        compiler.Compile(fragment_source, fragment_function->GetName(),
                         fragment_function->GetEntryPoint(),
                         ShaderStage::kFragment, macros, &error);
    if (!variant->fragment_shader) {
      VALIDATION_LOG << error;
      return nullptr;
    }
  }

  auto root_signature =
      root_signatures.Get({vertex_function, fragment_function}, true);
  if (!root_signature) {
    VALIDATION_LOG << "Could not create a root signature for " << label;
    return nullptr;
  }

  // Vertex input layout. SPIRV-Cross names every vertex input TEXCOORD with
  // the location as the semantic index.
  std::vector<uint32_t> strides;
  const auto& vertex_descriptor = desc.GetVertexDescriptor();
  if (vertex_descriptor) {
    for (const ShaderStageBufferLayout& layout :
         vertex_descriptor->GetStageLayouts()) {
      if (layout.binding >= strides.size()) {
        strides.resize(layout.binding + 1u, 0u);
      }
      strides[layout.binding] = static_cast<uint32_t>(layout.stride);
    }
    for (const ShaderStageIOSlot& input : vertex_descriptor->GetStageInputs()) {
      D3D12_INPUT_ELEMENT_DESC element = {};
      element.SemanticName = "TEXCOORD";
      element.SemanticIndex = static_cast<UINT>(input.location);
      element.Format = ToDXGIVertexFormat(input.GetVertexAttributeFormat());
      if (element.Format == DXGI_FORMAT_UNKNOWN) {
        VALIDATION_LOG << "Vertex input " << input.name << " of pipeline "
                       << label << " has no D3D12 format.";
        return nullptr;
      }
      element.InputSlot = static_cast<UINT>(input.binding);
      element.AlignedByteOffset = static_cast<UINT>(input.offset);
      element.InputSlotClass = D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA;
      element.InstanceDataStepRate = 0u;
      for (const ShaderStageBufferLayout& layout :
           vertex_descriptor->GetStageLayouts()) {
        if (layout.binding == input.binding &&
            layout.input_rate == VertexInputRate::kInstance) {
          element.InputSlotClass = D3D12_INPUT_CLASSIFICATION_PER_INSTANCE_DATA;
          element.InstanceDataStepRate = 1u;
        }
      }
      variant->input_elements.push_back(element);
    }
  }

  D3D12_GRAPHICS_PIPELINE_STATE_DESC& pso = variant->desc;
  pso.pRootSignature = root_signature->Get();
  pso.VS.pShaderBytecode = variant->vertex_shader->GetBufferPointer();
  pso.VS.BytecodeLength = variant->vertex_shader->GetBufferSize();
  if (variant->fragment_shader) {
    pso.PS.pShaderBytecode = variant->fragment_shader->GetBufferPointer();
    pso.PS.BytecodeLength = variant->fragment_shader->GetBufferSize();
  }

  // Blending and attachment formats.
  pso.BlendState.AlphaToCoverageEnable = FALSE;
  pso.BlendState.IndependentBlendEnable =
      desc.GetColorAttachmentDescriptors().size() > 1u;
  size_t attachment_count = 0u;
  for (const auto& [index, color] : desc.GetColorAttachmentDescriptors()) {
    if (index >= D3D12_SIMULTANEOUS_RENDER_TARGET_COUNT) {
      VALIDATION_LOG << "Color attachment index " << index
                     << " is out of range for pipeline " << label;
      return nullptr;
    }
    pso.BlendState.RenderTarget[index] = ToD3D12RenderTargetBlend(color);
    pso.RTVFormats[index] = ToDXGIFormat(color.format);
    attachment_count = std::max(attachment_count, index + 1u);
  }
  pso.NumRenderTargets = static_cast<UINT>(attachment_count);
  pso.SampleMask = UINT_MAX;

  // Rasterizer.
  pso.RasterizerState.FillMode = ToD3D12FillMode(desc.GetPolygonMode());
  pso.RasterizerState.CullMode = ToD3D12CullMode(desc.GetCullMode());
  pso.RasterizerState.FrontCounterClockwise =
      desc.GetWindingOrder() == WindingOrder::kCounterClockwise;
  pso.RasterizerState.DepthClipEnable = TRUE;
  pso.RasterizerState.MultisampleEnable =
      desc.GetSampleCount() != SampleCount::kCount1;
  pso.RasterizerState.ConservativeRaster =
      D3D12_CONSERVATIVE_RASTERIZATION_MODE_OFF;

  // Depth and stencil.
  const auto depth = desc.GetDepthStencilAttachmentDescriptor();
  const auto front = desc.GetFrontStencilAttachmentDescriptor();
  const auto back = desc.GetBackStencilAttachmentDescriptor();
  if (depth.has_value()) {
    pso.DepthStencilState.DepthEnable = TRUE;
    pso.DepthStencilState.DepthWriteMask = depth->depth_write_enabled
                                               ? D3D12_DEPTH_WRITE_MASK_ALL
                                               : D3D12_DEPTH_WRITE_MASK_ZERO;
    pso.DepthStencilState.DepthFunc =
        ToD3D12CompareFunction(depth->depth_compare);
  }
  if (front.has_value() || back.has_value()) {
    pso.DepthStencilState.StencilEnable = TRUE;
    const auto& mask_source = front.has_value() ? *front : *back;
    pso.DepthStencilState.StencilReadMask =
        static_cast<UINT8>(mask_source.read_mask);
    pso.DepthStencilState.StencilWriteMask =
        static_cast<UINT8>(mask_source.write_mask);
    pso.DepthStencilState.FrontFace =
        ToD3D12StencilOpDesc(front.has_value() ? *front : *back);
    pso.DepthStencilState.BackFace =
        ToD3D12StencilOpDesc(back.has_value() ? *back : *front);
  }
  if (depth.has_value() || front.has_value() || back.has_value()) {
    PixelFormat ds_format = desc.GetDepthPixelFormat();
    if (ds_format == PixelFormat::kUnknown) {
      ds_format = desc.GetStencilPixelFormat();
    }
    pso.DSVFormat = ToDXGIFormat(ds_format);
    if (pso.DSVFormat == DXGI_FORMAT_UNKNOWN) {
      VALIDATION_LOG << "Pipeline " << label
                     << " tests depth or stencil without an attachment format.";
      return nullptr;
    }
  }

  pso.PrimitiveTopologyType = ToD3D12TopologyType(desc.GetPrimitiveType());
  pso.SampleDesc.Count = ToD3D12SampleCount(desc.GetSampleCount());
  pso.SampleDesc.Quality = 0u;
  pso.NodeMask = 0u;
  pso.Flags = D3D12_PIPELINE_STATE_FLAG_NONE;

  auto state =
      CreateStateObject(device, pso, variant->input_elements,
                        D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_DISABLED, label);
  if (!state) {
    return nullptr;
  }

  if (!TopologyIsStrip(desc.GetPrimitiveType())) {
    variant.reset();
  }

  return std::unique_ptr<PipelineD3D12>(new PipelineD3D12(
      library, desc, std::move(root_signature), std::move(state),
      std::move(variant), std::move(strides)));
}

PipelineD3D12::PipelineD3D12(std::weak_ptr<PipelineLibrary> library,
                             const PipelineDescriptor& desc,
                             std::shared_ptr<RootSignatureD3D12> root_signature,
                             ComPtr<ID3D12PipelineState> pipeline_state,
                             std::unique_ptr<VariantSource> variant_source,
                             std::vector<uint32_t> strides)
    : Pipeline(std::move(library), desc),
      root_signature_(std::move(root_signature)),
      pipeline_state_(std::move(pipeline_state)),
      topology_(ToD3D12Topology(desc.GetPrimitiveType())),
      strides_(std::move(strides)),
      variant_source_(std::move(variant_source)) {
  is_valid_ = root_signature_ && pipeline_state_;
}

PipelineD3D12::~PipelineD3D12() = default;

bool PipelineD3D12::IsValid() const {
  return is_valid_;
}

ID3D12PipelineState* PipelineD3D12::GetPipelineState(
    IndexType index_type) const {
  if (!variant_source_ || index_type == IndexType::kNone ||
      index_type == IndexType::kUnknown) {
    return pipeline_state_.Get();
  }
  Lock lock(variants_mutex_);
  ComPtr<ID3D12PipelineState>& slot =
      index_type == IndexType::k16bit ? strip_cut_16_ : strip_cut_32_;
  if (!slot) {
    slot =
        CreateStateObject(variant_source_->device, variant_source_->desc,
                          variant_source_->input_elements,
                          index_type == IndexType::k16bit
                              ? D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFF
                              : D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFFFFFF,
                          variant_source_->label);
    if (!slot) {
      return pipeline_state_.Get();
    }
  }
  return slot.Get();
}

const std::shared_ptr<RootSignatureD3D12>& PipelineD3D12::GetRootSignature()
    const {
  return root_signature_;
}

D3D_PRIMITIVE_TOPOLOGY PipelineD3D12::GetTopology() const {
  return topology_;
}

uint32_t PipelineD3D12::GetVertexStride(uint32_t slot) const {
  if (slot >= strides_.size()) {
    return 0u;
  }
  return strides_[slot];
}

}  // namespace impeller
