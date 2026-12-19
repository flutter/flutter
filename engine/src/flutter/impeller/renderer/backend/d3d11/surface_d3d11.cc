// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/surface_d3d11.h"

#include <ios>

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/formats_d3d11.h"
#include "impeller/renderer/backend/d3d11/texture_d3d11.h"
#include "impeller/renderer/render_target.h"

namespace impeller {

std::unique_ptr<SurfaceD3D11> SurfaceD3D11::WrapSwapchainBackBuffer(
    const std::shared_ptr<Context>& context,
    Microsoft::WRL::ComPtr<IDXGISwapChain> swapchain,
    UINT sync_interval) {
  TRACE_EVENT0("impeller", "SurfaceD3D11::WrapSwapchainBackBuffer");
  if (!context || !context->IsValid() || !swapchain ||
      context->GetBackendType() != Context::BackendType::kD3D11) {
    return nullptr;
  }
  auto context_d3d11 = std::static_pointer_cast<ContextD3D11>(context);

  Microsoft::WRL::ComPtr<ID3D11Texture2D> back_buffer;
  HRESULT hr =
      swapchain->GetBuffer(0, IID_PPV_ARGS(back_buffer.GetAddressOf()));
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not get the swapchain back buffer. HRESULT: 0x"
                   << std::hex << hr;
    return nullptr;
  }

  D3D11_TEXTURE2D_DESC back_buffer_desc = {};
  back_buffer->GetDesc(&back_buffer_desc);
  const PixelFormat color_format = FromDXGIFormat(back_buffer_desc.Format);
  if (color_format == PixelFormat::kUnknown) {
    VALIDATION_LOG << "Unsupported swapchain format.";
    return nullptr;
  }
  const ISize size{static_cast<int64_t>(back_buffer_desc.Width),
                   static_cast<int64_t>(back_buffer_desc.Height)};

  TextureDescriptor color_desc;
  color_desc.type = TextureType::kTexture2D;
  color_desc.format = color_format;
  color_desc.size = size;
  color_desc.usage = TextureUsage::kRenderTarget;
  color_desc.sample_count = SampleCount::kCount1;
  color_desc.storage_mode = StorageMode::kDevicePrivate;
  if (back_buffer_desc.BindFlags & D3D11_BIND_SHADER_RESOURCE) {
    color_desc.usage |= TextureUsage::kShaderRead;
  }

  auto color_texture =
      TextureD3D11::Wrap(context_d3d11, color_desc, std::move(back_buffer));
  if (!color_texture) {
    return nullptr;
  }
  color_texture->SetLabel("SwapchainBackBuffer");

  ColorAttachment color0;
  color0.texture = color_texture;
  color0.clear_color = Color::DarkSlateGray();
  color0.load_action = LoadAction::kClear;
  color0.store_action = StoreAction::kStore;

  TextureDescriptor depth_stencil_desc;
  depth_stencil_desc.type = TextureType::kTexture2D;
  depth_stencil_desc.format =
      context->GetCapabilities()->GetDefaultDepthStencilFormat();
  depth_stencil_desc.size = size;
  depth_stencil_desc.usage = TextureUsage::kRenderTarget;
  depth_stencil_desc.sample_count = SampleCount::kCount1;
  depth_stencil_desc.storage_mode = StorageMode::kDevicePrivate;
  auto depth_stencil_texture =
      context->GetResourceAllocator()->CreateTexture(depth_stencil_desc);
  if (!depth_stencil_texture) {
    return nullptr;
  }
  depth_stencil_texture->SetLabel("SwapchainDepthStencil");

  DepthAttachment depth0;
  depth0.clear_depth = 0;
  depth0.texture = depth_stencil_texture;
  depth0.load_action = LoadAction::kClear;
  depth0.store_action = StoreAction::kDontCare;

  StencilAttachment stencil0;
  stencil0.clear_stencil = 0;
  stencil0.texture = depth_stencil_texture;
  stencil0.load_action = LoadAction::kClear;
  stencil0.store_action = StoreAction::kDontCare;

  RenderTarget render_target;
  render_target.SetColorAttachment(color0, 0u);
  render_target.SetDepthAttachment(depth0);
  render_target.SetStencilAttachment(stencil0);

  return std::unique_ptr<SurfaceD3D11>(
      new SurfaceD3D11(render_target, std::move(swapchain), sync_interval));
}

SurfaceD3D11::SurfaceD3D11(const RenderTarget& target,
                           Microsoft::WRL::ComPtr<IDXGISwapChain> swapchain,
                           UINT sync_interval)
    : Surface(target),
      swapchain_(std::move(swapchain)),
      sync_interval_(sync_interval) {}

// |Surface|
SurfaceD3D11::~SurfaceD3D11() = default;

// |Surface|
bool SurfaceD3D11::Present() const {
  if (!swapchain_) {
    return false;
  }
  HRESULT hr = swapchain_->Present(sync_interval_, 0);
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not present the swapchain. HRESULT: 0x" << std::hex
                   << hr;
    return false;
  }
  return true;
}

}  // namespace impeller
