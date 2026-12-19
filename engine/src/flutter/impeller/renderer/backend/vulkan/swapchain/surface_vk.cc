// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/swapchain/surface_vk.h"

#include "impeller/renderer/backend/vulkan/wrapped_render_target_vk.h"
#include "impeller/renderer/surface.h"

namespace impeller {

std::unique_ptr<SurfaceVK> SurfaceVK::WrapSwapchainImage(
    const std::shared_ptr<SwapchainTransientsVK>& transients,
    const std::shared_ptr<TextureSourceVK>& swapchain_image,
    SwapCallback swap_callback,
    GPUTracerVK::FrameScope frame_scope) {
  if (!swap_callback) {
    return nullptr;
  }
  auto render_target =
      WrapRenderTargetVK(transients, swapchain_image, "Onscreen");
  if (!render_target.has_value()) {
    return nullptr;
  }

  // The constructor is private. So make_unique may not be used.
  return std::unique_ptr<SurfaceVK>(new SurfaceVK(
      render_target.value(), std::move(swap_callback), std::move(frame_scope)));
}

SurfaceVK::SurfaceVK(const RenderTarget& target,
                     SwapCallback swap_callback,
                     GPUTracerVK::FrameScope frame_scope)
    : Surface(target),
      swap_callback_(std::move(swap_callback)),
      frame_scope_(std::move(frame_scope)) {}

SurfaceVK::~SurfaceVK() = default;

bool SurfaceVK::Present() const {
  bool result = swap_callback_ ? swap_callback_() : false;
  frame_scope_.End();
  return result;
}

}  // namespace impeller
