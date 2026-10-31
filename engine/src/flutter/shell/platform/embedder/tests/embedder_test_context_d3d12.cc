// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/tests/embedder_test_context_d3d12.h"

#include <utility>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/embedder/tests/embedder_test_compositor_d3d12.h"

namespace flutter::testing {

EmbedderTestContextD3D12::EmbedderTestContextD3D12(std::string assets_path)
    : EmbedderTestContext(std::move(assets_path)) {
  d3d12_context_ = fml::MakeRefCounted<TestD3D12Context>();
  FML_CHECK(d3d12_context_->IsValid());
  renderer_config_.type = FlutterRendererType::kDirect3D12;
  renderer_config_.d3d12 = {
      .struct_size = sizeof(FlutterD3D12RendererConfig),
      .device = d3d12_context_->GetDevice(),
      .command_queue = d3d12_context_->GetCommandQueue(),
      .get_next_texture_callback =
          [](void* context,
             const FlutterFrameInfo* frame_info) -> FlutterD3D12Texture {
        return reinterpret_cast<EmbedderTestContextD3D12*>(context)
            ->GetNextTexture({static_cast<int>(frame_info->size.width),
                              static_cast<int>(frame_info->size.height)});
      },
      .present_texture_callback =
          [](void* context, const FlutterD3D12Texture* texture) -> bool {
        return reinterpret_cast<EmbedderTestContextD3D12*>(context)
            ->PresentTexture(*texture);
      },
  };
}

EmbedderTestContextD3D12::~EmbedderTestContextD3D12() {}

EmbedderTestContextType EmbedderTestContextD3D12::GetContextType() const {
  return EmbedderTestContextType::kD3D12Context;
}

size_t EmbedderTestContextD3D12::GetSurfacePresentCount() const {
  return present_count_;
}

FlutterD3D12Texture EmbedderTestContextD3D12::GetNextTexture(
    const DlISize& size) {
  FML_CHECK(surface_) << "Set up the surface before rendering.";
  return FlutterD3D12Texture{
      .struct_size = sizeof(FlutterD3D12Texture),
      .texture_id = 0,
      .resource = surface_->GetTexture(),
      .format = static_cast<uint32_t>(surface_->GetFormat()),
      .user_data = nullptr,
      .destruction_callback = nullptr,
  };
}

bool EmbedderTestContextD3D12::PresentTexture(
    const FlutterD3D12Texture& texture) {
  FireRootSurfacePresentCallbackIfPresent(
      [&]() { return surface_->GetSurfaceSnapshot(); });
  present_callback_mock_.Call();
  present_count_++;
  return true;
}

void EmbedderTestContextD3D12::SetSurface(DlISize surface_size) {
  FML_CHECK(surface_size_.IsEmpty());
  surface_size_ = surface_size;
  surface_ = TestD3D12Surface::Create(d3d12_context_, surface_size_);
  FML_CHECK(surface_);
}

void EmbedderTestContextD3D12::SetupCompositor() {
  FML_CHECK(!compositor_) << "Already set up a compositor in this context.";
  FML_CHECK(surface_) << "Set up the surface before setting up a compositor.";
  compositor_ = std::make_unique<EmbedderTestCompositorD3D12>(surface_size_,
                                                              d3d12_context_);
}

}  // namespace flutter::testing
