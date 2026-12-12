// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/playground/backend/d3d11/playground_impl_d3d11.h"

#include <ios>
#include <mutex>

#include "flutter/fml/logging.h"
#include "flutter/fml/mapping.h"
#include "impeller/entity/d3d11/entity_shaders_d3d11.h"
#include "impeller/entity/d3d11/modern_shaders_d3d11.h"
#include "impeller/fixtures/d3d11/fixtures_shaders_d3d11.h"
#include "impeller/playground/imgui/d3d11/imgui_shaders_d3d11.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/backend/d3d11/surface_d3d11.h"

#include <dxgi1_2.h>

#define GLFW_INCLUDE_NONE
#include "third_party/glfw/include/GLFW/glfw3.h"
#define GLFW_EXPOSE_NATIVE_WIN32
#include "third_party/glfw/include/GLFW/glfw3native.h"

namespace impeller {

namespace {
// The format of the swapchain images. Matches the default color format of the
// D3D11 context.
constexpr DXGI_FORMAT kSwapchainFormat = DXGI_FORMAT_R8G8B8A8_UNORM;
}  // namespace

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

/// The DXGI flip model swapchain used to present to the playground window.
struct PlaygroundImplD3D11::Swapchain {
  Microsoft::WRL::ComPtr<IDXGISwapChain1> swapchain;
  ISize size;

  static std::unique_ptr<Swapchain> Create(const ContextD3D11& context,
                                           HWND hwnd,
                                           ISize size) {
    Microsoft::WRL::ComPtr<IDXGIDevice> dxgi_device;
    Microsoft::WRL::ComPtr<IDXGIAdapter> adapter;
    Microsoft::WRL::ComPtr<IDXGIFactory2> factory;
    if (FAILED(context.GetDevice()->QueryInterface(
            IID_PPV_ARGS(dxgi_device.GetAddressOf()))) ||
        FAILED(dxgi_device->GetAdapter(adapter.GetAddressOf())) ||
        FAILED(adapter->GetParent(IID_PPV_ARGS(factory.GetAddressOf())))) {
      FML_LOG(ERROR) << "Could not get the DXGI factory of the device.";
      return nullptr;
    }

    DXGI_SWAP_CHAIN_DESC1 desc = {};
    desc.Width = static_cast<UINT>(size.width);
    desc.Height = static_cast<UINT>(size.height);
    desc.Format = kSwapchainFormat;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;

    auto result = std::make_unique<Swapchain>();
    result->size = size;
    HRESULT hr = factory->CreateSwapChainForHwnd(
        context.GetDevice(), hwnd, &desc, nullptr, nullptr,
        result->swapchain.GetAddressOf());
    if (FAILED(hr)) {
      // FLIP_DISCARD requires Windows 10.
      desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
      hr = factory->CreateSwapChainForHwnd(context.GetDevice(), hwnd, &desc,
                                           nullptr, nullptr,
                                           result->swapchain.GetAddressOf());
    }
    if (FAILED(hr)) {
      FML_LOG(ERROR) << "Could not create the swapchain: " << std::hex << hr;
      return nullptr;
    }
    factory->MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);
    return result;
  }

  /// Resizes the swapchain buffers. There must not be any outstanding
  /// references to the back buffers.
  bool Resize(const ContextD3D11& context, ISize new_size) {
    if (new_size == size) {
      return true;
    }
    std::scoped_lock lock(context.GetDeviceContextMutex());
    // Unbind the back buffer from the pipeline.
    context.GetDeviceContext()->OMSetRenderTargets(0, nullptr, nullptr);
    context.GetDeviceContext()->Flush();
    HRESULT hr = swapchain->ResizeBuffers(0, static_cast<UINT>(new_size.width),
                                          static_cast<UINT>(new_size.height),
                                          DXGI_FORMAT_UNKNOWN, 0);
    if (FAILED(hr)) {
      FML_LOG(ERROR) << "Could not resize the swapchain: " << std::hex << hr;
      return false;
    }
    size = new_size;
    return true;
  }
};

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
  if (!context_) {
    return nullptr;
  }
  GLFWwindow* window = handle_.get();
  int width = 0;
  int height = 0;
  ::glfwGetFramebufferSize(window, &width, &height);
  if (width <= 0 || height <= 0) {
    return nullptr;
  }
  ISize size(width, height);

  if (!swapchain_) {
    swapchain_ =
        Swapchain::Create(*context_, ::glfwGetWin32Window(window), size);
    if (!swapchain_) {
      return nullptr;
    }
  } else if (!swapchain_->Resize(*context_, size)) {
    return nullptr;
  }

  return SurfaceD3D11::WrapSwapchainBackBuffer(context_, swapchain_->swapchain);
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
