// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_WRAPPED_RENDER_TARGET_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_WRAPPED_RENDER_TARGET_VK_H_

#include <memory>
#include <optional>
#include <string_view>

#include "impeller/core/texture.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/swapchain_transients_vk.h"
#include "impeller/renderer/backend/vulkan/texture_source_vk.h"
#include "impeller/renderer/backend/vulkan/vk.h"
#include "impeller/renderer/context.h"
#include "impeller/renderer/render_target.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      Builds a render target that draws into `image`, an image
///             Impeller did not allocate, such as a swapchain image or an
///             embedder backing store.
///
///             `transients` supplies the MSAA color and depth-stencil
///             attachments; with MSAA on, color resolves into `image`.
///
///             The render passes leave `image` in `VK_IMAGE_LAYOUT_GENERAL`.
///             A caller that needs it in another layout afterwards moves it
///             with `TransitionWrappedImageVK` once rendering is done.
///
/// @param[in]  label  Labels the attachments: the depth-stencil texture gets
///                    it as is and `image` gets "Impeller<label>Resolve".
///
/// @return     The render target, or nullopt if `transients` or `image` is
///             null, the context is gone, or the MSAA attachment could not be
///             allocated.
///
std::optional<RenderTarget> WrapRenderTargetVK(
    const std::shared_ptr<SwapchainTransientsVK>& transients,
    const std::shared_ptr<TextureSourceVK>& image,
    std::string_view label);

//------------------------------------------------------------------------------
/// @brief      As above, with the transients for `image`'s size and format
///             taken from `context`'s shared cache
///             (`ContextVK::GetSwapchainTransients`).
///
/// @return     The render target, or nullopt if `image` is null, the cache
///             has no transients to give (an empty size, or a context that
///             has been shut down), or the render target could not be built.
///
std::optional<RenderTarget> WrapRenderTargetVK(
    const ContextVK& context,
    const std::shared_ptr<TextureSourceVK>& image,
    std::string_view label,
    bool enable_msaa = true);

//------------------------------------------------------------------------------
/// @brief      Records and submits a barrier that moves `texture` from the
///             layout Impeller last left it in to `layout`, after all color
///             attachment writes submitted before it.
///
///             Submit this after the last command buffer that renders into
///             `texture`. Callers must have already flushed any batched
///             command buffers on `context` that render into `texture`, since
///             this helper submits directly to the command queue. Anything the
///             caller does with the image afterwards must still synchronize
///             with this submission.
///
/// @return     Whether the barrier was submitted. A texture already in
///             `layout` needs none and returns true.
///
bool TransitionWrappedImageVK(const Context& context,
                              const std::shared_ptr<Texture>& texture,
                              vk::ImageLayout layout);

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_WRAPPED_RENDER_TARGET_VK_H_
