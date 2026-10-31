// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_DELEGATE_H_
#define FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_DELEGATE_H_

#include "flutter/display_list/geometry/dl_geometry_types.h"
#include "flutter/shell/platform/embedder/embedder.h"

namespace flutter {

class GPUSurfaceD3D12Delegate {
 public:
  virtual ~GPUSurfaceD3D12Delegate();

  /// @brief  Called by the engine to fetch a texture for writing the next
  ///         frame. The resource must be in the common state.
  ///
  virtual FlutterD3D12Texture AcquireTexture(const DlISize& size) = 0;

  /// @brief  Called by the engine once a frame has been rendered to the
  ///         texture. The rendering has been submitted to the command queue
  ///         the context runs on and the resource is back in the common
  ///         state.
  ///
  virtual bool PresentTexture(const FlutterD3D12Texture& texture) = 0;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_GPU_GPU_SURFACE_D3D12_DELEGATE_H_
