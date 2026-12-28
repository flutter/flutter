// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/embedder_external_texture_resolver.h"

#include <memory>
#include <utility>

namespace flutter {

#ifdef SHELL_ENABLE_GL
void EmbedderExternalTextureResolver::SetGLCallback(
    EmbedderExternalTextureGL::ExternalTextureCallback gl_callback) {
  Reset();
  gl_callback_ = std::move(gl_callback);
}
#endif

#ifdef SHELL_ENABLE_METAL
void EmbedderExternalTextureResolver::SetMetalCallback(
    EmbedderExternalTextureMetal::ExternalTextureCallback metal_callback) {
  Reset();
  metal_callback_ = std::move(metal_callback);
}
#endif

#ifdef SHELL_ENABLE_VULKAN
void EmbedderExternalTextureResolver::SetVulkanCallback(
    EmbedderExternalTextureVulkan::ExternalTextureCallback vulkan_callback) {
  Reset();
  vulkan_callback_ = std::move(vulkan_callback);
}
#endif

void EmbedderExternalTextureResolver::Reset() {
#ifdef SHELL_ENABLE_GL
  gl_callback_ = nullptr;
#endif
#ifdef SHELL_ENABLE_METAL
  metal_callback_ = nullptr;
#endif
#ifdef SHELL_ENABLE_VULKAN
  vulkan_callback_ = nullptr;
#endif
}

std::unique_ptr<Texture>
EmbedderExternalTextureResolver::ResolveExternalTexture(int64_t texture_id) {
#ifdef SHELL_ENABLE_GL
  if (gl_callback_) {
    return std::make_unique<EmbedderExternalTextureGL>(texture_id,
                                                       gl_callback_);
  }
#endif

#ifdef SHELL_ENABLE_METAL
  if (metal_callback_) {
    return std::make_unique<EmbedderExternalTextureMetal>(texture_id,
                                                          metal_callback_);
  }
#endif

#ifdef SHELL_ENABLE_VULKAN
  if (vulkan_callback_) {
    return std::make_unique<EmbedderExternalTextureVulkan>(texture_id,
                                                           vulkan_callback_);
  }
#endif

  return nullptr;
}

bool EmbedderExternalTextureResolver::SupportsExternalTextures() {
#ifdef SHELL_ENABLE_GL
  if (gl_callback_) {
    return true;
  }
#endif

#ifdef SHELL_ENABLE_METAL
  if (metal_callback_) {
    return true;
  }
#endif

#ifdef SHELL_ENABLE_VULKAN
  if (vulkan_callback_) {
    return true;
  }
#endif

  return false;
}

}  // namespace flutter
