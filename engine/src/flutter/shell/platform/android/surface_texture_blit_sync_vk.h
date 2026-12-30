// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_BLIT_SYNC_VK_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_BLIT_SYNC_VK_H_

#include <memory>

#include "flutter/fml/unique_fd.h"
#include "flutter/impeller/renderer/backend/vulkan/context_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/shared_object_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/texture_source_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/vk.h"

// Helpers used by `SurfaceTextureExternalTextureVKImpeller` to order its OpenGL
// blit with the Vulkan commands that use the same texture.

namespace flutter {

enum class LayoutUpdateMode {
  /// Block until the layout transition completes on the GPU.
  kSync,
  /// Return as soon as the layout transition is submitted.
  kAsync,
};

//------------------------------------------------------------------------------
/// @brief      Imports a sync file descriptor as a Vulkan semaphore.
///
/// @param[in]      context  The context to create the semaphore with.
/// @param[in,out]  fd       The sync file descriptor. On success, the semaphore
///                          takes ownership of it. On failure, it is left
///                          untouched and is still owned by the caller.
///
/// @return     The semaphore, or null if `fd` is invalid or can't be imported.
///
impeller::SharedHandleVK<impeller::vk::Semaphore> ImportSyncFD(
    const impeller::ContextVK& context,
    fml::UniqueFD& fd);

//------------------------------------------------------------------------------
/// @brief      Blocks until a sync file descriptor signals. Used as a fallback
///             when the descriptor cannot be imported into Vulkan.
///
/// @param[in]  fd  The sync file descriptor.
///
/// @return     True if the descriptor signaled or there is nothing to wait for,
///             false if the wait failed or timed out.
///
bool WaitForSyncFD(const fml::UniqueFD& fd);

//------------------------------------------------------------------------------
/// @brief      Submits a command buffer that transitions the layout of a
///             texture.
///
///             The texture and the wait semaphore are kept alive until the
///             transition completes.
///
/// @param[in]  context         The context to submit the transition with.
/// @param[in]  texture         The texture. If null, this is a no-op.
/// @param[in]  layout          The new layout.
/// @param[in]  mode            Whether to wait for the transition to complete.
/// @param[in]  wait_semaphore  If not null, a semaphore that the transition
///                             waits on.
///
/// @return     True if the transition was submitted and, for
///             `LayoutUpdateMode::kSync`, completed.
///
bool SetTextureLayout(
    const impeller::ContextVK& context,
    const std::shared_ptr<const impeller::TextureSourceVK>& texture,
    impeller::vk::ImageLayout layout,
    LayoutUpdateMode mode,
    const impeller::SharedHandleVK<impeller::vk::Semaphore>& wait_semaphore =
        nullptr);

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_TEXTURE_BLIT_SYNC_VK_H_
