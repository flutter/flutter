// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include "flutter/shell/testing/tester_context_d3d12_factory.h"

#include <vector>

#include "flutter/fml/mapping.h"
#include "flutter/fml/paths.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_delegate.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_impeller.h"
#include "impeller/base/validation.h"
#include "impeller/entity/d3d12/entity_shaders_d3d12.h"
#include "impeller/entity/d3d12/modern_shaders_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/d3d12/compute_shaders_d3d12.h"

namespace flutter {

namespace {

std::vector<std::shared_ptr<fml::Mapping>> ShaderLibraryMappings() {
  return {
      std::make_shared<fml::NonOwnedMapping>(
          impeller_entity_shaders_d3d12_data,
          impeller_entity_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_shaders_d3d12_data,
          impeller_modern_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_compute_shaders_d3d12_data,
          impeller_compute_shaders_d3d12_length),
  };
}

constexpr DXGI_FORMAT kOffscreenFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

/// Renders every frame into one offscreen texture that is never shown, the
/// way the Vulkan tester renders into a headless swapchain.
class TesterContextD3D12 : public TesterContext,
                           public GPUSurfaceD3D12Delegate {
 public:
  TesterContextD3D12() = default;

  ~TesterContextD3D12() override {
    if (context_) {
      context_->Shutdown();
    }
  }

  bool Initialize(bool enable_validation) {
    impeller::ContextD3D12::Settings settings;
    settings.shader_libraries_data = ShaderLibraryMappings();
    settings.cache_directory = fml::paths::GetCachesDirectory();
    settings.use_warp = true;
    settings.enable_validation = enable_validation;
    context_ = impeller::ContextD3D12::Create(std::move(settings));
    if (!context_ || !context_->IsValid()) {
      VALIDATION_LOG << "Could not create the Direct3D 12 context.";
      return false;
    }
    return true;
  }

  // |TesterContext|
  std::shared_ptr<impeller::Context> GetImpellerContext() const override {
    return context_;
  }

  // |TesterContext|
  std::unique_ptr<Surface> CreateRenderingSurface() override {
    FML_DCHECK(context_);
    auto surface = std::make_unique<GPUSurfaceD3D12Impeller>(this, context_);
    FML_DCHECK(surface->IsValid());
    return surface;
  }

  // |GPUSurfaceD3D12Delegate|
  FlutterD3D12Texture AcquireTexture(const DlISize& size) override {
    if (!offscreen_ || offscreen_size_ != size) {
      // The texture handed out last frame stays alive through the reference
      // the engine holds until that frame completes.
      offscreen_ = CreateOffscreenTexture(size);
      offscreen_size_ = size;
    }
    return FlutterD3D12Texture{
        .struct_size = sizeof(FlutterD3D12Texture),
        .texture_id = 0,
        .resource = offscreen_.Get(),
        .format = kOffscreenFormat,
        .user_data = nullptr,
        .destruction_callback = nullptr,
    };
  }

  // |GPUSurfaceD3D12Delegate|
  bool PresentTexture(const FlutterD3D12Texture& texture) override {
    return true;
  }

 private:
  std::shared_ptr<impeller::ContextD3D12> context_;
  impeller::ComPtr<ID3D12Resource> offscreen_;
  DlISize offscreen_size_;

  impeller::ComPtr<ID3D12Resource> CreateOffscreenTexture(const DlISize& size) {
    D3D12_HEAP_PROPERTIES heap = {};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC desc = {};
    desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    desc.Width = static_cast<UINT64>(size.width);
    desc.Height = static_cast<UINT>(size.height);
    desc.DepthOrArraySize = 1u;
    desc.MipLevels = 1u;
    desc.Format = kOffscreenFormat;
    desc.SampleDesc.Count = 1u;
    desc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    impeller::ComPtr<ID3D12Resource> texture;
    if (FAILED(context_->GetDevice()->CreateCommittedResource(
            &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON,
            nullptr, IID_PPV_ARGS(&texture)))) {
      VALIDATION_LOG << "Could not create the tester offscreen texture.";
      return nullptr;
    }
    texture->SetName(L"Tester Offscreen");
    return texture;
  }
};

}  // namespace

std::unique_ptr<TesterContext> TesterContextD3D12Factory::Create(
    bool enable_validation) {
  auto context = std::make_unique<TesterContextD3D12>();
  if (!context->Initialize(enable_validation)) {
    return nullptr;
  }
  return context;
}

}  // namespace flutter
