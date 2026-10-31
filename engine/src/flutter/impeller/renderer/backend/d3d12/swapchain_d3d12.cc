// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/swapchain_d3d12.h"

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/surface_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/render_target.h"

namespace impeller {

static constexpr PixelFormat kSwapchainFormat = PixelFormat::kB8G8R8A8UNormInt;

std::shared_ptr<SwapchainD3D12> SwapchainD3D12::Create(
    const std::shared_ptr<ContextD3D12>& context,
    HWND window,
    ISize size) {
  auto swapchain = std::shared_ptr<SwapchainD3D12>(
      new SwapchainD3D12(context, window, size));
  if (!swapchain->IsValid()) {
    return nullptr;
  }
  return swapchain;
}

SwapchainD3D12::SwapchainD3D12(const std::shared_ptr<ContextD3D12>& context,
                               HWND window,
                               ISize size)
    : context_(context),
      window_(window),
      size_(size.Max(ISize{1, 1})),
      pending_size_(size_) {
  if (!context || !window) {
    return;
  }
  ComPtr<IDXGIFactory4> factory;
  if (HRESULT result = ::CreateDXGIFactory2(0, IID_PPV_ARGS(&factory));
      FAILED(result)) {
    VALIDATION_LOG << "Could not create DXGI factory: "
                   << HResultToString(result);
    return;
  }
  DXGI_SWAP_CHAIN_DESC1 desc = {};
  desc.Width = static_cast<UINT>(size_.width);
  desc.Height = static_cast<UINT>(size_.height);
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.Stereo = FALSE;
  desc.SampleDesc.Count = 1u;
  desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  desc.BufferCount = kBufferCount;
  desc.Scaling = DXGI_SCALING_STRETCH;
  desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
  desc.Flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;

  ComPtr<IDXGISwapChain1> swapchain1;
  if (HRESULT result = factory->CreateSwapChainForHwnd(
          context->GetQueue(), window, &desc, nullptr, nullptr, &swapchain1);
      FAILED(result)) {
    VALIDATION_LOG << "Could not create swapchain: " << HResultToString(result);
    return;
  }
  if (FAILED(swapchain1.As(&swapchain_))) {
    VALIDATION_LOG << "The swapchain does not support IDXGISwapChain3.";
    return;
  }
  factory->MakeWindowAssociation(window, DXGI_MWA_NO_ALT_ENTER);
  swapchain_->SetMaximumFrameLatency(2u);
  frame_latency_waitable_ = swapchain_->GetFrameLatencyWaitableObject();

  if (!CreateBackBuffers(*context)) {
    return;
  }
  is_valid_ = true;
}

SwapchainD3D12::~SwapchainD3D12() {
  if (auto context = context_.lock()) {
    context->WaitIdle();
  }
  if (frame_latency_waitable_) {
    ::CloseHandle(frame_latency_waitable_);
  }
}

bool SwapchainD3D12::IsValid() const {
  return is_valid_;
}

const ISize& SwapchainD3D12::GetSize() const {
  return size_;
}

void SwapchainD3D12::UpdateSurfaceSize(ISize size) {
  pending_size_ = size.Max(ISize{1, 1});
}

bool SwapchainD3D12::CreateBackBuffers(const ContextD3D12& context) {
  back_buffers_.clear();
  msaa_texture_.reset();
  depth_stencil_texture_.reset();
  for (UINT i = 0; i < kBufferCount; i++) {
    ComPtr<ID3D12Resource> resource;
    if (HRESULT result = swapchain_->GetBuffer(i, IID_PPV_ARGS(&resource));
        FAILED(result)) {
      VALIDATION_LOG << "Could not get swapchain buffer " << i << ": "
                     << HResultToString(result);
      return false;
    }
    TextureDescriptor desc;
    desc.storage_mode = StorageMode::kDevicePrivate;
    desc.type = TextureType::kTexture2D;
    desc.format = kSwapchainFormat;
    desc.size = size_;
    desc.mip_count = 1u;
    desc.usage = TextureUsage::kRenderTarget;
    auto texture = std::make_shared<TextureD3D12>(
        std::const_pointer_cast<ContextD3D12>(context.shared_from_this()), desc,
        std::move(resource), D3D12_RESOURCE_STATE_PRESENT,
        /*is_wrapped=*/true);
    texture->SetLabel("Swapchain Back Buffer");
    back_buffers_.push_back(std::move(texture));
  }
  return true;
}

bool SwapchainD3D12::Resize(const ContextD3D12& context, ISize size) {
  TRACE_EVENT0("impeller", "SwapchainD3D12::Resize");
  // Every reference to the old buffers has to be gone first.
  context.WaitIdle();
  back_buffers_.clear();
  msaa_texture_.reset();
  depth_stencil_texture_.reset();
  if (HRESULT result = swapchain_->ResizeBuffers(
          kBufferCount, static_cast<UINT>(size.width),
          static_cast<UINT>(size.height), DXGI_FORMAT_B8G8R8A8_UNORM,
          DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT);
      FAILED(result)) {
    VALIDATION_LOG << "Could not resize swapchain: " << HResultToString(result);
    return false;
  }
  size_ = size;
  return CreateBackBuffers(context);
}

std::unique_ptr<Surface> SwapchainD3D12::AcquireNextDrawable() {
  TRACE_EVENT0("impeller", "SwapchainD3D12::AcquireNextDrawable");
  auto context = context_.lock();
  if (!context || !is_valid_) {
    return nullptr;
  }
  if (pending_size_ != size_) {
    if (!Resize(*context, pending_size_)) {
      return nullptr;
    }
  }
  if (frame_latency_waitable_) {
    ::WaitForSingleObjectEx(frame_latency_waitable_, 1000, TRUE);
  }
  const UINT index = swapchain_->GetCurrentBackBufferIndex();
  if (index >= back_buffers_.size()) {
    return nullptr;
  }
  const auto& back_buffer = back_buffers_[index];

  if (!msaa_texture_) {
    TextureDescriptor desc;
    desc.storage_mode = StorageMode::kDeviceTransient;
    desc.type = TextureType::kTexture2DMultisample;
    desc.sample_count = SampleCount::kCount4;
    desc.format = kSwapchainFormat;
    desc.size = size_;
    desc.usage = TextureUsage::kRenderTarget;
    msaa_texture_ = context->GetResourceAllocator()->CreateTexture(desc);
    if (!msaa_texture_) {
      VALIDATION_LOG << "Could not create the swapchain MSAA texture.";
      return nullptr;
    }
    msaa_texture_->SetLabel("Swapchain MSAA");
  }

  RenderTarget target;
  ColorAttachment color0;
  color0.texture = msaa_texture_;
  color0.resolve_texture = back_buffer;
  color0.load_action = LoadAction::kClear;
  color0.store_action = StoreAction::kMultisampleResolve;
  color0.clear_color = Color::BlackTransparent();
  target.SetColorAttachment(color0, 0u);
  target.SetupDepthStencilAttachments(
      *context, *context->GetResourceAllocator(), size_, /*msaa=*/true,
      "Swapchain", RenderTarget::kDefaultStencilAttachmentConfig,
      depth_stencil_texture_);
  if (!depth_stencil_texture_ && target.GetDepthAttachment().has_value()) {
    depth_stencil_texture_ = target.GetDepthAttachment()->texture;
  }
  return SurfaceD3D12::Create(shared_from_this(), target, back_buffer);
}

bool SwapchainD3D12::Present(const std::shared_ptr<TextureD3D12>& back_buffer) {
  TRACE_EVENT0("impeller", "SwapchainD3D12::Present");
  auto context = context_.lock();
  if (!context || !back_buffer) {
    return false;
  }
  if (!context->FlushCommandBuffers()) {
    return false;
  }
  auto command_buffer = context->CreateCommandBuffer();
  if (!command_buffer) {
    return false;
  }
  auto& command_buffer_d3d12 = CommandBufferD3D12::Cast(*command_buffer);
  command_buffer_d3d12.Track(back_buffer);
  back_buffer->TransitionTo(command_buffer_d3d12.GetCommandList(),
                            D3D12_RESOURCE_STATE_PRESENT);
  if (!context->GetCommandQueue()->Submit({command_buffer}).ok()) {
    return false;
  }
  const HRESULT result = swapchain_->Present(1u, 0u);
  if (FAILED(result) && result != DXGI_STATUS_OCCLUDED) {
    VALIDATION_LOG << "Could not present: " << HResultToString(result);
    if (result == DXGI_ERROR_DEVICE_REMOVED ||
        result == DXGI_ERROR_DEVICE_RESET) {
      VALIDATION_LOG << "The Direct3D 12 device was removed: "
                     << HResultToString(
                            context->GetDevice()->GetDeviceRemovedReason());
    }
    return false;
  }
  return true;
}

}  // namespace impeller
