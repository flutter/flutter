// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_FORMATS_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_FORMATS_D3D11_H_

#include <cstdint>

#include "flutter/fml/logging.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      The DXGI format used for views of a texture with the given
///             pixel format (the render target / unordered access view format
///             for color formats, the depth stencil view format for
///             depth/stencil formats).
///
///             Returns DXGI_FORMAT_UNKNOWN for formats that have no D3D11
///             equivalent.
///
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
    case PixelFormat::kR32Float:
      return DXGI_FORMAT_R32_FLOAT;
    case PixelFormat::kB10G10R10XR:
    case PixelFormat::kB10G10R10XRSRGB:
    case PixelFormat::kB10G10R10A10XR:
      // Apple extended range formats.
      return DXGI_FORMAT_UNKNOWN;
    case PixelFormat::kS8UInt:
      // D3D11 has no stencil-only format. Use a combined depth stencil format.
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
      return DXGI_FORMAT_UNKNOWN;
  }
  FML_UNREACHABLE();
}

//------------------------------------------------------------------------------
/// @brief      Whether the pixel format is a depth and/or stencil format
///             (one that is bound via a depth stencil view).
///
constexpr bool IsDepthStencilPixelFormatD3D11(PixelFormat format) {
  switch (format) {
    case PixelFormat::kS8UInt:
    case PixelFormat::kD24UnormS8Uint:
    case PixelFormat::kD32FloatS8UInt:
      return true;
    default:
      return false;
  }
}

//------------------------------------------------------------------------------
/// @brief      The DXGI format used to create the ID3D11Texture2D resource.
///
///             Depth/stencil textures are created with a typeless format so
///             that both depth stencil views and shader resource views can be
///             created for them (see ANGLE's texture_format_table).
///
constexpr DXGI_FORMAT ToDXGIResourceFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat::kS8UInt:
    case PixelFormat::kD24UnormS8Uint:
      return DXGI_FORMAT_R24G8_TYPELESS;
    case PixelFormat::kD32FloatS8UInt:
      return DXGI_FORMAT_R32G8X24_TYPELESS;
    default:
      return ToDXGIFormat(format);
  }
}

//------------------------------------------------------------------------------
/// @brief      The DXGI format of a shader resource view of a texture with the
///             given pixel format. Depth/stencil textures expose their depth
///             component.
///
constexpr DXGI_FORMAT ToDXGIShaderResourceViewFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat::kS8UInt:
    case PixelFormat::kD24UnormS8Uint:
      return DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
    case PixelFormat::kD32FloatS8UInt:
      return DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
    default:
      return ToDXGIFormat(format);
  }
}

//------------------------------------------------------------------------------
/// @brief      The DXGI format of a depth stencil view of a texture with the
///             given pixel format, or DXGI_FORMAT_UNKNOWN if the format is not
///             a depth/stencil format.
///
constexpr DXGI_FORMAT ToDXGIDepthStencilViewFormat(PixelFormat format) {
  switch (format) {
    case PixelFormat::kS8UInt:
    case PixelFormat::kD24UnormS8Uint:
      return DXGI_FORMAT_D24_UNORM_S8_UINT;
    case PixelFormat::kD32FloatS8UInt:
      return DXGI_FORMAT_D32_FLOAT_S8X24_UINT;
    default:
      return DXGI_FORMAT_UNKNOWN;
  }
}

//------------------------------------------------------------------------------
/// @brief      The pixel format corresponding to a DXGI format, for wrapping
///             externally created textures (e.g. swapchain back buffers).
///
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
    case DXGI_FORMAT_R24G8_TYPELESS:
      return PixelFormat::kD24UnormS8Uint;
    case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
    case DXGI_FORMAT_R32G8X24_TYPELESS:
      return PixelFormat::kD32FloatS8UInt;
    case DXGI_FORMAT_BC1_UNORM:
      return PixelFormat::kBC1RGBAUNormInt;
    case DXGI_FORMAT_BC1_UNORM_SRGB:
      return PixelFormat::kBC1RGBAUNormIntSRGB;
    case DXGI_FORMAT_BC3_UNORM:
      return PixelFormat::kBC3RGBAUNormInt;
    case DXGI_FORMAT_BC3_UNORM_SRGB:
      return PixelFormat::kBC3RGBAUNormIntSRGB;
    case DXGI_FORMAT_BC5_UNORM:
      return PixelFormat::kBC5RGUNormInt;
    case DXGI_FORMAT_BC7_UNORM:
      return PixelFormat::kBC7RGBAUNormInt;
    case DXGI_FORMAT_BC7_UNORM_SRGB:
      return PixelFormat::kBC7RGBAUNormIntSRGB;
    default:
      return PixelFormat::kUnknown;
  }
}

//------------------------------------------------------------------------------
/// @brief      The D3D11 sample count for an Impeller sample count.
///
constexpr UINT ToD3D11SampleCount(SampleCount count) {
  return static_cast<UINT>(count);
}

//------------------------------------------------------------------------------
/// @brief      The D3D11 texture address mode. Decal maps to BORDER mode; the
///             sampler state must use a transparent black border color.
///
constexpr D3D11_TEXTURE_ADDRESS_MODE ToD3D11AddressMode(
    SamplerAddressMode mode) {
  switch (mode) {
    case SamplerAddressMode::kClampToEdge:
      return D3D11_TEXTURE_ADDRESS_CLAMP;
    case SamplerAddressMode::kRepeat:
      return D3D11_TEXTURE_ADDRESS_WRAP;
    case SamplerAddressMode::kMirror:
      return D3D11_TEXTURE_ADDRESS_MIRROR;
    case SamplerAddressMode::kDecal:
      return D3D11_TEXTURE_ADDRESS_BORDER;
  }
  FML_UNREACHABLE();
}

//------------------------------------------------------------------------------
/// @brief      The D3D11 filter for the given min/mag/mip filters. If
///             anisotropic filtering is requested and all filters are linear,
///             returns D3D11_FILTER_ANISOTROPIC.
///
///             MipFilter::kBase is treated like kNearest here. The sampler
///             must additionally clamp MaxLOD to 0 to only sample the base
///             level.
///
constexpr D3D11_FILTER ToD3D11Filter(MinMagFilter min_filter,
                                     MinMagFilter mag_filter,
                                     MipFilter mip_filter,
                                     uint32_t max_anisotropy) {
  const bool min_linear = min_filter == MinMagFilter::kLinear;
  const bool mag_linear = mag_filter == MinMagFilter::kLinear;
  const bool mip_linear = mip_filter == MipFilter::kLinear;
  if (max_anisotropy > 1u && min_linear && mag_linear && mip_linear) {
    return D3D11_FILTER_ANISOTROPIC;
  }
  // D3D11_FILTER bits: 0x1 = linear mip, 0x4 = linear mag, 0x10 = linear min.
  int filter = 0;
  if (mip_linear) {
    filter |= 0x1;
  }
  if (mag_linear) {
    filter |= 0x4;
  }
  if (min_linear) {
    filter |= 0x10;
  }
  return static_cast<D3D11_FILTER>(filter);
}

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_FORMATS_D3D11_H_
