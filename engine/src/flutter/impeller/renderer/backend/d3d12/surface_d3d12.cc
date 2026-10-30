// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/surface_d3d12.h"

#include "impeller/renderer/backend/d3d12/swapchain_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"

namespace impeller {

std::unique_ptr<SurfaceD3D12> SurfaceD3D12::Create(
    std::shared_ptr<SwapchainD3D12> swapchain,
    const RenderTarget& target,
    std::shared_ptr<TextureD3D12> back_buffer) {
  if (!swapchain || !back_buffer) {
    return nullptr;
  }
  return std::unique_ptr<SurfaceD3D12>(
      new SurfaceD3D12(std::move(swapchain), target, std::move(back_buffer)));
}

SurfaceD3D12::SurfaceD3D12(std::shared_ptr<SwapchainD3D12> swapchain,
                           const RenderTarget& target,
                           std::shared_ptr<TextureD3D12> back_buffer)
    : Surface(target),
      swapchain_(std::move(swapchain)),
      back_buffer_(std::move(back_buffer)) {}

SurfaceD3D12::~SurfaceD3D12() = default;

bool SurfaceD3D12::Present() const {
  return swapchain_->Present(back_buffer_);
}

}  // namespace impeller
