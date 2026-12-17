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

  // Gets a layer from the pool if available, or allocates a new one. Overlay
  // creation and resizing may run on the raster thread, and nullptr is returned
  // without caching if overlay creation fails. Marks the layer as used by
  // incrementing `available_layer_index_`.
  std::shared_ptr<OverlayLayer> GetLayer(
      GrDirectContext* gr_context,
      const AndroidContext& android_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory);

  std::vector<std::shared_ptr<OverlayLayer>> GetUnusedLayers();
  void RecycleLayers();
  // Destroys all the layers in the pool and any allocated Java HCPP overlays
  // still awaiting destruction on the platform thread. Must be called on the
  // platform thread when |HasLayers| or |HasJavaOverlay| is true.
  void DestroyLayers(const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade);

  // Returns true if |GetLayer| allocated a Java HCPP overlay surface that may
  // need destruction on the platform thread (including when native setup failed
  // after |createOverlaySurface2| succeeded).
  bool HasJavaOverlay();

  // Sets the frame size used by the layers in the pool. Existing layers are
  // resized in place on the next |GetLayer| call.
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
  bool has_java_overlay_ = false;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_POOL_H_
