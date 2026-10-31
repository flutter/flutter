// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FORMATS_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FORMATS_D3D12_H_

#include "impeller/core/formats.h"
#include "impeller/core/sampler_descriptor.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

constexpr DXGI_FORMAT ToDXGIFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat::kUnknown:
      return DXGI_FORMAT_UNKNOWN;
    case PixelFormat::kA8UNormInt:
      return DXGI_FORMAT_A8_UNORM;
    case PixelFormat::kR8UNormInt:
      return DXGI_FORMAT_R8_UNORM;
    case PixelFormat::kR8G8UNormInt:
      return DXGI_FORMAT_R8G8_UNORM;
    case PixelFormat::kR8G8B8A8UNormInt:
      return DXGI_FORMAT_R8G8B8A8_UNORM;
    case PixelFormat::kR8G8B8A8UNormIntSRGB:
      return DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
    case PixelFormat::kB8G8R8A8UNormInt:
      return DXGI_FORMAT_B8G8R8A8_UNORM;
    case PixelFormat::kB8G8R8A8UNormIntSRGB:
      return DXGI_FORMAT_B8G8R8A8_UNORM_SRGB;
    case PixelFormat::kR32G32B32A32Float:
      return DXGI_FORMAT_R32G32B32A32_FLOAT;
    case PixelFormat::kR16G16B16A16Float:
      return DXGI_FORMAT_R16G16B16A16_FLOAT;
    case PixelFormat::kB10G10R10XR:
    case PixelFormat::kB10G10R10XRSRGB:
    case PixelFormat::kB10G10R10A10XR:
      // Extended range formats are Metal only. The nearest 10 bit container.
      return DXGI_FORMAT_R10G10B10A2_UNORM;
    case PixelFormat::kR32Float:
      return DXGI_FORMAT_R32_FLOAT;
    case PixelFormat::kS8UInt:
      // There is no stencil only format. The capabilities never report one, so
      // a request for it still lands on the packed format.
      return DXGI_FORMAT_D24_UNORM_S8_UINT;
    case PixelFormat::kD24UnormS8Uint:
      return DXGI_FORMAT_D24_UNORM_S8_UINT;
    case PixelFormat::kD32FloatS8UInt:
      return DXGI_FORMAT_D32_FLOAT_S8X24_UINT;
    case PixelFormat::kBC1RGBAUNormInt:
      return DXGI_FORMAT_BC1_UNORM;
    case PixelFormat::kBC1RGBAUNormIntSRGB:
      return DXGI_FORMAT_BC1_UNORM_SRGB;
    case PixelFormat::kBC3RGBAUNormInt:
      return DXGI_FORMAT_BC3_UNORM;
    case PixelFormat::kBC3RGBAUNormIntSRGB:
      return DXGI_FORMAT_BC3_UNORM_SRGB;
    case PixelFormat::kBC5RGUNormInt:
      return DXGI_FORMAT_BC5_UNORM;
    case PixelFormat::kBC7RGBAUNormInt:
      return DXGI_FORMAT_BC7_UNORM;
    case PixelFormat::kBC7RGBAUNormIntSRGB:
      return DXGI_FORMAT_BC7_UNORM_SRGB;
    case PixelFormat::kETC2RGB8UNormInt:
    case PixelFormat::kETC2RGB8UNormIntSRGB:
    case PixelFormat::kETC2RGBA8UNormInt:
    case PixelFormat::kETC2RGBA8UNormIntSRGB:
    case PixelFormat::kASTC4x4LDR:
    case PixelFormat::kASTC4x4LDRSRGB:
    case PixelFormat::kASTC8x8LDR:
    case PixelFormat::kASTC8x8LDRSRGB:
    case PixelFormat::kASTC4x4HDR:
    case PixelFormat::kASTC8x8HDR:
      // Desktop D3D12 has no ETC2 or ASTC. The capabilities report them as
      // unsupported so no texture with these formats is ever created.
      return DXGI_FORMAT_UNKNOWN;
  }
  return DXGI_FORMAT_UNKNOWN;
}

/// The pixel format of a resource created outside the backend. Formats the
/// backend never renders to or samples map to `kUnknown`.
constexpr PixelFormat FromDXGIFormat(DXGI_FORMAT format) {
  switch (format) {
    case DXGI_FORMAT_A8_UNORM:
      return PixelFormat::kA8UNormInt;
    case DXGI_FORMAT_R8_UNORM:
      return PixelFormat::kR8UNormInt;
    case DXGI_FORMAT_R8G8_UNORM:
      return PixelFormat::kR8G8UNormInt;
    case DXGI_FORMAT_R8G8B8A8_UNORM:
      return PixelFormat::kR8G8B8A8UNormInt;
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
      return PixelFormat::kR8G8B8A8UNormIntSRGB;
    case DXGI_FORMAT_B8G8R8A8_UNORM:
      return PixelFormat::kB8G8R8A8UNormInt;
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
      return PixelFormat::kB8G8R8A8UNormIntSRGB;
    case DXGI_FORMAT_R32G32B32A32_FLOAT:
      return PixelFormat::kR32G32B32A32Float;
    case DXGI_FORMAT_R16G16B16A16_FLOAT:
      return PixelFormat::kR16G16B16A16Float;
    case DXGI_FORMAT_R32_FLOAT:
      return PixelFormat::kR32Float;
    case DXGI_FORMAT_D24_UNORM_S8_UINT:
      return PixelFormat::kD24UnormS8Uint;
    case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
      return PixelFormat::kD32FloatS8UInt;
    default:
      return PixelFormat::kUnknown;
  }
}

constexpr bool IsDepthStencilFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat::kS8UInt:
    case PixelFormat::kD24UnormS8Uint:
    case PixelFormat::kD32FloatS8UInt:
      return true;
    default:
      return false;
  }
}

constexpr D3D12_BLEND ToD3D12Blend(BlendFactor factor) {
  switch (factor) {
    case BlendFactor::kZero:
      return D3D12_BLEND_ZERO;
    case BlendFactor::kOne:
      return D3D12_BLEND_ONE;
    case BlendFactor::kSourceColor:
      return D3D12_BLEND_SRC_COLOR;
    case BlendFactor::kOneMinusSourceColor:
      return D3D12_BLEND_INV_SRC_COLOR;
    case BlendFactor::kSourceAlpha:
      return D3D12_BLEND_SRC_ALPHA;
    case BlendFactor::kOneMinusSourceAlpha:
      return D3D12_BLEND_INV_SRC_ALPHA;
    case BlendFactor::kDestinationColor:
      return D3D12_BLEND_DEST_COLOR;
    case BlendFactor::kOneMinusDestinationColor:
      return D3D12_BLEND_INV_DEST_COLOR;
    case BlendFactor::kDestinationAlpha:
      return D3D12_BLEND_DEST_ALPHA;
    case BlendFactor::kOneMinusDestinationAlpha:
      return D3D12_BLEND_INV_DEST_ALPHA;
    case BlendFactor::kSourceAlphaSaturated:
      return D3D12_BLEND_SRC_ALPHA_SAT;
    case BlendFactor::kBlendColor:
      return D3D12_BLEND_BLEND_FACTOR;
    case BlendFactor::kOneMinusBlendColor:
      return D3D12_BLEND_INV_BLEND_FACTOR;
    case BlendFactor::kBlendAlpha:
      // D3D12 has no separate alpha blend factor. The color factor's alpha
      // channel is what the alpha equation reads.
      return D3D12_BLEND_BLEND_FACTOR;
    case BlendFactor::kOneMinusBlendAlpha:
      return D3D12_BLEND_INV_BLEND_FACTOR;
  }
  return D3D12_BLEND_ONE;
}

/// The alpha equation may not use color only factors.
constexpr D3D12_BLEND ToD3D12AlphaBlend(BlendFactor factor) {
  switch (factor) {
    case BlendFactor::kSourceColor:
      return D3D12_BLEND_SRC_ALPHA;
    case BlendFactor::kOneMinusSourceColor:
      return D3D12_BLEND_INV_SRC_ALPHA;
    case BlendFactor::kDestinationColor:
      return D3D12_BLEND_DEST_ALPHA;
    case BlendFactor::kOneMinusDestinationColor:
      return D3D12_BLEND_INV_DEST_ALPHA;
    default:
      return ToD3D12Blend(factor);
  }
}

constexpr D3D12_BLEND_OP ToD3D12BlendOp(BlendOperation op) {
  switch (op) {
    case BlendOperation::kAdd:
      return D3D12_BLEND_OP_ADD;
    case BlendOperation::kSubtract:
      return D3D12_BLEND_OP_SUBTRACT;
    case BlendOperation::kReverseSubtract:
      return D3D12_BLEND_OP_REV_SUBTRACT;
  }
  return D3D12_BLEND_OP_ADD;
}

constexpr UINT8 ToD3D12WriteMask(ColorWriteMask mask) {
  UINT8 result = 0;
  if (mask & ColorWriteMaskBits::kRed) {
    result |= D3D12_COLOR_WRITE_ENABLE_RED;
  }
  if (mask & ColorWriteMaskBits::kGreen) {
    result |= D3D12_COLOR_WRITE_ENABLE_GREEN;
  }
  if (mask & ColorWriteMaskBits::kBlue) {
    result |= D3D12_COLOR_WRITE_ENABLE_BLUE;
  }
  if (mask & ColorWriteMaskBits::kAlpha) {
    result |= D3D12_COLOR_WRITE_ENABLE_ALPHA;
  }
  return result;
}

constexpr D3D12_RENDER_TARGET_BLEND_DESC ToD3D12RenderTargetBlend(
    const ColorAttachmentDescriptor& desc) {
  D3D12_RENDER_TARGET_BLEND_DESC result = {};
  result.BlendEnable = desc.blending_enabled;
  result.LogicOpEnable = FALSE;
  result.SrcBlend = ToD3D12Blend(desc.src_color_blend_factor);
  result.DestBlend = ToD3D12Blend(desc.dst_color_blend_factor);
  result.BlendOp = ToD3D12BlendOp(desc.color_blend_op);
  result.SrcBlendAlpha = ToD3D12AlphaBlend(desc.src_alpha_blend_factor);
  result.DestBlendAlpha = ToD3D12AlphaBlend(desc.dst_alpha_blend_factor);
  result.BlendOpAlpha = ToD3D12BlendOp(desc.alpha_blend_op);
  result.LogicOp = D3D12_LOGIC_OP_NOOP;
  result.RenderTargetWriteMask = ToD3D12WriteMask(desc.write_mask);
  return result;
}

constexpr D3D12_COMPARISON_FUNC ToD3D12CompareFunction(CompareFunction func) {
  switch (func) {
    case CompareFunction::kNever:
      return D3D12_COMPARISON_FUNC_NEVER;
    case CompareFunction::kAlways:
      return D3D12_COMPARISON_FUNC_ALWAYS;
    case CompareFunction::kLess:
      return D3D12_COMPARISON_FUNC_LESS;
    case CompareFunction::kEqual:
      return D3D12_COMPARISON_FUNC_EQUAL;
    case CompareFunction::kLessEqual:
      return D3D12_COMPARISON_FUNC_LESS_EQUAL;
    case CompareFunction::kGreater:
      return D3D12_COMPARISON_FUNC_GREATER;
    case CompareFunction::kNotEqual:
      return D3D12_COMPARISON_FUNC_NOT_EQUAL;
    case CompareFunction::kGreaterEqual:
      return D3D12_COMPARISON_FUNC_GREATER_EQUAL;
  }
  return D3D12_COMPARISON_FUNC_ALWAYS;
}

constexpr D3D12_STENCIL_OP ToD3D12StencilOp(StencilOperation op) {
  switch (op) {
    case StencilOperation::kKeep:
      return D3D12_STENCIL_OP_KEEP;
    case StencilOperation::kZero:
      return D3D12_STENCIL_OP_ZERO;
    case StencilOperation::kSetToReferenceValue:
      return D3D12_STENCIL_OP_REPLACE;
    case StencilOperation::kIncrementClamp:
      return D3D12_STENCIL_OP_INCR_SAT;
    case StencilOperation::kDecrementClamp:
      return D3D12_STENCIL_OP_DECR_SAT;
    case StencilOperation::kInvert:
      return D3D12_STENCIL_OP_INVERT;
    case StencilOperation::kIncrementWrap:
      return D3D12_STENCIL_OP_INCR;
    case StencilOperation::kDecrementWrap:
      return D3D12_STENCIL_OP_DECR;
  }
  return D3D12_STENCIL_OP_KEEP;
}

constexpr D3D12_DEPTH_STENCILOP_DESC ToD3D12StencilOpDesc(
    const StencilAttachmentDescriptor& desc) {
  D3D12_DEPTH_STENCILOP_DESC result = {};
  result.StencilFailOp = ToD3D12StencilOp(desc.stencil_failure);
  result.StencilDepthFailOp = ToD3D12StencilOp(desc.depth_failure);
  result.StencilPassOp = ToD3D12StencilOp(desc.depth_stencil_pass);
  result.StencilFunc = ToD3D12CompareFunction(desc.stencil_compare);
  return result;
}

constexpr D3D12_CULL_MODE ToD3D12CullMode(CullMode mode) {
  switch (mode) {
    case CullMode::kNone:
      return D3D12_CULL_MODE_NONE;
    case CullMode::kFrontFace:
      return D3D12_CULL_MODE_FRONT;
    case CullMode::kBackFace:
      return D3D12_CULL_MODE_BACK;
  }
  return D3D12_CULL_MODE_NONE;
}

constexpr D3D12_FILL_MODE ToD3D12FillMode(PolygonMode mode) {
  switch (mode) {
    case PolygonMode::kFill:
      return D3D12_FILL_MODE_SOLID;
    case PolygonMode::kLine:
      return D3D12_FILL_MODE_WIREFRAME;
  }
  return D3D12_FILL_MODE_SOLID;
}

constexpr D3D12_PRIMITIVE_TOPOLOGY_TYPE ToD3D12TopologyType(
    PrimitiveType type) {
  switch (type) {
    case PrimitiveType::kTriangle:
    case PrimitiveType::kTriangleStrip:
    case PrimitiveType::kTriangleFan:
      return D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    case PrimitiveType::kLine:
    case PrimitiveType::kLineStrip:
      return D3D12_PRIMITIVE_TOPOLOGY_TYPE_LINE;
    case PrimitiveType::kPoint:
      return D3D12_PRIMITIVE_TOPOLOGY_TYPE_POINT;
  }
  return D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
}

constexpr D3D_PRIMITIVE_TOPOLOGY ToD3D12Topology(PrimitiveType type) {
  switch (type) {
    case PrimitiveType::kTriangle:
      return D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    case PrimitiveType::kTriangleStrip:
      return D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP;
    case PrimitiveType::kTriangleFan:
      // Not supported, the capabilities say so. Strip is the closest shape.
      return D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP;
    case PrimitiveType::kLine:
      return D3D_PRIMITIVE_TOPOLOGY_LINELIST;
    case PrimitiveType::kLineStrip:
      return D3D_PRIMITIVE_TOPOLOGY_LINESTRIP;
    case PrimitiveType::kPoint:
      return D3D_PRIMITIVE_TOPOLOGY_POINTLIST;
  }
  return D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
}

constexpr bool TopologyIsStrip(PrimitiveType type) {
  switch (type) {
    case PrimitiveType::kTriangleStrip:
    case PrimitiveType::kLineStrip:
    case PrimitiveType::kTriangleFan:
      return true;
    default:
      return false;
  }
}

constexpr DXGI_FORMAT ToDXGIIndexFormat(IndexType type) {
  switch (type) {
    case IndexType::k16bit:
      return DXGI_FORMAT_R16_UINT;
    case IndexType::k32bit:
      return DXGI_FORMAT_R32_UINT;
    case IndexType::kUnknown:
    case IndexType::kNone:
      return DXGI_FORMAT_UNKNOWN;
  }
  return DXGI_FORMAT_UNKNOWN;
}

constexpr DXGI_FORMAT ToDXGIVertexFormat(VertexAttributeFormat format) {
  switch (format) {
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
    case VertexAttributeFormat::kFloat16x3:
      // No three component 16 bit format exists.
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kFloat16x4:
      return DXGI_FORMAT_R16G16B16A16_FLOAT;
    case VertexAttributeFormat::kSInt8:
      return DXGI_FORMAT_R8_SINT;
    case VertexAttributeFormat::kSInt8x2:
      return DXGI_FORMAT_R8G8_SINT;
    case VertexAttributeFormat::kSInt8x3:
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kSInt8x4:
      return DXGI_FORMAT_R8G8B8A8_SINT;
    case VertexAttributeFormat::kUInt8:
      return DXGI_FORMAT_R8_UINT;
    case VertexAttributeFormat::kUInt8x2:
      return DXGI_FORMAT_R8G8_UINT;
    case VertexAttributeFormat::kUInt8x3:
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kUInt8x4:
      return DXGI_FORMAT_R8G8B8A8_UINT;
    case VertexAttributeFormat::kSInt16:
      return DXGI_FORMAT_R16_SINT;
    case VertexAttributeFormat::kSInt16x2:
      return DXGI_FORMAT_R16G16_SINT;
    case VertexAttributeFormat::kSInt16x3:
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kSInt16x4:
      return DXGI_FORMAT_R16G16B16A16_SINT;
    case VertexAttributeFormat::kUInt16:
      return DXGI_FORMAT_R16_UINT;
    case VertexAttributeFormat::kUInt16x2:
      return DXGI_FORMAT_R16G16_UINT;
    case VertexAttributeFormat::kUInt16x3:
      return DXGI_FORMAT_UNKNOWN;
    case VertexAttributeFormat::kUInt16x4:
      return DXGI_FORMAT_R16G16B16A16_UINT;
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
    case VertexAttributeFormat::kInvalid:
      return DXGI_FORMAT_UNKNOWN;
  }
  return DXGI_FORMAT_UNKNOWN;
}

constexpr D3D12_TEXTURE_ADDRESS_MODE ToD3D12AddressMode(
    SamplerAddressMode mode) {
  switch (mode) {
    case SamplerAddressMode::kClampToEdge:
      return D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    case SamplerAddressMode::kRepeat:
      return D3D12_TEXTURE_ADDRESS_MODE_WRAP;
    case SamplerAddressMode::kMirror:
      return D3D12_TEXTURE_ADDRESS_MODE_MIRROR;
    case SamplerAddressMode::kDecal:
      return D3D12_TEXTURE_ADDRESS_MODE_BORDER;
  }
  return D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
}

/// Builds the sampler filter from the three Impeller filter axes.
constexpr D3D12_FILTER ToD3D12Filter(const SamplerDescriptor& desc) {
  if (desc.max_anisotropy > 1 && desc.min_filter == MinMagFilter::kLinear &&
      desc.mag_filter == MinMagFilter::kLinear &&
      desc.mip_filter == MipFilter::kLinear) {
    return D3D12_FILTER_ANISOTROPIC;
  }
  const bool min_linear = desc.min_filter == MinMagFilter::kLinear;
  const bool mag_linear = desc.mag_filter == MinMagFilter::kLinear;
  const bool mip_linear = desc.mip_filter == MipFilter::kLinear;
  // D3D12_FILTER packs min, mag and mip as bits 4, 2 and 0 respectively.
  const UINT bits = (min_linear ? 0x10u : 0u) | (mag_linear ? 0x4u : 0u) |
                    (mip_linear ? 0x1u : 0u);
  return static_cast<D3D12_FILTER>(bits);
}

constexpr D3D12_SAMPLER_DESC ToD3D12SamplerDesc(const SamplerDescriptor& desc,
                                                uint32_t max_anisotropy) {
  D3D12_SAMPLER_DESC result = {};
  result.Filter = ToD3D12Filter(desc);
  result.AddressU = ToD3D12AddressMode(desc.width_address_mode);
  result.AddressV = ToD3D12AddressMode(desc.height_address_mode);
  result.AddressW = ToD3D12AddressMode(desc.depth_address_mode);
  result.MipLODBias = 0.0f;
  uint32_t anisotropy = desc.max_anisotropy;
  if (anisotropy > max_anisotropy) {
    anisotropy = max_anisotropy;
  }
  result.MaxAnisotropy = anisotropy < 1u ? 1u : anisotropy;
  result.ComparisonFunc = D3D12_COMPARISON_FUNC_NEVER;
  // Decal addressing reads transparent black outside the texture.
  result.BorderColor[0] = 0.0f;
  result.BorderColor[1] = 0.0f;
  result.BorderColor[2] = 0.0f;
  result.BorderColor[3] = 0.0f;
  result.MinLOD = 0.0f;
  result.MaxLOD =
      desc.mip_filter == MipFilter::kBase ? 0.0f : D3D12_FLOAT32_MAX;
  return result;
}

constexpr uint32_t ToD3D12SampleCount(SampleCount count) {
  return static_cast<uint32_t>(count);
}

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_FORMATS_D3D12_H_
