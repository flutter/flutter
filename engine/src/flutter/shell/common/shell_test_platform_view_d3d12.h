// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_COMMON_SHELL_TEST_PLATFORM_VIEW_D3D12_H_
#define FLUTTER_SHELL_COMMON_SHELL_TEST_PLATFORM_VIEW_D3D12_H_

#include "flutter/shell/common/shell_test_external_view_embedder.h"
#include "flutter/shell/common/shell_test_platform_view.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_delegate.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"

namespace flutter::testing {

/// Renders into an offscreen texture on the software adapter. Impeller only.
class ShellTestPlatformViewD3D12 final : public ShellTestPlatformView,
                                         public GPUSurfaceD3D12Delegate {
 public:
  ShellTestPlatformViewD3D12(PlatformView::Delegate& delegate,
                             const TaskRunners& task_runners,
                             std::shared_ptr<ShellTestVsyncClock> vsync_clock,
                             CreateVsyncWaiter create_vsync_waiter,
                             std::shared_ptr<ShellTestExternalViewEmbedder>
                                 shell_test_external_view_embedder);

  // |ShellTestPlatformView|
  ~ShellTestPlatformViewD3D12() override;

  // |ShellTestPlatformView|
  void SimulateVSync() override;

 private:
  std::shared_ptr<impeller::ContextD3D12> impeller_context_;
  impeller::ComPtr<ID3D12Resource> offscreen_;
  DlISize offscreen_size_;
  const CreateVsyncWaiter create_vsync_waiter_;
  const std::shared_ptr<ShellTestVsyncClock> vsync_clock_;
  const std::shared_ptr<ShellTestExternalViewEmbedder>
      shell_test_external_view_embedder_;

  // |PlatformView|
  std::unique_ptr<VsyncWaiter> CreateVSyncWaiter() override;

  // |PlatformView|
  std::shared_ptr<ExternalViewEmbedder> CreateExternalViewEmbedder() override;

  // |PlatformView|
  std::unique_ptr<Surface> CreateRenderingSurface() override;

  // |PlatformView|
  std::shared_ptr<impeller::Context> GetImpellerContext() const override;

  // |GPUSurfaceD3D12Delegate|
  FlutterD3D12Texture AcquireTexture(const DlISize& size) override;

  // |GPUSurfaceD3D12Delegate|
  bool PresentTexture(const FlutterD3D12Texture& texture) override;

  FML_DISALLOW_COPY_AND_ASSIGN(ShellTestPlatformViewD3D12);
};

}  // namespace flutter::testing

#endif  // FLUTTER_SHELL_COMMON_SHELL_TEST_PLATFORM_VIEW_D3D12_H_
