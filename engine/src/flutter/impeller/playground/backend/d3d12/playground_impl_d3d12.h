// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D12_PLAYGROUND_IMPL_D3D12_H_
#define FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D12_PLAYGROUND_IMPL_D3D12_H_

#include <memory>

#include "impeller/playground/playground_impl.h"

namespace impeller {

class ContextD3D12;
class SwapchainD3D12;

class PlaygroundImplD3D12 final : public PlaygroundImpl {
 public:
  /// Whether a device can be created, on hardware or on WARP.
  static bool IsAvailable(bool use_warp);

  explicit PlaygroundImplD3D12(const PlaygroundSwitches& switches);

  ~PlaygroundImplD3D12();

  // |PlaygroundImpl|
  absl::Status SetCapabilities(
      const std::shared_ptr<Capabilities>& capabilities) override;

  // |PlaygroundImpl|
  RuntimeStageBackend GetRuntimeStageBackend() const override;

 private:
  static void DestroyWindowHandle(WindowHandle handle);
  using UniqueHandle = std::unique_ptr<void, decltype(&DestroyWindowHandle)>;

  UniqueHandle handle_;
  std::shared_ptr<ContextD3D12> context_;
  std::shared_ptr<SwapchainD3D12> swapchain_;

  // |PlaygroundImpl|
  std::shared_ptr<Context> GetContext() const override;

  // |PlaygroundImpl|
  WindowHandle GetWindowHandle() const override;

  // |PlaygroundImpl|
  std::unique_ptr<Surface> AcquireSurfaceFrame(
      std::shared_ptr<Context> context) override;

  PlaygroundImplD3D12(const PlaygroundImplD3D12&) = delete;
  PlaygroundImplD3D12& operator=(const PlaygroundImplD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D12_PLAYGROUND_IMPL_D3D12_H_
