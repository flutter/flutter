// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/pipeline_d3d11.h"

#include <string>
#include <vector>

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/vertex_descriptor.h"

namespace impeller {

DXGI_FORMAT ToDXGIVertexFormat(VertexAttributeFormat format) {
  switch (format) {
    case VertexAttributeFormat::kInvalid:
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kFloat32:
      return DXGI_FORMAT_R32_FLOAT;
    case VertexAttributeFormat::kFloat32x2:
      return DXGI_FORMAT_R32G32_FLOAT;
    case VertexAttributeFormat::kFloat32x3:
      return DXGI_FORMAT_R32G32B32_FLOAT;
    case VertexAttributeFormat::kFloat32x4:
      return DXGI_FORMAT_R32G32B32A32_FLOAT;
    case VertexAttributeFormat::kFloat16:
      return DXGI_FORMAT_R16_FLOAT;
    case VertexAttributeFormat::kFloat16x2:
      return DXGI_FORMAT_R16G16_FLOAT;
    case VertexAttributeFormat::kFloat16x4:
      return DXGI_FORMAT_R16G16B16A16_FLOAT;
    case VertexAttributeFormat::kSInt8:
      return DXGI_FORMAT_R8_SINT;
    case VertexAttributeFormat::kSInt8x2:
      return DXGI_FORMAT_R8G8_SINT;
    case VertexAttributeFormat::kSInt8x4:
      return DXGI_FORMAT_R8G8B8A8_SINT;
    case VertexAttributeFormat::kUInt8:
      return DXGI_FORMAT_R8_UINT;
    case VertexAttributeFormat::kUInt8x2:
      return DXGI_FORMAT_R8G8_UINT;
    case VertexAttributeFormat::kUInt8x4:
      return DXGI_FORMAT_R8G8B8A8_UINT;
    case VertexAttributeFormat::kSNorm8:
      return DXGI_FORMAT_R8_SNORM;
    case VertexAttributeFormat::kSNorm8x2:
      return DXGI_FORMAT_R8G8_SNORM;
    case VertexAttributeFormat::kSNorm8x4:
      return DXGI_FORMAT_R8G8B8A8_SNORM;
    case VertexAttributeFormat::kUNorm8:
      return DXGI_FORMAT_R8_UNORM;
    case VertexAttributeFormat::kUNorm8x2:
      return DXGI_FORMAT_R8G8_UNORM;
    case VertexAttributeFormat::kUNorm8x4:
      return DXGI_FORMAT_R8G8B8A8_UNORM;
    case VertexAttributeFormat::kUNorm8x4BGRA:
      return DXGI_FORMAT_B8G8R8A8_UNORM;
    case VertexAttributeFormat::kSInt16:
      return DXGI_FORMAT_R16_SINT;
    case VertexAttributeFormat::kSInt16x2:
      return DXGI_FORMAT_R16G16_SINT;
    case VertexAttributeFormat::kSInt16x4:
      return DXGI_FORMAT_R16G16B16A16_SINT;
    case VertexAttributeFormat::kUInt16:
      return DXGI_FORMAT_R16_UINT;
    case VertexAttributeFormat::kUInt16x2:
      return DXGI_FORMAT_R16G16_UINT;
    case VertexAttributeFormat::kUInt16x4:
      return DXGI_FORMAT_R16G16B16A16_UINT;
    case VertexAttributeFormat::kSNorm16:
      return DXGI_FORMAT_R16_SNORM;
    case VertexAttributeFormat::kSNorm16x2:
      return DXGI_FORMAT_R16G16_SNORM;
    case VertexAttributeFormat::kSNorm16x4:
      return DXGI_FORMAT_R16G16B16A16_SNORM;
    case VertexAttributeFormat::kUNorm16:
      return DXGI_FORMAT_R16_UNORM;
    case VertexAttributeFormat::kUNorm16x2:
      return DXGI_FORMAT_R16G16_UNORM;
    case VertexAttributeFormat::kUNorm16x4:
      return DXGI_FORMAT_R16G16B16A16_UNORM;
    case VertexAttributeFormat::kSInt32:
      return DXGI_FORMAT_R32_SINT;
    case VertexAttributeFormat::kSInt32x2:
      return DXGI_FORMAT_R32G32_SINT;
    case VertexAttributeFormat::kSInt32x3:
      return DXGI_FORMAT_R32G32B32_SINT;
    case VertexAttributeFormat::kSInt32x4:
      return DXGI_FORMAT_R32G32B32A32_SINT;
    case VertexAttributeFormat::kUInt32:
      return DXGI_FORMAT_R32_UINT;
    case VertexAttributeFormat::kUInt32x2:
      return DXGI_FORMAT_R32G32_UINT;
    case VertexAttributeFormat::kUInt32x3:
      return DXGI_FORMAT_R32G32B32_UINT;
    case VertexAttributeFormat::kUInt32x4:
      return DXGI_FORMAT_R32G32B32A32_UINT;
    case VertexAttributeFormat::kUNormR10G10B10A2:
      return DXGI_FORMAT_R10G10B10A2_UNORM;
    // D3D11 has no 3 component 8 or 16 bit vertex formats.
    case VertexAttributeFormat::kFloat16x3:
    case VertexAttributeFormat::kSInt8x3:
    case VertexAttributeFormat::kUInt8x3:
    case VertexAttributeFormat::kSNorm8x3:
    case VertexAttributeFormat::kUNorm8x3:
    case VertexAttributeFormat::kSInt16x3:
    case VertexAttributeFormat::kUInt16x3:
    case VertexAttributeFormat::kSNorm16x3:
    case VertexAttributeFormat::kUNorm16x3:
      return DXGI_FORMAT_UNKNOWN;
  }
  return DXGI_FORMAT_UNKNOWN;
}

D3D11_PRIMITIVE_TOPOLOGY ToD3D11PrimitiveTopology(PrimitiveType type) {
  switch (type) {
    case PrimitiveType::kTriangle:
      return D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    case PrimitiveType::kTriangleStrip:
      return D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP;
    case PrimitiveType::kLine:
      return D3D11_PRIMITIVE_TOPOLOGY_LINELIST;
    case PrimitiveType::kLineStrip:
      return D3D11_PRIMITIVE_TOPOLOGY_LINESTRIP;
    case PrimitiveType::kPoint:
      return D3D11_PRIMITIVE_TOPOLOGY_POINTLIST;
    case PrimitiveType::kTriangleFan:
      // Not supported by D3D11.
      return D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED;
  }
  return D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED;
}

D3D11_BLEND ToD3D11Blend(BlendFactor factor, bool is_alpha) {
  // D3D11 does not allow color factors in the alpha blend function, so they
  // are replaced with their alpha equivalents (like ANGLE does), which is what
  // they evaluate to for the alpha channel anyway.
  switch (factor) {
    case BlendFactor::kZero:
      return D3D11_BLEND_ZERO;
    case BlendFactor::kOne:
      return D3D11_BLEND_ONE;
    case BlendFactor::kSourceColor:
      return is_alpha ? D3D11_BLEND_SRC_ALPHA : D3D11_BLEND_SRC_COLOR;
    case BlendFactor::kOneMinusSourceColor:
      return is_alpha ? D3D11_BLEND_INV_SRC_ALPHA : D3D11_BLEND_INV_SRC_COLOR;
    case BlendFactor::kSourceAlpha:
      return D3D11_BLEND_SRC_ALPHA;
    case BlendFactor::kOneMinusSourceAlpha:
      return D3D11_BLEND_INV_SRC_ALPHA;
    case BlendFactor::kDestinationColor:
      return is_alpha ? D3D11_BLEND_DEST_ALPHA : D3D11_BLEND_DEST_COLOR;
    case BlendFactor::kOneMinusDestinationColor:
      return is_alpha ? D3D11_BLEND_INV_DEST_ALPHA : D3D11_BLEND_INV_DEST_COLOR;
    case BlendFactor::kDestinationAlpha:
      return D3D11_BLEND_DEST_ALPHA;
    case BlendFactor::kOneMinusDestinationAlpha:
      return D3D11_BLEND_INV_DEST_ALPHA;
    case BlendFactor::kSourceAlphaSaturated:
      return D3D11_BLEND_SRC_ALPHA_SAT;
    // D3D11 has a single blend factor constant (set with OMSetBlendState). Its
    // alpha component cannot be used for the color channels, so the blend
    // alpha factors are approximated with the blend color. Impeller never
    // sets a blend constant, so this is never observable.
    case BlendFactor::kBlendColor:
    case BlendFactor::kBlendAlpha:
      return D3D11_BLEND_BLEND_FACTOR;
    case BlendFactor::kOneMinusBlendColor:
    case BlendFactor::kOneMinusBlendAlpha:
      return D3D11_BLEND_INV_BLEND_FACTOR;
  }
  return D3D11_BLEND_ONE;
}

D3D11_BLEND_OP ToD3D11BlendOp(BlendOperation op) {
  switch (op) {
    case BlendOperation::kAdd:
      return D3D11_BLEND_OP_ADD;
    case BlendOperation::kSubtract:
      return D3D11_BLEND_OP_SUBTRACT;
    case BlendOperation::kReverseSubtract:
      return D3D11_BLEND_OP_REV_SUBTRACT;
  }
  return D3D11_BLEND_OP_ADD;
}

D3D11_COMPARISON_FUNC ToD3D11ComparisonFunc(CompareFunction func) {
  switch (func) {
    case CompareFunction::kNever:
      return D3D11_COMPARISON_NEVER;
    case CompareFunction::kAlways:
      return D3D11_COMPARISON_ALWAYS;
    case CompareFunction::kLess:
      return D3D11_COMPARISON_LESS;
    case CompareFunction::kEqual:
      return D3D11_COMPARISON_EQUAL;
    case CompareFunction::kLessEqual:
      return D3D11_COMPARISON_LESS_EQUAL;
    case CompareFunction::kGreater:
      return D3D11_COMPARISON_GREATER;
    case CompareFunction::kNotEqual:
      return D3D11_COMPARISON_NOT_EQUAL;
    case CompareFunction::kGreaterEqual:
      return D3D11_COMPARISON_GREATER_EQUAL;
  }
  return D3D11_COMPARISON_ALWAYS;
}

D3D11_STENCIL_OP ToD3D11StencilOp(StencilOperation op) {
  switch (op) {
    case StencilOperation::kKeep:
      return D3D11_STENCIL_OP_KEEP;
    case StencilOperation::kZero:
      return D3D11_STENCIL_OP_ZERO;
    case StencilOperation::kSetToReferenceValue:
      return D3D11_STENCIL_OP_REPLACE;
    case StencilOperation::kIncrementClamp:
      return D3D11_STENCIL_OP_INCR_SAT;
    case StencilOperation::kDecrementClamp:
      return D3D11_STENCIL_OP_DECR_SAT;
    case StencilOperation::kInvert:
      return D3D11_STENCIL_OP_INVERT;
    case StencilOperation::kIncrementWrap:
      return D3D11_STENCIL_OP_INCR;
    case StencilOperation::kDecrementWrap:
      return D3D11_STENCIL_OP_DECR;
  }
  return D3D11_STENCIL_OP_KEEP;
}

namespace {

D3D11_RENDER_TARGET_BLEND_DESC ToD3D11RenderTargetBlendDesc(
    const ColorAttachmentDescriptor& color) {
  D3D11_RENDER_TARGET_BLEND_DESC desc = {};
  desc.BlendEnable = color.blending_enabled ? TRUE : FALSE;
  if (color.blending_enabled) {
    desc.SrcBlend = ToD3D11Blend(color.src_color_blend_factor, false);
    desc.DestBlend = ToD3D11Blend(color.dst_color_blend_factor, false);
    desc.BlendOp = ToD3D11BlendOp(color.color_blend_op);
    desc.SrcBlendAlpha = ToD3D11Blend(color.src_alpha_blend_factor, true);
    desc.DestBlendAlpha = ToD3D11Blend(color.dst_alpha_blend_factor, true);
    desc.BlendOpAlpha = ToD3D11BlendOp(color.alpha_blend_op);
  } else {
    // The values are validated even when blending is disabled.
    desc.SrcBlend = D3D11_BLEND_ONE;
    desc.DestBlend = D3D11_BLEND_ZERO;
    desc.BlendOp = D3D11_BLEND_OP_ADD;
    desc.SrcBlendAlpha = D3D11_BLEND_ONE;
    desc.DestBlendAlpha = D3D11_BLEND_ZERO;
    desc.BlendOpAlpha = D3D11_BLEND_OP_ADD;
  }
  UINT8 write_mask = 0u;
  if (color.write_mask & ColorWriteMaskBits::kRed) {
    write_mask |= D3D11_COLOR_WRITE_ENABLE_RED;
  }
  if (color.write_mask & ColorWriteMaskBits::kGreen) {
    write_mask |= D3D11_COLOR_WRITE_ENABLE_GREEN;
  }
  if (color.write_mask & ColorWriteMaskBits::kBlue) {
    write_mask |= D3D11_COLOR_WRITE_ENABLE_BLUE;
  }
  if (color.write_mask & ColorWriteMaskBits::kAlpha) {
    write_mask |= D3D11_COLOR_WRITE_ENABLE_ALPHA;
  }
  desc.RenderTargetWriteMask = write_mask;
  return desc;
}

D3D11_BLEND_DESC ToD3D11BlendDesc(const PipelineDescriptor& desc) {
  D3D11_BLEND_DESC blend_desc = {};
  blend_desc.AlphaToCoverageEnable = FALSE;
  blend_desc.IndependentBlendEnable = FALSE;
  for (auto& target : blend_desc.RenderTarget) {
    // Attachments the pipeline doesn't describe are not written to.
    target = ToD3D11RenderTargetBlendDesc(ColorAttachmentDescriptor{});
    target.RenderTargetWriteMask = 0u;
  }
  for (const auto& [index, color] : desc.GetColorAttachmentDescriptors()) {
    if (index >= D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT) {
      continue;
    }
    if (index != 0u) {
      blend_desc.IndependentBlendEnable = TRUE;
    }
    blend_desc.RenderTarget[index] = ToD3D11RenderTargetBlendDesc(color);
  }
  return blend_desc;
}

D3D11_DEPTH_STENCILOP_DESC ToD3D11StencilOpDesc(
    const std::optional<StencilAttachmentDescriptor>& stencil) {
  D3D11_DEPTH_STENCILOP_DESC desc = {};
  const StencilAttachmentDescriptor descriptor =
      stencil.value_or(StencilAttachmentDescriptor{});
  desc.StencilFailOp = ToD3D11StencilOp(descriptor.stencil_failure);
  desc.StencilDepthFailOp = ToD3D11StencilOp(descriptor.depth_failure);
  desc.StencilPassOp = ToD3D11StencilOp(descriptor.depth_stencil_pass);
  desc.StencilFunc = ToD3D11ComparisonFunc(descriptor.stencil_compare);
  return desc;
}

D3D11_DEPTH_STENCIL_DESC ToD3D11DepthStencilDesc(
    const PipelineDescriptor& desc) {
  D3D11_DEPTH_STENCIL_DESC ds_desc = {};

  const std::optional<DepthAttachmentDescriptor> depth =
      desc.GetDepthStencilAttachmentDescriptor();
  ds_desc.DepthEnable = depth.has_value() ? TRUE : FALSE;
  ds_desc.DepthWriteMask = depth.has_value() && depth->depth_write_enabled
                               ? D3D11_DEPTH_WRITE_MASK_ALL
                               : D3D11_DEPTH_WRITE_MASK_ZERO;
  ds_desc.DepthFunc = ToD3D11ComparisonFunc(
      depth.has_value() ? depth->depth_compare : CompareFunction::kAlways);

  const std::optional<StencilAttachmentDescriptor> front =
      desc.GetFrontStencilAttachmentDescriptor();
  const std::optional<StencilAttachmentDescriptor> back =
      desc.GetBackStencilAttachmentDescriptor();
  ds_desc.StencilEnable =
      (front.has_value() || back.has_value()) ? TRUE : FALSE;
  // D3D11 has a single set of stencil masks shared by both faces.
  const StencilAttachmentDescriptor masks =
      front.has_value() ? front.value()
                        : back.value_or(StencilAttachmentDescriptor{});
  ds_desc.StencilReadMask = static_cast<UINT8>(masks.read_mask & 0xFFu);
  ds_desc.StencilWriteMask = static_cast<UINT8>(masks.write_mask & 0xFFu);
  ds_desc.FrontFace = ToD3D11StencilOpDesc(front);
  ds_desc.BackFace = ToD3D11StencilOpDesc(back);
  return ds_desc;
}

D3D11_RASTERIZER_DESC ToD3D11RasterizerDesc(const PipelineDescriptor& desc) {
  D3D11_RASTERIZER_DESC rs_desc = {};
  rs_desc.FillMode = desc.GetPolygonMode() == PolygonMode::kLine
                         ? D3D11_FILL_WIREFRAME
                         : D3D11_FILL_SOLID;
  switch (desc.GetCullMode()) {
    case CullMode::kNone:
      rs_desc.CullMode = D3D11_CULL_NONE;
      break;
    case CullMode::kFrontFace:
      rs_desc.CullMode = D3D11_CULL_FRONT;
      break;
    case CullMode::kBackFace:
      rs_desc.CullMode = D3D11_CULL_BACK;
      break;
  }
  // Like Metal, winding is determined in framebuffer coordinates, which have
  // the same orientation in Impeller and D3D.
  rs_desc.FrontCounterClockwise =
      desc.GetWindingOrder() == WindingOrder::kCounterClockwise ? TRUE : FALSE;
  rs_desc.DepthBias = 0;
  rs_desc.DepthBiasClamp = 0.0f;
  rs_desc.SlopeScaledDepthBias = 0.0f;
  rs_desc.DepthClipEnable = TRUE;
  // The scissor is always enabled. Render passes set it to the full render
  // target when the command doesn't specify one.
  rs_desc.ScissorEnable = TRUE;
  rs_desc.MultisampleEnable =
      desc.GetSampleCount() != SampleCount::kCount1 ? TRUE : FALSE;
  rs_desc.AntialiasedLineEnable = FALSE;
  return rs_desc;
}

}  // namespace

std::shared_ptr<PipelineD3D11> PipelineD3D11::Create(
    ID3D11Device* device,
    std::weak_ptr<PipelineLibrary> library,
    const PipelineDescriptor& desc) {
  TRACE_EVENT1("impeller", "PipelineD3D11::Create", "Name",
               std::string{desc.GetLabel()}.c_str());
  if (device == nullptr) {
    return nullptr;
  }
  auto pipeline = std::shared_ptr<PipelineD3D11>(
      new PipelineD3D11(std::move(library), desc));
  if (!pipeline->Setup(device)) {
    VALIDATION_LOG << "Could not create D3D11 pipeline: " << desc.GetLabel();
    return nullptr;
  }
  return pipeline;
}

PipelineD3D11::PipelineD3D11(std::weak_ptr<PipelineLibrary> library,
                             const PipelineDescriptor& desc)
    : Pipeline(std::move(library), desc) {}

// |Pipeline|
PipelineD3D11::~PipelineD3D11() = default;

bool PipelineD3D11::Setup(ID3D11Device* device) {
  const PipelineDescriptor& desc = GetDescriptor();
  const std::string label{desc.GetLabel()};

  //----------------------------------------------------------------------------
  /// Shaders.
  ///
  const std::shared_ptr<const ShaderFunction> vertex_function =
      desc.GetEntrypointForStage(ShaderStage::kVertex);
  const std::shared_ptr<const ShaderFunction> fragment_function =
      desc.GetEntrypointForStage(ShaderStage::kFragment);
  if (!vertex_function) {
    VALIDATION_LOG << "Pipeline " << label << " has no vertex shader.";
    return false;
  }
  vertex_shader_ =
      ShaderFunctionD3D11::Cast(*vertex_function)
          .GetOrCompile(device, desc.GetSpecializationConstants(), label);
  if (!vertex_shader_ || !vertex_shader_->vertex_shader) {
    return false;
  }
  if (fragment_function) {
    fragment_shader_ =
        ShaderFunctionD3D11::Cast(*fragment_function)
            .GetOrCompile(device, desc.GetSpecializationConstants(), label);
    if (!fragment_shader_ || !fragment_shader_->pixel_shader) {
      return false;
    }
  }

  //----------------------------------------------------------------------------
  /// Topology.
  ///
  topology_ = ToD3D11PrimitiveTopology(desc.GetPrimitiveType());
  if (topology_ == D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED) {
    VALIDATION_LOG << "Unsupported primitive type in pipeline " << label;
    return false;
  }

  //----------------------------------------------------------------------------
  /// Input layout.
  ///
  if (const std::shared_ptr<VertexDescriptor>& vertex_descriptor =
          desc.GetVertexDescriptor()) {
    for (const ShaderStageBufferLayout& layout :
         vertex_descriptor->GetStageLayouts()) {
      if (layout.binding >= kMaxVertexBufferBindings) {
        VALIDATION_LOG << "Vertex buffer binding " << layout.binding
                       << " is out of range in pipeline " << label;
        return false;
      }
      vertex_buffer_strides_[layout.binding] = static_cast<UINT>(layout.stride);
    }

    auto input_rate_for_binding = [&](size_t binding) {
      for (const ShaderStageBufferLayout& layout :
           vertex_descriptor->GetStageLayouts()) {
        if (layout.binding == binding) {
          return layout.input_rate;
        }
      }
      return VertexInputRate::kVertex;
    };

    std::vector<D3D11_INPUT_ELEMENT_DESC> elements;
    for (const ShaderStageIOSlot& input : vertex_descriptor->GetStageInputs()) {
      const DXGI_FORMAT format =
          ToDXGIVertexFormat(input.GetVertexAttributeFormat());
      if (format == DXGI_FORMAT_UNKNOWN) {
        VALIDATION_LOG << "Vertex attribute '" << input.name
                       << "' has no valid format in pipeline " << label;
        return false;
      }
      if (input.binding >= kMaxVertexBufferBindings) {
        VALIDATION_LOG << "Vertex attribute '" << input.name
                       << "' has an out of range binding in pipeline " << label;
        return false;
      }
      const bool per_instance =
          input_rate_for_binding(input.binding) == VertexInputRate::kInstance;
      D3D11_INPUT_ELEMENT_DESC element = {};
      // SPIRV-Cross names vertex inputs TEXCOORD<location>.
      element.SemanticName = "TEXCOORD";
      element.SemanticIndex = static_cast<UINT>(input.location);
      element.Format = format;
      element.InputSlot = static_cast<UINT>(input.binding);
      element.AlignedByteOffset = static_cast<UINT>(input.offset);
      element.InputSlotClass = per_instance ? D3D11_INPUT_PER_INSTANCE_DATA
                                            : D3D11_INPUT_PER_VERTEX_DATA;
      element.InstanceDataStepRate = per_instance ? 1u : 0u;
      elements.push_back(element);
    }

    if (!elements.empty()) {
      HRESULT hr = device->CreateInputLayout(
          elements.data(),                               //
          static_cast<UINT>(elements.size()),            //
          vertex_shader_->bytecode->GetBufferPointer(),  //
          vertex_shader_->bytecode->GetBufferSize(),     //
          input_layout_.GetAddressOf()                   //
      );
      if (FAILED(hr)) {
        VALIDATION_LOG << "Could not create input layout for pipeline " << label
                       << " (HRESULT 0x" << std::hex
                       << static_cast<uint32_t>(hr) << ").";
        return false;
      }
      SetD3D11DebugName(input_layout_.Get(), label);
    }
  }

  //----------------------------------------------------------------------------
  /// Fixed function state. The device deduplicates identical state objects.
  ///
  const D3D11_BLEND_DESC blend_desc = ToD3D11BlendDesc(desc);
  HRESULT hr =
      device->CreateBlendState(&blend_desc, blend_state_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create blend state for pipeline " << label
                   << " (HRESULT 0x" << std::hex << static_cast<uint32_t>(hr)
                   << ").";
    return false;
  }

  const D3D11_DEPTH_STENCIL_DESC depth_stencil_desc =
      ToD3D11DepthStencilDesc(desc);
  hr = device->CreateDepthStencilState(&depth_stencil_desc,
                                       depth_stencil_state_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create depth stencil state for pipeline "
                   << label << " (HRESULT 0x" << std::hex
                   << static_cast<uint32_t>(hr) << ").";
    return false;
  }

  const D3D11_RASTERIZER_DESC rasterizer_desc = ToD3D11RasterizerDesc(desc);
  hr = device->CreateRasterizerState(&rasterizer_desc,
                                     rasterizer_state_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create rasterizer state for pipeline " << label
                   << " (HRESULT 0x" << std::hex << static_cast<uint32_t>(hr)
                   << ").";
    return false;
  }

  is_valid_ = true;
  return true;
}

// |Pipeline|
bool PipelineD3D11::IsValid() const {
  return is_valid_;
}

ID3D11VertexShader* PipelineD3D11::GetVertexShader() const {
  return vertex_shader_ ? vertex_shader_->vertex_shader.Get() : nullptr;
}

ID3D11PixelShader* PipelineD3D11::GetPixelShader() const {
  return fragment_shader_ ? fragment_shader_->pixel_shader.Get() : nullptr;
}

ID3D11InputLayout* PipelineD3D11::GetInputLayout() const {
  return input_layout_.Get();
}

ID3D11BlendState* PipelineD3D11::GetBlendState() const {
  return blend_state_.Get();
}

ID3D11DepthStencilState* PipelineD3D11::GetDepthStencilState() const {
  return depth_stencil_state_.Get();
}

ID3D11RasterizerState* PipelineD3D11::GetRasterizerState() const {
  return rasterizer_state_.Get();
}

D3D11_PRIMITIVE_TOPOLOGY PipelineD3D11::GetPrimitiveTopology() const {
  return topology_;
}

UINT PipelineD3D11::GetVertexBufferStride(size_t binding) const {
  if (binding >= vertex_buffer_strides_.size()) {
    return 0u;
  }
  return vertex_buffer_strides_[binding];
}

const ShaderResourcesD3D11* PipelineD3D11::GetShaderResources(
    ShaderStage stage) const {
  switch (stage) {
    case ShaderStage::kVertex:
      return vertex_shader_ ? &vertex_shader_->resources : nullptr;
    case ShaderStage::kFragment:
      return fragment_shader_ ? &fragment_shader_->resources : nullptr;
    case ShaderStage::kCompute:
    case ShaderStage::kUnknown:
      return nullptr;
  }
  return nullptr;
}

}  // namespace impeller
