// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_DEFERRED_ROOT_SURFACE_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_DEFERRED_ROOT_SURFACE_H_

#include <functional>
#include <memory>
#include <optional>
#include <vector>

#include "flutter/display_list/display_list.h"
#include "flutter/flow/surface.h"
#include "flutter/fml/macros.h"
#include "flutter/fml/memory/weak_ptr.h"

namespace flutter {

// Wraps the root Android `Surface` so `AcquireFrame()` records into a
// `DisplayList` when Hybrid Composition may redirect the frame off-surface,
// without dequeuing a buffer from the root swapchain unless `Submit()` is
// actually called. When `should_defer()` is false, delegates directly to
// `inner_` with zero overhead.
//
// A deferred frame leaves the buffers of `inner_` untouched without telling
// the rasterizer, which is only sound while partial repaint is disabled, as
// it is for every Android surface (see `AndroidEGLSurfaceDamage`).
class DeferredRootSurface final : public Surface {
 public:
  using ShouldDeferFn = std::function<bool()>;

  DeferredRootSurface(std::unique_ptr<Surface> inner,
                      ShouldDeferFn should_defer);
  ~DeferredRootSurface() override;

  fml::WeakPtr<DeferredRootSurface> GetWeakPtr() const;

  // Acquires a frame directly from `inner_` (used to clear a transparent root
  // SurfaceView on HC entry without touching the deferred DisplayList).
  std::unique_ptr<SurfaceFrame> AcquireInnerFrame(const DlISize& size);

  bool IsDeferredFrame(const SurfaceFrame& frame) const;

  // Returns the cached `DisplayList` for a deferred `frame` (building it once)
  // so it can be replayed into both an HC exit background layer and `inner_`.
  sk_sp<DisplayList> GetOrBuildDisplayList(SurfaceFrame& frame);

  // |Surface|
  bool IsValid() override;
  std::unique_ptr<SurfaceFrame> AcquireFrame(const DlISize& size) override;
  DlMatrix GetRootTransformation() const override;
  GrDirectContext* GetContext() override;
  std::unique_ptr<GLContextResult> MakeRenderContextCurrent() override;
  bool ClearRenderContext() override;
  bool AllowsDrawingWhenGpuDisabled() const override;
  bool EnableRasterCache() const override;
  std::shared_ptr<impeller::AiksContext> GetAiksContext() const override;
  SurfaceData GetSurfaceData() const override;

 private:
  struct DeferredFrameState;

  ShouldDeferFn should_defer_;
  std::unique_ptr<Surface> inner_;
  std::weak_ptr<DeferredFrameState> active_deferred_frame_state_;
  std::vector<std::weak_ptr<DeferredFrameState>> live_deferred_frames_;
  fml::WeakPtrFactory<DeferredRootSurface> weak_factory_;

  FML_DISALLOW_COPY_AND_ASSIGN(DeferredRootSurface);
};

// Where the raster thread publishes the current root surface for the Frame
// Packet embedder. Empty while there is no such surface.
using DeferredRootSurfaceSlot =
    std::optional<fml::WeakPtr<DeferredRootSurface>>;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_SURFACE_DEFERRED_ROOT_SURFACE_H_
