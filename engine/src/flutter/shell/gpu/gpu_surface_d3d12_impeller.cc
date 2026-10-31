// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/gpu/gpu_surface_d3d12_impeller.h"

#include <memory>
#include <utility>

#include "flutter/flow/surface_frame.h"
#include "flutter/fml/make_copyable.h"
#include "flutter/fml/trace_event.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/display_list/dl_dispatcher.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/render_target.h"
#include "impeller/typographer/backends/skia/typographer_context_skia.h"

namespace flutter {

GPUSurfaceD3D12Impeller::GPUSurfaceD3D12Impeller(
    GPUSurfaceD3D12Delegate* delegate,
    std::shared_ptr<impeller::Context> context,
    bool render_to_surface)
    : delegate_(delegate), render_to_surface_(render_to_surface) {
  if (!context || !context->IsValid()) {
    return;
  }
  if (!delegate_) {
    FML_LOG(ERROR) << "A Direct3D 12 surface needs a delegate.";
    return;
  }
  auto aiks_context = std::make_shared<impeller::AiksContext>(
      context, impeller::TypographerContextSkia::Make());
  if (!aiks_context->IsValid()) {
    return;
  }
  impeller_context_ = std::move(context);
  aiks_context_ = std::move(aiks_context);
  is_valid_ = true;
}

GPUSurfaceD3D12Impeller::~GPUSurfaceD3D12Impeller() = default;

bool GPUSurfaceD3D12Impeller::IsValid() {
  return is_valid_;
}

std::unique_ptr<SurfaceFrame> GPUSurfaceD3D12Impeller::AcquireFrame(
    const DlISize& size) {
  if (!IsValid()) {
    FML_LOG(ERROR) << "Direct3D 12 surface was invalid.";
    return nullptr;
  }

  // Nothing to acquire or present when an external view embedder owns
  // presentation. The compositor presents the layers.
  if (!render_to_surface_) {
    return std::make_unique<SurfaceFrame>(
        nullptr, SurfaceFrame::FramebufferInfo{.supports_readback = true},
        [](const SurfaceFrame& surface_frame, DlCanvas* canvas) {
          return true;
        },
        [](const SurfaceFrame& surface_frame) { return true; }, size);
  }

  if (size.IsEmpty()) {
    FML_LOG(ERROR) << "Direct3D 12 surface was asked for an empty frame.";
    return nullptr;
  }

  const FlutterD3D12Texture texture = delegate_->AcquireTexture(size);
  if (!texture.resource) {
    FML_LOG(ERROR) << "Invalid texture given by the embedder.";
    return nullptr;
  }
  const impeller::PixelFormat format =
      impeller::FromDXGIFormat(static_cast<DXGI_FORMAT>(texture.format));
  if (format == impeller::PixelFormat::kUnknown) {
    FML_LOG(ERROR) << "Unsupported texture format " << texture.format
                   << " given by the embedder.";
    return nullptr;
  }

  const impeller::ISize frame_size{size.width, size.height};
  impeller::TextureDescriptor desc;
  desc.format = format;
  desc.size = frame_size;
  desc.storage_mode = impeller::StorageMode::kDevicePrivate;
  desc.mip_count = 1u;
  desc.usage = impeller::TextureUsage::kRenderTarget |
               impeller::TextureUsage::kShaderRead;

  auto wrapped_onscreen = std::make_shared<impeller::TextureD3D12>(
      impeller_context_, desc,
      impeller::ComPtr<ID3D12Resource>(
          static_cast<ID3D12Resource*>(texture.resource)),
      D3D12_RESOURCE_STATE_COMMON, /*is_wrapped=*/true);
  wrapped_onscreen->SetLabel("Onscreen");
  if (texture.destruction_callback) {
    wrapped_onscreen->SetDestructionCallback(
        [callback = texture.destruction_callback,
         user_data = texture.user_data]() { callback(user_data); });
  }

  if (transients_format_ != format) {
    impeller_context_->UpdateOffscreenLayerPixelFormat(format);
  }
  if (!msaa_texture_ || transients_size_ != frame_size ||
      transients_format_ != format) {
    impeller::TextureDescriptor msaa_desc;
    msaa_desc.storage_mode = impeller::StorageMode::kDeviceTransient;
    msaa_desc.type = impeller::TextureType::kTexture2DMultisample;
    msaa_desc.sample_count = impeller::SampleCount::kCount4;
    msaa_desc.format = format;
    msaa_desc.size = frame_size;
    msaa_desc.usage = impeller::TextureUsage::kRenderTarget;
    msaa_texture_ =
        impeller_context_->GetResourceAllocator()->CreateTexture(msaa_desc);
    if (!msaa_texture_) {
      FML_LOG(ERROR) << "Could not allocate the multisampled color texture.";
      return nullptr;
    }
    msaa_texture_->SetLabel("Onscreen MSAA");
    depth_stencil_texture_.reset();
    transients_size_ = frame_size;
    transients_format_ = format;
  }

  impeller::RenderTarget render_target;
  impeller::ColorAttachment color0;
  color0.texture = msaa_texture_;
  color0.resolve_texture = wrapped_onscreen;
  color0.load_action = impeller::LoadAction::kClear;
  color0.store_action = impeller::StoreAction::kMultisampleResolve;
  color0.clear_color = impeller::Color::BlackTransparent();
  render_target.SetColorAttachment(color0, 0u);
  render_target.SetupDepthStencilAttachments(
      *impeller_context_, *impeller_context_->GetResourceAllocator(),
      frame_size, /*msaa=*/true, "Onscreen",
      impeller::RenderTarget::kDefaultStencilAttachmentConfig,
      depth_stencil_texture_);
  if (!depth_stencil_texture_ && render_target.GetDepthAttachment()) {
    depth_stencil_texture_ = render_target.GetDepthAttachment()->texture;
  }

  auto cull_rect = impeller::Rect::MakeSize(frame_size);

  SurfaceFrame::EncodeCallback encode_callback =
      [aiks_context = aiks_context_, render_target, cull_rect](
          SurfaceFrame& surface_frame, DlCanvas* canvas) mutable -> bool {
    if (!aiks_context) {
      return false;
    }
    auto display_list = surface_frame.BuildDisplayList();
    if (!display_list) {
      FML_LOG(ERROR) << "Could not build display list for surface frame.";
      return false;
    }
    return impeller::RenderToTarget(aiks_context->GetContentContext(),  //
                                    render_target,                      //
                                    display_list,                       //
                                    cull_rect,                          //
                                    /*reset_host_buffer=*/true          //
    );
  };

  SurfaceFrame::SubmitCallback submit_callback =
      [texture, delegate = delegate_, impeller_context = impeller_context_,
       wrapped_onscreen](const SurfaceFrame&) -> bool {
    TRACE_EVENT0("flutter", "GPUSurfaceD3D12Impeller::PresentTexture");
    // The last pass leaves the texture in the common state. Anything that read
    // it afterwards (a readback) is put right here.
    if (wrapped_onscreen->GetState() != D3D12_RESOURCE_STATE_COMMON) {
      auto command_buffer = impeller_context->CreateCommandBuffer();
      if (!command_buffer) {
        return false;
      }
      auto& command_buffer_d3d12 =
          impeller::CommandBufferD3D12::Cast(*command_buffer);
      command_buffer_d3d12.Track(wrapped_onscreen);
      wrapped_onscreen->TransitionTo(command_buffer_d3d12.GetCommandList(),
                                     D3D12_RESOURCE_STATE_COMMON);
      if (!impeller_context->GetCommandQueue()->Submit({command_buffer}).ok()) {
        return false;
      }
    }
    if (!impeller_context->FlushCommandBuffers()) {
      return false;
    }
    return delegate->PresentTexture(texture);
  };

  return std::make_unique<SurfaceFrame>(
      nullptr,                                                   // surface
      SurfaceFrame::FramebufferInfo{.supports_readback = true},  // info
      encode_callback,                                           // encode
      submit_callback,                                           // submit
      size,                                                      // size
      nullptr,                                                   // context
      true  // display list fallback
  );
}

DlMatrix GPUSurfaceD3D12Impeller::GetRootTransformation() const {
  // This backend does not currently support root surface transformations.
  return {};
}

GrDirectContext* GPUSurfaceD3D12Impeller::GetContext() {
  // Impeller != Skia.
  return nullptr;
}

std::unique_ptr<GLContextResult>
GPUSurfaceD3D12Impeller::MakeRenderContextCurrent() {
  // This backend has no such concept.
  return std::make_unique<GLContextDefaultResult>(true);
}

bool GPUSurfaceD3D12Impeller::EnableRasterCache() const {
  return false;
}

std::shared_ptr<impeller::AiksContext> GPUSurfaceD3D12Impeller::GetAiksContext()
    const {
  return aiks_context_;
}

}  // namespace flutter
