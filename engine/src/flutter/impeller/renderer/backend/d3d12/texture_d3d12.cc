// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/texture_d3d12.h"

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/command_buffer.h"
#include "third_party/abseil-cpp/absl/strings/str_cat.h"

namespace impeller {

TextureD3D12::TextureD3D12(std::weak_ptr<Context> context,
                           TextureDescriptor desc,
                           ComPtr<ID3D12Resource> resource,
                           D3D12_RESOURCE_STATES initial_state,
                           bool is_wrapped)
    : Texture(desc),
      context_(std::move(context)),
      resource_(std::move(resource)),
      format_(ToDXGIFormat(desc.format)),
      is_wrapped_(is_wrapped),
      state_(initial_state) {}

TextureD3D12::~TextureD3D12() {
  if (destruction_callback_) {
    destruction_callback_();
  }
  auto context = GetContext();
  if (!context) {
    return;
  }
  Lock lock(views_mutex_);
  for (const auto& view : rtvs_) {
    context->GetRenderTargetViewHeap().Free(view.slot);
  }
  for (const auto& view : dsvs_) {
    context->GetDepthStencilViewHeap().Free(view.slot);
  }
  for (const auto& view : mip_srvs_) {
    context->GetShaderResourceViewHeap().Free(view.slot);
  }
  context->GetShaderResourceViewHeap().Free(full_srv_);
}

std::shared_ptr<ContextD3D12> TextureD3D12::GetContext() const {
  auto context = context_.lock();
  if (!context) {
    return nullptr;
  }
  return std::static_pointer_cast<ContextD3D12>(context);
}

ID3D12Resource* TextureD3D12::GetResource() const {
  return resource_.Get();
}

DXGI_FORMAT TextureD3D12::GetDXGIFormat() const {
  return format_;
}

bool TextureD3D12::IsWrapped() const {
  return is_wrapped_;
}

void TextureD3D12::SetDestructionCallback(fml::closure callback) {
  destruction_callback_ = std::move(callback);
}

D3D12_RESOURCE_STATES TextureD3D12::GetState() const {
  return state_;
}

void TextureD3D12::TransitionTo(ID3D12GraphicsCommandList* list,
                                D3D12_RESOURCE_STATES state) const {
  if (!list || state_ == state) {
    return;
  }
  D3D12_RESOURCE_BARRIER barrier = {};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource_.Get();
  barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  barrier.Transition.StateBefore = state_;
  barrier.Transition.StateAfter = state;
  list->ResourceBarrier(1, &barrier);
  state_ = state;
}

void TextureD3D12::TransitionSubresource(ID3D12GraphicsCommandList* list,
                                         uint32_t subresource,
                                         D3D12_RESOURCE_STATES from,
                                         D3D12_RESOURCE_STATES to) const {
  if (!list || from == to) {
    return;
  }
  D3D12_RESOURCE_BARRIER barrier = {};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource_.Get();
  barrier.Transition.Subresource = subresource;
  barrier.Transition.StateBefore = from;
  barrier.Transition.StateAfter = to;
  list->ResourceBarrier(1, &barrier);
}

void TextureD3D12::SetStateWithoutEncoding(D3D12_RESOURCE_STATES state) const {
  state_ = state;
}

uint32_t TextureD3D12::GetArraySize() const {
  const auto& desc = GetTextureDescriptor();
  switch (desc.type) {
    case TextureType::kTextureCube:
      return 6u;
    case TextureType::kTexture2DArray:
      return desc.array_layer_count;
    case TextureType::kTexture2D:
    case TextureType::kTexture2DMultisample:
    case TextureType::kTextureExternalOES:
      return 1u;
  }
  return 1u;
}

uint32_t TextureD3D12::GetSubresourceIndex(uint32_t mip_level,
                                           uint32_t slice) const {
  return mip_level + slice * static_cast<uint32_t>(GetMipCount());
}

D3D12_CPU_DESCRIPTOR_HANDLE TextureD3D12::GetRenderTargetView(
    uint32_t mip_level,
    uint32_t slice) const {
  Lock lock(views_mutex_);
  for (const auto& view : rtvs_) {
    if (view.mip_level == mip_level && view.slice == slice) {
      return view.slot.cpu;
    }
  }
  auto context = GetContext();
  if (!context) {
    return {};
  }
  auto slot = context->GetRenderTargetViewHeap().Allocate();
  if (!slot.has_value()) {
    return {};
  }
  const auto& desc = GetTextureDescriptor();
  D3D12_RENDER_TARGET_VIEW_DESC rtv = {};
  rtv.Format = format_;
  if (desc.sample_count != SampleCount::kCount1) {
    if (GetArraySize() > 1) {
      rtv.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DMSARRAY;
      rtv.Texture2DMSArray.FirstArraySlice = slice;
      rtv.Texture2DMSArray.ArraySize = 1;
    } else {
      rtv.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DMS;
    }
  } else if (GetArraySize() > 1) {
    rtv.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DARRAY;
    rtv.Texture2DArray.MipSlice = mip_level;
    rtv.Texture2DArray.FirstArraySlice = slice;
    rtv.Texture2DArray.ArraySize = 1;
  } else {
    rtv.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
    rtv.Texture2D.MipSlice = mip_level;
  }
  context->GetDevice()->CreateRenderTargetView(resource_.Get(), &rtv,
                                               slot->cpu);
  rtvs_.push_back(ViewKey{mip_level, slice, slot.value()});
  return slot->cpu;
}

D3D12_CPU_DESCRIPTOR_HANDLE TextureD3D12::GetDepthStencilView(
    uint32_t mip_level,
    uint32_t slice) const {
  Lock lock(views_mutex_);
  for (const auto& view : dsvs_) {
    if (view.mip_level == mip_level && view.slice == slice) {
      return view.slot.cpu;
    }
  }
  auto context = GetContext();
  if (!context) {
    return {};
  }
  auto slot = context->GetDepthStencilViewHeap().Allocate();
  if (!slot.has_value()) {
    return {};
  }
  const auto& desc = GetTextureDescriptor();
  D3D12_DEPTH_STENCIL_VIEW_DESC dsv = {};
  dsv.Format = format_;
  dsv.Flags = D3D12_DSV_FLAG_NONE;
  if (desc.sample_count != SampleCount::kCount1) {
    dsv.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2DMS;
  } else if (GetArraySize() > 1) {
    dsv.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2DARRAY;
    dsv.Texture2DArray.MipSlice = mip_level;
    dsv.Texture2DArray.FirstArraySlice = slice;
    dsv.Texture2DArray.ArraySize = 1;
  } else {
    dsv.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2D;
    dsv.Texture2D.MipSlice = mip_level;
  }
  context->GetDevice()->CreateDepthStencilView(resource_.Get(), &dsv,
                                               slot->cpu);
  dsvs_.push_back(ViewKey{mip_level, slice, slot.value()});
  return slot->cpu;
}

DescriptorSlotD3D12 TextureD3D12::CreateShaderResourceView(
    const ContextD3D12& context,
    uint32_t most_detailed_mip,
    uint32_t mip_levels,
    bool as_array) const {
  auto slot = context.GetShaderResourceViewHeap().Allocate();
  if (!slot.has_value()) {
    return {};
  }
  const auto& desc = GetTextureDescriptor();
  D3D12_SHADER_RESOURCE_VIEW_DESC srv = {};
  srv.Format = format_;
  srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
  if (IsDepthStencilFormat(desc.format)) {
    // Depth is never sampled by the renderer. Expose the depth plane so a
    // view still exists if something asks.
    srv.Format = desc.format == PixelFormat::kD32FloatS8UInt
                     ? DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS
                     : DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
  }
  const uint32_t array_size = GetArraySize();
  if (desc.sample_count != SampleCount::kCount1) {
    srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DMS;
  } else if (desc.type == TextureType::kTextureCube && !as_array) {
    srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURECUBE;
    srv.TextureCube.MostDetailedMip = most_detailed_mip;
    srv.TextureCube.MipLevels = mip_levels;
  } else if (array_size > 1 || as_array) {
    srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
    srv.Texture2DArray.MostDetailedMip = most_detailed_mip;
    srv.Texture2DArray.MipLevels = mip_levels;
    srv.Texture2DArray.FirstArraySlice = 0;
    srv.Texture2DArray.ArraySize = array_size;
  } else {
    srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    srv.Texture2D.MostDetailedMip = most_detailed_mip;
    srv.Texture2D.MipLevels = mip_levels;
  }
  context.GetDevice()->CreateShaderResourceView(resource_.Get(), &srv,
                                                slot->cpu);
  return slot.value();
}

D3D12_GPU_DESCRIPTOR_HANDLE TextureD3D12::GetShaderResourceView() const {
  Lock lock(views_mutex_);
  auto context = GetContext();
  if (!context) {
    return {};
  }
  // Every level is sampled, including ones written by a blit rather than
  // generated. Samplers that want the base level alone clamp the LOD.
  if (!full_srv_.IsValid()) {
    full_srv_ = CreateShaderResourceView(*context, 0u, ~0u, false);
  }
  return full_srv_.gpu;
}

D3D12_GPU_DESCRIPTOR_HANDLE TextureD3D12::GetMipShaderResourceView(
    uint32_t mip_level) const {
  Lock lock(views_mutex_);
  for (const auto& view : mip_srvs_) {
    if (view.mip_level == mip_level) {
      return view.slot.gpu;
    }
  }
  auto context = GetContext();
  if (!context) {
    return {};
  }
  auto slot = CreateShaderResourceView(*context, mip_level, 1u, true);
  mip_srvs_.push_back(ViewKey{mip_level, 0u, slot});
  return slot.gpu;
}

void TextureD3D12::SetMipmapGenerated() {
  mipmap_generated_ = true;
}

void TextureD3D12::SetLabel(std::string_view label) {
#ifdef IMPELLER_DEBUG
  if (resource_ && !label.empty()) {
    resource_->SetName(fml::Utf8ToWideString(std::string(label)).c_str());
  }
#endif  // IMPELLER_DEBUG
}

void TextureD3D12::SetLabel(std::string_view label, std::string_view trailing) {
#ifdef IMPELLER_DEBUG
  SetLabel(absl::StrCat(label, " ", trailing));
#endif  // IMPELLER_DEBUG
}

bool TextureD3D12::IsValid() const {
  return !!resource_;
}

ISize TextureD3D12::GetSize() const {
  return GetTextureDescriptor().size;
}

bool TextureD3D12::OnSetContents(const uint8_t* contents,
                                 size_t length,
                                 size_t slice) {
  if (!IsValid() || !contents) {
    return false;
  }
  const auto& desc = GetTextureDescriptor();
  if (length != desc.GetByteSizeOfBaseMipLevel()) {
    VALIDATION_LOG << "Illegal to set contents for invalid size.";
    return false;
  }
  auto context = GetContext();
  if (!context) {
    VALIDATION_LOG << "Context died before setting contents on texture.";
    return false;
  }
  auto staging =
      context->GetResourceAllocator()->CreateBufferWithCopy(contents, length);
  if (!staging) {
    VALIDATION_LOG << "Could not create staging buffer.";
    return false;
  }
  auto cmd_buffer = context->CreateCommandBuffer();
  if (!cmd_buffer) {
    return false;
  }
  auto blit_pass = cmd_buffer->CreateBlitPass();
  if (!blit_pass) {
    return false;
  }
  if (!blit_pass->AddCopy(DeviceBuffer::AsBufferView(staging),
                          shared_from_this(), std::nullopt, "SetContents", 0u,
                          static_cast<uint32_t>(slice), true)) {
    return false;
  }
  if (!blit_pass->EncodeCommands()) {
    return false;
  }
  return context->GetCommandQueue()->Submit({cmd_buffer}).ok();
}

bool TextureD3D12::OnSetContents(std::shared_ptr<const fml::Mapping> mapping,
                                 size_t slice) {
  return OnSetContents(mapping->GetMapping(), mapping->GetSize(), slice);
}

}  // namespace impeller
