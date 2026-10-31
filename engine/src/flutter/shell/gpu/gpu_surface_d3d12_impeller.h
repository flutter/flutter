// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_IMPELLER_H_
#define FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_IMPELLER_H_

#include <memory>

#include "flutter/common/graphics/gl_context_switch.h"
#include "flutter/flow/surface.h"
#include "flutter/fml/macros.h"
#include "flutter/impeller/display_list/aiks_context.h"
#include "flutter/impeller/renderer/context.h"
#include "flutter/shell/gpu/gpu_surface_d3d12_delegate.h"

namespace flutter {

/// A surface that renders each frame into a texture the delegate supplies,
/// through a multisampled color attachment that resolves into it.
class GPUSurfaceD3D12Impeller final : public Surface {
 public:
  /// @param  render_to_surface  False when an external view embedder owns
  ///                            presentation. The compositor presents the
  ///                            layers then, and this surface neither acquires
  ///                            nor presents a texture.
  GPUSurfaceD3D12Impeller(GPUSurfaceD3D12Delegate* delegate,
                          std::shared_ptr<impeller::Context> context,
                          bool render_to_surface = true);

  // |Surface|
  ~GPUSurfaceD3D12Impeller() override;

  // |Surface|
  bool IsValid() override;

 private:
  GPUSurfaceD3D12Delegate* delegate_;
  bool render_to_surface_ = true;
  std::shared_ptr<impeller::Context> impeller_context_;
  std::shared_ptr<impeller::AiksContext> aiks_context_;
  // The multisampled color and depth stencil textures, reused while the frame
  // size and format hold.
  std::shared_ptr<impeller::Texture> msaa_texture_;
  std::shared_ptr<impeller::Texture> depth_stencil_texture_;
  impeller::ISize transients_size_;
  impeller::PixelFormat transients_format_ = impeller::PixelFormat::kUnknown;
  bool is_valid_ = false;

  // |Surface|
  std::unique_ptr<SurfaceFrame> AcquireFrame(const DlISize& size) override;

  // |Surface|
  DlMatrix GetRootTransformation() const override;

  // |Surface|
  GrDirectContext* GetContext() override;

  // |Surface|
  std::unique_ptr<GLContextResult> MakeRenderContextCurrent() override;

  // |Surface|
  bool EnableRasterCache() const override;

  // |Surface|
  std::shared_ptr<impeller::AiksContext> GetAiksContext() const override;

  FML_DISALLOW_COPY_AND_ASSIGN(GPUSurfaceD3D12Impeller);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_IMPELLER_H_
