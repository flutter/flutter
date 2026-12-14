// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_POOL_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_POOL_H_

#include <mutex>

#include "flutter/flow/surface.h"
#include "flutter/shell/platform/android/context/android_context.h"
#include "flutter/shell/platform/android/surface/android_surface.h"

namespace flutter {

struct OverlayLayer {
  OverlayLayer(int id,
               std::unique_ptr<AndroidSurface> android_surface,
               std::unique_ptr<Surface> surface);
  ~OverlayLayer();

  const int id;
  const std::unique_ptr<AndroidSurface> android_surface;
  std::unique_ptr<Surface> surface;
  intptr_t gr_context_key = 0;
};

// Pool of persistent HCPP overlay surfaces (managed via createOverlaySurface2 /
// destroyOverlaySurface2).
class SurfacePool {
 public:
  SurfacePool() = default;
  ~SurfacePool() = default;

  std::shared_ptr<OverlayLayer> GetLayer(
      GrDirectContext* gr_context,
      const AndroidContext& android_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory);

  std::vector<std::shared_ptr<OverlayLayer>> GetUnusedLayers();
  void RecycleLayers();
  void DestroyLayers(const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade);
  void SetFrameSize(DlISize frame_size);
  bool HasLayers();
  void ResetLayers();
  void TrimLayers();

 private:
  size_t available_layer_index_ = 0;
  std::vector<std::shared_ptr<OverlayLayer>> layers_;
  DlISize current_frame_size_;
  DlISize requested_frame_size_;
  std::mutex mutex_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_POOL_H_
