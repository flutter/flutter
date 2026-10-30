// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SWAPCHAIN_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SWAPCHAIN_D3D12_H_

#include <memory>
#include <vector>

#include "impeller/geometry/size.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/surface.h"

namespace impeller {

class ContextD3D12;
class Texture;
class TextureD3D12;

/// A flip model swapchain on a window, for the playground and the interop API.
/// The Windows shell presents through DirectComposition instead and never
/// uses this class.
class SwapchainD3D12 : public std::enable_shared_from_this<SwapchainD3D12> {
 public:
  static std::shared_ptr<SwapchainD3D12>
  Create(const std::shared_ptr<ContextD3D12>& context, HWND window, ISize size);

  ~SwapchainD3D12();

  bool IsValid() const;

  const ISize& GetSize() const;

  /// Takes effect on the next acquire.
  void UpdateSurfaceSize(ISize size);

  std::unique_ptr<Surface> AcquireNextDrawable();

  bool Present(const std::shared_ptr<TextureD3D12>& back_buffer);

 private:
  static constexpr UINT kBufferCount = 3u;

  std::weak_ptr<ContextD3D12> context_;
  ComPtr<IDXGISwapChain3> swapchain_;
  HWND window_ = nullptr;
  ISize size_;
  ISize pending_size_;
  HANDLE frame_latency_waitable_ = nullptr;
  std::vector<std::shared_ptr<TextureD3D12>> back_buffers_;
  std::shared_ptr<Texture> msaa_texture_;
  std::shared_ptr<Texture> depth_stencil_texture_;
  bool is_valid_ = false;

  SwapchainD3D12(const std::shared_ptr<ContextD3D12>& context,
                 HWND window,
                 ISize size);

  bool CreateBackBuffers(const ContextD3D12& context);

  bool Resize(const ContextD3D12& context, ISize size);

  SwapchainD3D12(const SwapchainD3D12&) = delete;
  SwapchainD3D12& operator=(const SwapchainD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SWAPCHAIN_D3D12_H_
