// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_VIEW_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_VIEW_H_

#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux_next/pointer_event_converter.h"
#include "flutter/shell/platform/linux_next/window.h"

namespace flutter {

class FlutterLinuxEngine;

// A window that shows the output of an engine for one of its views.
//
// Must be used on the platform thread, except where noted.
class FlutterLinuxView : public Window::Delegate,
                         public PointerEventConverter::Delegate {
 public:
  // Creates a view of |engine| with |view_id|, in a window created with
  // |params|. |engine| must outlive the view. Returns nullptr on failure.
  //
  // Views are normally created with FlutterLinuxEngine::CreateView, which
  // registers them with the engine.
  static std::unique_ptr<FlutterLinuxView> Create(FlutterLinuxEngine* engine,
                                                  FlutterViewId view_id,
                                                  const Window::Params& params);

  ~FlutterLinuxView() override;

  FlutterViewId view_id() const { return view_id_; }

  FlutterLinuxEngine* engine() const { return engine_; }

  Window* window() const { return window_.get(); }

  // The current size and scale of the view.
  FlutterWindowMetricsEvent GetWindowMetrics() const;

  // Tells the engine the current size and scale of the view.
  void SendWindowMetrics();

  // Shows a frame rendered by the engine. Called on the raster thread with
  // the render context current.
  void PresentBuffer(RenderBuffer* buffer);

  // |Window::Delegate|
  void OnWindowConfigure() override;

  // |Window::Delegate|
  void OnWindowClose() override;

  // |PointerEventConverter::Delegate|
  double GetPointerScale() override;

  // |PointerEventConverter::Delegate|
  void SendPointerEvents(const FlutterPointerEvent* events,
                         size_t count) override;

  // |PointerEventConverter::Delegate|
  void OnPointerEntered() override;

 private:
  FlutterLinuxView(FlutterLinuxEngine* engine, FlutterViewId view_id);

  FlutterLinuxEngine* engine_;
  FlutterViewId view_id_;
  PointerEventConverter pointer_converter_;
  std::unique_ptr<Window> window_;

  // Tasks posted to the platform thread hold a weak reference to this, so
  // they don't run after the view is destroyed.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);

  FML_DISALLOW_COPY_AND_ASSIGN(FlutterLinuxView);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_VIEW_H_
