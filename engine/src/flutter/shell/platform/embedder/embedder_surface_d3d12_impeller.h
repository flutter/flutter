// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_SURFACE_D3D12_IMPELLER_H_
#define FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_SURFACE_D3D12_IMPELLER_H_

#include <functional>
#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_delegate.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/embedder/embedder_external_view_embedder.h"
#include "flutter/shell/platform/embedder/embedder_surface.h"
#include "impeller/base/flags.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"

namespace flutter {

class EmbedderSurfaceD3D12Impeller final : public EmbedderSurface,
                                           public GPUSurfaceD3D12Delegate {
 public:
  struct D3D12DispatchTable {
    std::function<FlutterD3D12Texture(const DlISize& frame_size)>
        get_next_texture;  // required
    std::function<bool(const FlutterD3D12Texture& texture)>
        present_texture;  // required
  };

  EmbedderSurfaceD3D12Impeller(
      FlutterD3D12DeviceHandle device,
      FlutterD3D12CommandQueueHandle command_queue,
      D3D12DispatchTable dispatch_table,
      const char* shader_cache_path,
      std::shared_ptr<EmbedderExternalViewEmbedder> external_view_embedder,
      impeller::Flags impeller_flags = {});

  ~EmbedderSurfaceD3D12Impeller() override;

  // |GPUSurfaceD3D12Delegate|
  FlutterD3D12Texture AcquireTexture(const DlISize& size) override;

  // |GPUSurfaceD3D12Delegate|
  bool PresentTexture(const FlutterD3D12Texture& texture) override;

  // |EmbedderSurface|
  std::shared_ptr<impeller::Context> CreateImpellerContext() const override;

 private:
  bool valid_ = false;
  D3D12DispatchTable dispatch_table_;
  std::shared_ptr<EmbedderExternalViewEmbedder> external_view_embedder_;
  std::shared_ptr<impeller::ContextD3D12> context_;

  // |EmbedderSurface|
  bool IsValid() const override;

  // |EmbedderSurface|
  std::unique_ptr<Surface> CreateGPUSurface() override;

  // |EmbedderSurface|
  sk_sp<GrDirectContext> CreateResourceContext() const override;

  FML_DISALLOW_COPY_AND_ASSIGN(EmbedderSurfaceD3D12Impeller);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_SURFACE_D3D12_IMPELLER_H_
