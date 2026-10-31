// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_COMPOSITOR_D3D12_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_COMPOSITOR_D3D12_H_

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/windows/compositor.h"

namespace flutter {

class FlutterWindowsEngine;

// Creates Direct3D 12 textures for the engine to render into and presents them
// through the view's presenter.
class CompositorD3D12 : public Compositor {
 public:
  explicit CompositorD3D12(FlutterWindowsEngine* engine);

  // |Compositor|
  bool CreateBackingStore(const FlutterBackingStoreConfig& config,
                          FlutterBackingStore* result) override;

  // |Compositor|
  bool CollectBackingStore(const FlutterBackingStore* store) override;

  // |Compositor|
  bool Present(FlutterWindowsView* view,
               const FlutterLayer** layers,
               size_t layers_count) override;

 private:
  // The Flutter engine that manages the views to render.
  FlutterWindowsEngine* engine_;

  // Present a transparent frame.
  bool Clear(FlutterWindowsView* view);

  FML_DISALLOW_COPY_AND_ASSIGN(CompositorD3D12);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_COMPOSITOR_D3D12_H_
