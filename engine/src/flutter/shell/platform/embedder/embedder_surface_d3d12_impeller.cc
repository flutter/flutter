// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/embedder_surface_d3d12_impeller.h"

#include <utility>

#include "flutter/fml/file.h"
#include "flutter/fml/logging.h"
#include "flutter/impeller/entity/d3d12/entity_shaders_d3d12.h"
#include "flutter/impeller/entity/d3d12/modern_shaders_d3d12.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_impeller.h"
#include "third_party/skia/include/gpu/ganesh/GrDirectContext.h"

namespace flutter {

EmbedderSurfaceD3D12Impeller::EmbedderSurfaceD3D12Impeller(
    FlutterD3D12DeviceHandle device,
    FlutterD3D12CommandQueueHandle command_queue,
    D3D12DispatchTable dispatch_table,
    const char* shader_cache_path,
    std::shared_ptr<EmbedderExternalViewEmbedder> external_view_embedder,
    impeller::Flags impeller_flags)
    : dispatch_table_(std::move(dispatch_table)),
      external_view_embedder_(std::move(external_view_embedder)) {
  if (!device || !command_queue || !dispatch_table_.get_next_texture ||
      !dispatch_table_.present_texture) {
    return;
  }

  std::vector<std::shared_ptr<fml::Mapping>> shader_mappings = {
      std::make_shared<fml::NonOwnedMapping>(
          impeller_entity_shaders_d3d12_data,
          impeller_entity_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_shaders_d3d12_data,
          impeller_modern_shaders_d3d12_length),
  };

  impeller::ContextD3D12::Settings settings;
  settings.shader_libraries_data = std::move(shader_mappings);
  settings.flags = impeller_flags;
  settings.device = static_cast<ID3D12Device*>(device);
  settings.command_queue = static_cast<ID3D12CommandQueue*>(command_queue);
  if (shader_cache_path && shader_cache_path[0] != '\0') {
    settings.cache_directory =
        fml::OpenDirectory(shader_cache_path, /*create_if_necessary=*/true,
                           fml::FilePermission::kReadWrite);
    if (!settings.cache_directory.is_valid()) {
      FML_LOG(WARNING) << "Could not open the shader cache directory "
                       << shader_cache_path << ". Shaders will not be cached.";
    }
  }
  // TODO(d3d12): plumb a switch that turns the debug layer on for an embedder
  // supplied device, the way --enable-vulkan-validation does for Vulkan.

  context_ = impeller::ContextD3D12::Create(std::move(settings));
  if (!context_) {
    FML_LOG(ERROR) << "Failed to initialize the Direct3D 12 context.";
    return;
  }

  FML_LOG(IMPORTANT) << "Using the Impeller rendering backend (Direct3D 12).";

  valid_ = true;
}

EmbedderSurfaceD3D12Impeller::~EmbedderSurfaceD3D12Impeller() = default;

std::shared_ptr<impeller::Context>
EmbedderSurfaceD3D12Impeller::CreateImpellerContext() const {
  return context_;
}

FlutterD3D12Texture EmbedderSurfaceD3D12Impeller::AcquireTexture(
    const DlISize& size) {
  return dispatch_table_.get_next_texture(size);
}

bool EmbedderSurfaceD3D12Impeller::PresentTexture(
    const FlutterD3D12Texture& texture) {
  return dispatch_table_.present_texture(texture);
}

bool EmbedderSurfaceD3D12Impeller::IsValid() const {
  return valid_;
}

std::unique_ptr<Surface> EmbedderSurfaceD3D12Impeller::CreateGPUSurface() {
  // The compositor presents when one is supplied; see GPUSurfaceD3D12Impeller.
  const bool render_to_surface = !external_view_embedder_;
  return std::make_unique<GPUSurfaceD3D12Impeller>(this, context_,
                                                   render_to_surface);
}

sk_sp<GrDirectContext> EmbedderSurfaceD3D12Impeller::CreateResourceContext()
    const {
  return nullptr;
}

}  // namespace flutter
