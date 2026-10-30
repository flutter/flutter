// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/playground/backend/d3d12/playground_impl_d3d12.h"

#define GLFW_INCLUDE_NONE
#include "third_party/glfw/include/GLFW/glfw3.h"
#define GLFW_EXPOSE_NATIVE_WIN32
#include "third_party/glfw/include/GLFW/glfw3native.h"

#include "flutter/fml/logging.h"
#include "flutter/fml/mapping.h"
#include "flutter/fml/paths.h"
#include "impeller/entity/d3d12/entity_shaders_d3d12.h"
#include "impeller/entity/d3d12/modern_shaders_d3d12.h"
#include "impeller/fixtures/d3d12/fixtures_shaders_d3d12.h"
#include "impeller/fixtures/d3d12/modern_fixtures_shaders_d3d12.h"
#include "impeller/playground/imgui/d3d12/imgui_shaders_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/swapchain_d3d12.h"
#include "impeller/renderer/d3d12/compute_shaders_d3d12.h"

namespace impeller {

static std::vector<std::shared_ptr<fml::Mapping>>
ShaderLibraryMappingsForPlayground() {
  return {
      std::make_shared<fml::NonOwnedMapping>(
          impeller_entity_shaders_d3d12_data,
          impeller_entity_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_shaders_d3d12_data,
          impeller_modern_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_fixtures_shaders_d3d12_data,
          impeller_fixtures_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_modern_fixtures_shaders_d3d12_data,
          impeller_modern_fixtures_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_imgui_shaders_d3d12_data,
          impeller_imgui_shaders_d3d12_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_compute_shaders_d3d12_data,
          impeller_compute_shaders_d3d12_length),
  };
}

bool PlaygroundImplD3D12::IsAvailable(bool use_warp) {
  return ContextD3D12::IsAvailable(use_warp);
}

void PlaygroundImplD3D12::DestroyWindowHandle(WindowHandle handle) {
  if (!handle) {
    return;
  }
  ::glfwDestroyWindow(reinterpret_cast<GLFWwindow*>(handle));
}

PlaygroundImplD3D12::PlaygroundImplD3D12(const PlaygroundSwitches& switches)
    : PlaygroundImpl(switches), handle_(nullptr, &DestroyWindowHandle) {
  ::glfwDefaultWindowHints();
  ::glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
  ::glfwWindowHint(GLFW_VISIBLE, GLFW_FALSE);
  auto window = ::glfwCreateWindow(1, 1, "Test", nullptr, nullptr);
  if (!window) {
    VALIDATION_LOG << "Unable to create glfw window";
    return;
  }
  handle_.reset(window);

  ContextD3D12::Settings settings;
  settings.shader_libraries_data = ShaderLibraryMappingsForPlayground();
  settings.cache_directory = fml::paths::GetCachesDirectory();
  settings.use_warp = switches_.use_warp;
  settings.enable_validation = switches_.enable_d3d12_validation;
  settings.flags = switches_.flags;
  auto context = ContextD3D12::Create(std::move(settings));
  if (!context || !context->IsValid()) {
    VALIDATION_LOG << "Could not create D3D12 context in the playground.";
    return;
  }

  int width = 0;
  int height = 0;
  ::glfwGetFramebufferSize(window, &width, &height);
  auto swapchain = SwapchainD3D12::Create(context, ::glfwGetWin32Window(window),
                                          ISize{width, height});
  if (!swapchain) {
    VALIDATION_LOG << "Could not create a swapchain for the playground.";
    return;
  }
  context_ = std::move(context);
  swapchain_ = std::move(swapchain);
}

PlaygroundImplD3D12::~PlaygroundImplD3D12() {
  swapchain_.reset();
  if (context_) {
    context_->Shutdown();
  }
}

std::shared_ptr<Context> PlaygroundImplD3D12::GetContext() const {
  return context_;
}

PlaygroundImpl::WindowHandle PlaygroundImplD3D12::GetWindowHandle() const {
  return handle_.get();
}

std::unique_ptr<Surface> PlaygroundImplD3D12::AcquireSurfaceFrame(
    std::shared_ptr<Context> context) {
  if (!swapchain_) {
    return nullptr;
  }
  int width = 0;
  int height = 0;
  ::glfwGetFramebufferSize(reinterpret_cast<GLFWwindow*>(handle_.get()), &width,
                           &height);
  swapchain_->UpdateSurfaceSize(ISize{width, height});
  return swapchain_->AcquireNextDrawable();
}

absl::Status PlaygroundImplD3D12::SetCapabilities(
    const std::shared_ptr<Capabilities>& capabilities) {
  return absl::Status(
      absl::StatusCode::kUnimplemented,
      "PlaygroundImplD3D12 doesn't support setting the capabilities.");
}

RuntimeStageBackend PlaygroundImplD3D12::GetRuntimeStageBackend() const {
  return RuntimeStageBackend::kD3D12;
}

}  // namespace impeller
