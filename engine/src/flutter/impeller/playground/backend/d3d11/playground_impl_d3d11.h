// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D11_PLAYGROUND_IMPL_D3D11_H_
#define FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D11_PLAYGROUND_IMPL_D3D11_H_

#include <memory>

#include "impeller/playground/playground_impl.h"

struct GLFWwindow;

namespace impeller {

class ContextD3D11;

/// A playground backed by the Direct3D 11 backend. The window is a GLFW window
/// without a client API; its HWND is used to present through a DXGI swapchain.
class PlaygroundImplD3D11 final : public PlaygroundImpl {
 public:
  explicit PlaygroundImplD3D11(const PlaygroundSwitches& switches);

  ~PlaygroundImplD3D11() override;

  // |PlaygroundImpl|
  absl::Status SetCapabilities(
      const std::shared_ptr<Capabilities>& capabilities) override;

 private:
  struct Swapchain;

  static void DestroyWindowHandle(WindowHandle handle);
  using UniqueHandle =
      std::unique_ptr<GLFWwindow, decltype(&DestroyWindowHandle)>;
  UniqueHandle handle_;
  std::shared_ptr<ContextD3D11> context_;
  std::unique_ptr<Swapchain> swapchain_;

  // |PlaygroundImpl|
  std::shared_ptr<Context> GetContext() const override;

  // |PlaygroundImpl|
  WindowHandle GetWindowHandle() const override;

  // |PlaygroundImpl|
  std::unique_ptr<Surface> AcquireSurfaceFrame(
      std::shared_ptr<Context> context) override;

  // |PlaygroundImpl|
  RuntimeStageBackend GetRuntimeStageBackend() const override;

  PlaygroundImplD3D11(const PlaygroundImplD3D11&) = delete;

  PlaygroundImplD3D11& operator=(const PlaygroundImplD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_PLAYGROUND_BACKEND_D3D11_PLAYGROUND_IMPL_D3D11_H_
