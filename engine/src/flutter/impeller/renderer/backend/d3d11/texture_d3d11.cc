// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/texture_d3d11.h"

#include <algorithm>
#include <ios>
#include <string>

#include "flutter/fml/logging.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/formats_d3d11.h"

namespace impeller {

namespace {

bool FormatSupports(ID3D11Device* device, DXGI_FORMAT format, UINT support) {
  UINT format_support = 0;
  if (FAILED(device->CheckFormatSupport(format, &format_support))) {
    return false;
  }
  return (format_support & support) == support;
}

UINT GetArraySize(const TextureDescriptor& desc) {
  switch (desc.type) {
    case TextureType::kTextureCube:
      return 6u;
    case TextureType::kTexture2DArray:
      return std::max<UINT>(desc.array_layer_count, 1u);
    case TextureType::kTexture2D:
    case TextureType::kTexture2DMultisample:
    case TextureType::kTextureExternalOES:
      return 1u;
  }
  FML_UNREACHABLE();
}

bool IsArrayLike(const TextureDescriptor& desc) {
  return desc.type == TextureType::kTextureCube ||
         desc.type == TextureType::kTexture2DArray;
}

bool IsMultisampled(const TextureDescriptor& desc) {
  return desc.type == TextureType::kTexture2DMultisample ||
         desc.sample_count != SampleCount::kCount1;
}

}  // namespace

TextureD3D11::TextureD3D11(std::weak_ptr<ContextD3D11> context,
                           TextureDescriptor desc)
    : TextureD3D11(std::move(context), desc, nullptr) {
  auto strong_context = context_.lock();
  if (!strong_context) {
    VALIDATION_LOG << "No D3D11 context to create the texture with.";
    return;
  }
  device_ = strong_context->GetDevice();

  const TextureDescriptor& tex_desc = GetTextureDescriptor();
  if (!tex_desc.IsValid()) {
    VALIDATION_LOG << "Invalid texture descriptor.";
    return;
  }

  const DXGI_FORMAT resource_format = ToDXGIResourceFormat(tex_desc.format);
  if (resource_format == DXGI_FORMAT_UNKNOWN) {
    VALIDATION_LOG << "Pixel format " << PixelFormatToString(tex_desc.format)
                   << " is not supported by the D3D11 backend.";
    return;
  }

  const bool is_depth_stencil = IsDepthStencilPixelFormatD3D11(tex_desc.format);
  const bool is_multisampled = IsMultisampled(tex_desc);
  const DXGI_FORMAT view_format = ToDXGIFormat(tex_desc.format);

  UINT bind_flags = 0;
  UINT misc_flags = 0;
  if (is_depth_stencil) {
    bind_flags |= D3D11_BIND_DEPTH_STENCIL;
    if (tex_desc.usage & TextureUsage::kShaderRead) {
      bind_flags |= D3D11_BIND_SHADER_RESOURCE;
    }
  } else {
    // Color textures are always sampleable. This is cheap and avoids issues
    // with textures that are sampled without declaring it in their usage.
    bind_flags |= D3D11_BIND_SHADER_RESOURCE;
    if ((tex_desc.usage & TextureUsage::kRenderTarget) &&
        FormatSupports(device_.Get(), view_format,
                       D3D11_FORMAT_SUPPORT_RENDER_TARGET)) {
      bind_flags |= D3D11_BIND_RENDER_TARGET;
    }
    if (tex_desc.mip_count > 1u && !is_multisampled &&
        !IsCompressed(tex_desc.format) &&
        FormatSupports(device_.Get(), view_format,
                       D3D11_FORMAT_SUPPORT_RENDER_TARGET |
                           D3D11_FORMAT_SUPPORT_MIP_AUTOGEN)) {
      bind_flags |= D3D11_BIND_RENDER_TARGET;
      misc_flags |= D3D11_RESOURCE_MISC_GENERATE_MIPS;
    }
  }
  if (tex_desc.type == TextureType::kTextureCube) {
    misc_flags |= D3D11_RESOURCE_MISC_TEXTURECUBE;
  }

  D3D11_TEXTURE2D_DESC d3d_desc = {};
  d3d_desc.Width = static_cast<UINT>(tex_desc.size.width);
  d3d_desc.Height = static_cast<UINT>(tex_desc.size.height);
  d3d_desc.MipLevels =
      is_multisampled ? 1u : static_cast<UINT>(tex_desc.mip_count);
  d3d_desc.ArraySize = GetArraySize(tex_desc);
  d3d_desc.Format = resource_format;
  d3d_desc.SampleDesc.Count = ToD3D11SampleCount(tex_desc.sample_count);
  d3d_desc.SampleDesc.Quality = 0;
  d3d_desc.Usage = D3D11_USAGE_DEFAULT;
  d3d_desc.BindFlags = bind_flags;
  d3d_desc.CPUAccessFlags = 0;
  d3d_desc.MiscFlags = misc_flags;

  HRESULT hr =
      device_->CreateTexture2D(&d3d_desc, nullptr, texture_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create D3D11 texture ("
                   << PixelFormatToString(tex_desc.format) << " "
                   << tex_desc.size << "). HRESULT: 0x" << std::hex << hr;
    texture_.Reset();
    return;
  }

  resource_format_ = resource_format;
  supports_generate_mips_ =
      (misc_flags & D3D11_RESOURCE_MISC_GENERATE_MIPS) != 0;
  is_valid_ = true;
}

TextureD3D11::TextureD3D11(std::weak_ptr<ContextD3D11> context,
                           TextureDescriptor desc,
                           Microsoft::WRL::ComPtr<ID3D11Texture2D> texture)
    : Texture(desc),
      context_(std::move(context)),
      texture_(std::move(texture)) {
  if (!texture_) {
    return;
  }
  texture_->GetDevice(device_.GetAddressOf());
  D3D11_TEXTURE2D_DESC d3d_desc = {};
  texture_->GetDesc(&d3d_desc);
  resource_format_ = d3d_desc.Format;
  supports_generate_mips_ =
      (d3d_desc.MiscFlags & D3D11_RESOURCE_MISC_GENERATE_MIPS) != 0;
  is_valid_ = true;
}

std::shared_ptr<TextureD3D11> TextureD3D11::Wrap(
    std::weak_ptr<ContextD3D11> context,
    TextureDescriptor desc,
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture) {
  if (!texture) {
    return nullptr;
  }
  auto result = std::shared_ptr<TextureD3D11>(
      new TextureD3D11(std::move(context), desc, std::move(texture)));
  if (!result->IsValid()) {
    return nullptr;
  }
  return result;
}

// |Texture|
TextureD3D11::~TextureD3D11() = default;

ID3D11Texture2D* TextureD3D11::GetTexture() const {
  return texture_.Get();
}

DXGI_FORMAT TextureD3D11::GetResourceFormat() const {
  return resource_format_;
}

bool TextureD3D11::SupportsGenerateMips() const {
  return supports_generate_mips_;
}

void TextureD3D11::SetMipmapGenerated() {
  mipmap_generated_ = true;
}

// |Texture|
bool TextureD3D11::IsValid() const {
  return is_valid_;
}

// |Texture|
ISize TextureD3D11::GetSize() const {
  return GetTextureDescriptor().size;
}

// |Texture|
void TextureD3D11::SetLabel(std::string_view label) {
  SetD3D11DebugName(texture_.Get(), label);
}

// |Texture|
void TextureD3D11::SetLabel(std::string_view label, std::string_view trailing) {
  std::string combined{label};
  combined.append(trailing);
  SetLabel(combined);
}

ID3D11ShaderResourceView* TextureD3D11::GetSRV() {
  if (!is_valid_) {
    return nullptr;
  }
  std::scoped_lock lock(views_mutex_);
  if (srv_ || srv_failed_) {
    return srv_.Get();
  }

  D3D11_TEXTURE2D_DESC tex_desc = {};
  texture_->GetDesc(&tex_desc);
  if ((tex_desc.BindFlags & D3D11_BIND_SHADER_RESOURCE) == 0) {
    srv_failed_ = true;
    return nullptr;
  }

  const TextureDescriptor& desc = GetTextureDescriptor();
  D3D11_SHADER_RESOURCE_VIEW_DESC srv_desc = {};
  srv_desc.Format = ToDXGIShaderResourceViewFormat(desc.format);
  if (srv_desc.Format == DXGI_FORMAT_UNKNOWN) {
    srv_desc.Format = tex_desc.Format;
  }
  if (tex_desc.SampleDesc.Count > 1) {
    srv_desc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
  } else if (desc.type == TextureType::kTextureCube &&
             (tex_desc.MiscFlags & D3D11_RESOURCE_MISC_TEXTURECUBE)) {
    srv_desc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURECUBE;
    srv_desc.TextureCube.MostDetailedMip = 0;
    srv_desc.TextureCube.MipLevels = tex_desc.MipLevels;
  } else if (desc.type == TextureType::kTexture2DArray ||
             tex_desc.ArraySize > 1) {
    srv_desc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DARRAY;
    srv_desc.Texture2DArray.MostDetailedMip = 0;
    srv_desc.Texture2DArray.MipLevels = tex_desc.MipLevels;
    srv_desc.Texture2DArray.FirstArraySlice = 0;
    srv_desc.Texture2DArray.ArraySize = tex_desc.ArraySize;
  } else {
    srv_desc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
    srv_desc.Texture2D.MostDetailedMip = 0;
    srv_desc.Texture2D.MipLevels = tex_desc.MipLevels;
  }

  HRESULT hr = device_->CreateShaderResourceView(texture_.Get(), &srv_desc,
                                                 srv_.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create D3D11 shader resource view. HRESULT: 0x"
                   << std::hex << hr;
    srv_.Reset();
    srv_failed_ = true;
    return nullptr;
  }
  return srv_.Get();
}

ID3D11RenderTargetView* TextureD3D11::GetRTV() {
  return GetRTV(0u, 0u);
}

ID3D11RenderTargetView* TextureD3D11::GetRTV(uint32_t mip_level,
                                             uint32_t slice) {
  if (!is_valid_) {
    return nullptr;
  }
  std::scoped_lock lock(views_mutex_);
  const auto key = std::make_pair(mip_level, slice);
  if (auto found = rtvs_.find(key); found != rtvs_.end()) {
    return found->second.Get();
  }

  D3D11_TEXTURE2D_DESC tex_desc = {};
  texture_->GetDesc(&tex_desc);
  if ((tex_desc.BindFlags & D3D11_BIND_RENDER_TARGET) == 0 ||
      mip_level >= tex_desc.MipLevels || slice >= tex_desc.ArraySize) {
    rtvs_[key] = nullptr;
    return nullptr;
  }

  const TextureDescriptor& desc = GetTextureDescriptor();
  D3D11_RENDER_TARGET_VIEW_DESC rtv_desc = {};
  rtv_desc.Format = ToDXGIFormat(desc.format);
  if (rtv_desc.Format == DXGI_FORMAT_UNKNOWN) {
    rtv_desc.Format = tex_desc.Format;
  }
  if (tex_desc.SampleDesc.Count > 1) {
    if (tex_desc.ArraySize > 1) {
      rtv_desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DMSARRAY;
      rtv_desc.Texture2DMSArray.FirstArraySlice = slice;
      rtv_desc.Texture2DMSArray.ArraySize = 1;
    } else {
      rtv_desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DMS;
    }
  } else if (tex_desc.ArraySize > 1 || IsArrayLike(desc)) {
    rtv_desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DARRAY;
    rtv_desc.Texture2DArray.MipSlice = mip_level;
    rtv_desc.Texture2DArray.FirstArraySlice = slice;
    rtv_desc.Texture2DArray.ArraySize = 1;
  } else {
    rtv_desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D;
    rtv_desc.Texture2D.MipSlice = mip_level;
  }

  Microsoft::WRL::ComPtr<ID3D11RenderTargetView> rtv;
  HRESULT hr = device_->CreateRenderTargetView(texture_.Get(), &rtv_desc,
                                               rtv.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create D3D11 render target view. HRESULT: 0x"
                   << std::hex << hr;
    rtv.Reset();
  }
  rtvs_[key] = rtv;
  return rtv.Get();
}

ID3D11DepthStencilView* TextureD3D11::GetDSV() {
  return GetDSV(0u, 0u);
}

ID3D11DepthStencilView* TextureD3D11::GetDSV(uint32_t mip_level,
                                             uint32_t slice) {
  if (!is_valid_) {
    return nullptr;
  }
  std::scoped_lock lock(views_mutex_);
  const auto key = std::make_pair(mip_level, slice);
  if (auto found = dsvs_.find(key); found != dsvs_.end()) {
    return found->second.Get();
  }

  D3D11_TEXTURE2D_DESC tex_desc = {};
  texture_->GetDesc(&tex_desc);
  const TextureDescriptor& desc = GetTextureDescriptor();
  const DXGI_FORMAT dsv_format = ToDXGIDepthStencilViewFormat(desc.format);
  if ((tex_desc.BindFlags & D3D11_BIND_DEPTH_STENCIL) == 0 ||
      dsv_format == DXGI_FORMAT_UNKNOWN || mip_level >= tex_desc.MipLevels ||
      slice >= tex_desc.ArraySize) {
    dsvs_[key] = nullptr;
    return nullptr;
  }

  D3D11_DEPTH_STENCIL_VIEW_DESC dsv_desc = {};
  dsv_desc.Format = dsv_format;
  dsv_desc.Flags = 0;
  if (tex_desc.SampleDesc.Count > 1) {
    if (tex_desc.ArraySize > 1) {
      dsv_desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DMSARRAY;
      dsv_desc.Texture2DMSArray.FirstArraySlice = slice;
      dsv_desc.Texture2DMSArray.ArraySize = 1;
    } else {
      dsv_desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DMS;
    }
  } else if (tex_desc.ArraySize > 1 || IsArrayLike(desc)) {
    dsv_desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DARRAY;
    dsv_desc.Texture2DArray.MipSlice = mip_level;
    dsv_desc.Texture2DArray.FirstArraySlice = slice;
    dsv_desc.Texture2DArray.ArraySize = 1;
  } else {
    dsv_desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2D;
    dsv_desc.Texture2D.MipSlice = mip_level;
  }

  Microsoft::WRL::ComPtr<ID3D11DepthStencilView> dsv;
  HRESULT hr = device_->CreateDepthStencilView(texture_.Get(), &dsv_desc,
                                               dsv.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create D3D11 depth stencil view. HRESULT: 0x"
                   << std::hex << hr;
    dsv.Reset();
  }
  dsvs_[key] = dsv;
  return dsv.Get();
}

// |Texture|
bool TextureD3D11::OnSetContents(const uint8_t* contents,
                                 size_t length,
                                 size_t slice) {
  if (!is_valid_ || contents == nullptr) {
    return false;
  }
  const TextureDescriptor& desc = GetTextureDescriptor();
  if (IsDepthStencilPixelFormatD3D11(desc.format) || IsMultisampled(desc)) {
    VALIDATION_LOG << "Cannot set the contents of depth/stencil or "
                      "multisampled D3D11 textures.";
    return false;
  }
  const size_t required = desc.GetByteSizeOfBaseMipLevel();
  if (length < required) {
    VALIDATION_LOG << "Texture contents too small. Expected " << required
                   << " bytes, got " << length << ".";
    return false;
  }
  auto context = context_.lock();
  if (!context) {
    return false;
  }

  D3D11_TEXTURE2D_DESC tex_desc = {};
  texture_->GetDesc(&tex_desc);
  if (slice >= tex_desc.ArraySize) {
    return false;
  }

  const UINT row_pitch = static_cast<UINT>(
      BytesPerRowForTextureWidth(desc.format, desc.size.width));
  const UINT subresource =
      D3D11CalcSubresource(0u, static_cast<UINT>(slice), tex_desc.MipLevels);
  {
    std::scoped_lock lock(context->GetDeviceContextMutex());
    context->GetDeviceContext()->UpdateSubresource(texture_.Get(), subresource,
                                                   nullptr, contents, row_pitch,
                                                   static_cast<UINT>(required));
  }
  return true;
}

// |Texture|
bool TextureD3D11::OnSetContents(std::shared_ptr<const fml::Mapping> mapping,
                                 size_t slice) {
  if (!mapping) {
    return false;
  }
  // UpdateSubresource copies the data, so the mapping can be released right
  // after.
  return OnSetContents(mapping->GetMapping(), mapping->GetSize(), slice);
}

}  // namespace impeller
