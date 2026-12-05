// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SURFACE_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SURFACE_D3D11_H_

#include <memory>

#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/context.h"
#include "impeller/renderer/surface.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A surface that renders into the current back buffer of a DXGI
///             swapchain and presents it.
///
class SurfaceD3D11 final : public Surface {
 public:
  //----------------------------------------------------------------------------
  /// @brief      Wraps the current back buffer (buffer 0) of the swapchain.
  ///             The swapchain must have been created on the device of the
  ///             given D3D11 context. A depth/stencil attachment is allocated
  ///             to go with it.
  ///
  /// @param[in]  context        A D3D11 context.
  /// @param[in]  swapchain      The swapchain.
  /// @param[in]  sync_interval  The sync interval passed to Present.
  ///
  /// @return     The surface or nullptr on failure.
  ///
  static std::unique_ptr<SurfaceD3D11> WrapSwapchainBackBuffer(
      const std::shared_ptr<Context>& context,
      Microsoft::WRL::ComPtr<IDXGISwapChain> swapchain,
      UINT sync_interval = 1u);

  // |Surface|
  ~SurfaceD3D11() override;

  // |Surface|
  bool Present() const override;

 private:
  Microsoft::WRL::ComPtr<IDXGISwapChain> swapchain_;
  UINT sync_interval_ = 1u;

  SurfaceD3D11(const RenderTarget& target,
               Microsoft::WRL::ComPtr<IDXGISwapChain> swapchain,
               UINT sync_interval);

  SurfaceD3D11(const SurfaceD3D11&) = delete;

  SurfaceD3D11& operator=(const SurfaceD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SURFACE_D3D11_H_
