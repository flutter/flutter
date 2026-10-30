// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SURFACE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SURFACE_D3D12_H_

#include <memory>

#include "impeller/renderer/surface.h"

namespace impeller {

class SwapchainD3D12;
class TextureD3D12;

class SurfaceD3D12 final : public Surface {
 public:
  static std::unique_ptr<SurfaceD3D12> Create(
      std::shared_ptr<SwapchainD3D12> swapchain,
      const RenderTarget& target,
      std::shared_ptr<TextureD3D12> back_buffer);

  ~SurfaceD3D12() override;

  // |Surface|
  bool Present() const override;

 private:
  std::shared_ptr<SwapchainD3D12> swapchain_;
  std::shared_ptr<TextureD3D12> back_buffer_;

  SurfaceD3D12(std::shared_ptr<SwapchainD3D12> swapchain,
               const RenderTarget& target,
               std::shared_ptr<TextureD3D12> back_buffer);

  SurfaceD3D12(const SurfaceD3D12&) = delete;
  SurfaceD3D12& operator=(const SurfaceD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SURFACE_D3D12_H_
