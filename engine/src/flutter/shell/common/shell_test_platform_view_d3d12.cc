// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/common/shell_test_platform_view_d3d12.h"

#include <utility>

#include "flutter/fml/logging.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_impeller.h"
#include "impeller/entity/d3d12/entity_shaders_d3d12.h"
#include "impeller/entity/d3d12/modern_shaders_d3d12.h"

namespace flutter::testing {

namespace {

constexpr DXGI_FORMAT kOffscreenFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

std::vector<std::shared_ptr<fml::Mapping>> ShaderLibraryMappings() {
  return {
      std::make_shared<fml::NonOwnedMapping>(
          impeller_entity_shaders_d3d12_data,
          impeller_entity_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_shaders_d3d12_data,
          impeller_modern_shaders_d3d12_length),
  };
}

}  // namespace

std::unique_ptr<ShellTestPlatformView> ShellTestPlatformView::CreateD3D12(
    PlatformView::Delegate& delegate,
    const TaskRunners& task_runners,
    const std::shared_ptr<ShellTestVsyncClock>& vsync_clock,
    const CreateVsyncWaiter& create_vsync_waiter,
    const std::shared_ptr<ShellTestExternalViewEmbedder>&
        shell_test_external_view_embedder,
    const std::shared_ptr<const fml::SyncSwitch>& is_gpu_disabled_sync_switch) {
  return std::make_unique<ShellTestPlatformViewD3D12>(
      delegate, task_runners, vsync_clock, create_vsync_waiter,
      shell_test_external_view_embedder);
}

ShellTestPlatformViewD3D12::ShellTestPlatformViewD3D12(
    PlatformView::Delegate& delegate,
    const TaskRunners& task_runners,
    std::shared_ptr<ShellTestVsyncClock> vsync_clock,
    CreateVsyncWaiter create_vsync_waiter,
    std::shared_ptr<ShellTestExternalViewEmbedder>
        shell_test_external_view_embedder)
    : ShellTestPlatformView(delegate, task_runners),
      create_vsync_waiter_(std::move(create_vsync_waiter)),
      vsync_clock_(std::move(vsync_clock)),
      shell_test_external_view_embedder_(
          std::move(shell_test_external_view_embedder)) {
  impeller::ContextD3D12::Settings settings;
  settings.shader_libraries_data = ShaderLibraryMappings();
  settings.use_warp = true;
  impeller_context_ = impeller::ContextD3D12::Create(std::move(settings));
  if (!impeller_context_) {
    FML_LOG(ERROR) << "Could not create the Direct3D 12 context for the "
                      "shell test platform view.";
  }
}

ShellTestPlatformViewD3D12::~ShellTestPlatformViewD3D12() = default;

std::unique_ptr<VsyncWaiter> ShellTestPlatformViewD3D12::CreateVSyncWaiter() {
  return create_vsync_waiter_();
}

void ShellTestPlatformViewD3D12::SimulateVSync() {
  vsync_clock_->SimulateVSync();
}

std::shared_ptr<ExternalViewEmbedder>
ShellTestPlatformViewD3D12::CreateExternalViewEmbedder() {
  return shell_test_external_view_embedder_;
}

std::unique_ptr<Surface> ShellTestPlatformViewD3D12::CreateRenderingSurface() {
  return std::make_unique<GPUSurfaceD3D12Impeller>(this, impeller_context_);
}

std::shared_ptr<impeller::Context>
ShellTestPlatformViewD3D12::GetImpellerContext() const {
  return impeller_context_;
}

FlutterD3D12Texture ShellTestPlatformViewD3D12::AcquireTexture(
    const DlISize& size) {
  if (!offscreen_ || offscreen_size_ != size) {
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
    offscreen_.Reset();
    if (FAILED(impeller_context_->GetDevice()->CreateCommittedResource(
            &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON,
            nullptr, IID_PPV_ARGS(&offscreen_)))) {
      FML_LOG(ERROR) << "Could not create the offscreen texture.";
      return FlutterD3D12Texture{.struct_size = sizeof(FlutterD3D12Texture)};
    }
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

bool ShellTestPlatformViewD3D12::PresentTexture(
    const FlutterD3D12Texture& texture) {
  return true;
}

}  // namespace flutter::testing
