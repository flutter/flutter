// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/playground/backend/d3d11/playground_impl_d3d11.h"

#include "flutter/fml/logging.h"
#include "flutter/fml/mapping.h"
#include "impeller/entity/d3d11/entity_shaders_d3d11.h"
#include "impeller/entity/d3d11/modern_shaders_d3d11.h"
#include "impeller/fixtures/d3d11/fixtures_shaders_d3d11.h"
#include "impeller/playground/imgui/d3d11/imgui_shaders_d3d11.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"

#define GLFW_INCLUDE_NONE
#include "third_party/glfw/include/GLFW/glfw3.h"

namespace impeller {

static std::vector<std::shared_ptr<fml::Mapping>>
ShaderLibraryMappingsForPlayground() {
  // The framebuffer blend and modern fixture shaders require framebuffer
  // fetch, which D3D11 doesn't support, so they have no D3D11 variants.
  return {
      std::make_shared<fml::NonOwnedMapping>(
          impeller_entity_shaders_d3d11_data,
          impeller_entity_shaders_d3d11_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_shaders_d3d11_data,
          impeller_modern_shaders_d3d11_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_fixtures_shaders_d3d11_data,
          impeller_fixtures_shaders_d3d11_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_imgui_shaders_d3d11_data,
          impeller_imgui_shaders_d3d11_length),
  };
}

void PlaygroundImplD3D11::DestroyWindowHandle(WindowHandle handle) {
  if (!handle) {
    return;
  }
  ::glfwDestroyWindow(reinterpret_cast<GLFWwindow*>(handle));
}

PlaygroundImplD3D11::PlaygroundImplD3D11(const PlaygroundSwitches& switches)
    : PlaygroundImpl(switches), handle_(nullptr, &DestroyWindowHandle) {
  ::glfwDefaultWindowHints();
  ::glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
  ::glfwWindowHint(GLFW_VISIBLE, GLFW_FALSE);

  GLFWwindow* window = ::glfwCreateWindow(1, 1, "Test", nullptr, nullptr);
  if (!window) {
    FML_LOG(ERROR) << "Unable to create a GLFW window.";
    return;
  }
  handle_.reset(window);

  std::shared_ptr<ContextD3D11> context = ContextD3D11::Create(
      switches_.flags, ShaderLibraryMappingsForPlayground());
  if (!context || !context->IsValid()) {
    FML_LOG(ERROR) << "Could not create the D3D11 context.";
    return;
  }
  context_ = std::move(context);
}

PlaygroundImplD3D11::~PlaygroundImplD3D11() = default;

// |PlaygroundImpl|
std::shared_ptr<Context> PlaygroundImplD3D11::GetContext() const {
  return context_;
}

// |PlaygroundImpl|
PlaygroundImpl::WindowHandle PlaygroundImplD3D11::GetWindowHandle() const {
  return handle_.get();
}

// |PlaygroundImpl|
std::unique_ptr<Surface> PlaygroundImplD3D11::AcquireSurfaceFrame(
    std::shared_ptr<Context> context) {
  // TODO(gaaclarke): Present to the window with a DXGI swapchain.
  FML_CHECK(false) << "The D3D11 playground can't present to a window yet.";
  return nullptr;
}

// |PlaygroundImpl|
absl::Status PlaygroundImplD3D11::SetCapabilities(
    const std::shared_ptr<Capabilities>& capabilities) {
  return absl::Status(
      absl::StatusCode::kUnimplemented,
      "PlaygroundImplD3D11 doesn't support setting the capabilities.");
}

// |PlaygroundImpl|
RuntimeStageBackend PlaygroundImplD3D11::GetRuntimeStageBackend() const {
  FML_CHECK(context_);
  return context_->GetRuntimeStageBackend();
}

}  // namespace impeller
