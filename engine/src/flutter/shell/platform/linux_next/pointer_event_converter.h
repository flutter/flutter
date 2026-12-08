// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_POINTER_EVENT_CONVERTER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_POINTER_EVENT_CONVERTER_H_

#include <cstddef>
#include <cstdint>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux_next/input_handler.h"

namespace flutter {

// Converts input events on a view into Flutter pointer events.
//
// Mouse buttons and motion are sent as mouse events, wheel scrolling as
// scroll signals and touchpad scrolling as pan/zoom gestures, so Flutter can
// fling the content when the fingers are lifted.
class PointerEventConverter : public InputHandler {
 public:
  class Delegate {
   public:
    virtual ~Delegate() = default;

    // The number of physical pixels per logical pixel in the view.
    virtual double GetPointerScale() = 0;

    // Sends events to the engine.
    virtual void SendPointerEvents(const FlutterPointerEvent* events,
                                   size_t count) = 0;

    // Called when the mouse pointer enters the view, which must set the
    // cursor.
    virtual void OnPointerEntered() = 0;
  };

  // |delegate| must outlive the converter.
  PointerEventConverter(Delegate* delegate, FlutterViewId view_id);

  // |InputHandler|
  void OnPointerEnter(uint64_t time, double x, double y) override;
  void OnPointerLeave(uint64_t time) override;
  void OnPointerMotion(uint64_t time, double x, double y) override;
  void OnPointerButton(uint64_t time, uint32_t button, bool pressed) override;
  void OnPointerScroll(uint64_t time, const PointerScroll& scroll) override;

 private:
  // Returns an event at the pointer position.
  FlutterPointerEvent MakePointerEvent(FlutterPointerPhase phase,
                                       uint64_t time) const;

  // Queues a mouse event at the pointer position.
  void QueueMouseEvent(FlutterPointerPhase phase, uint64_t time);

  // Queues a touchpad pan/zoom event at the pointer position.
  void QueuePanZoomEvent(FlutterPointerPhase phase, uint64_t time);

  // Queues the start and end of a touchpad pan.
  void StartPan(uint64_t time);
  void EndPan(uint64_t time);

  // Sends and clears the queued events.
  void SendEvents();

  Delegate* delegate_;
  FlutterViewId view_id_;

  // The mouse pointer, while it is in the view.
  bool pointer_inside_ = false;
  double pointer_x_ = 0;
  double pointer_y_ = 0;
  int64_t buttons_ = 0;

  // The touchpad pan in progress, in physical pixels.
  bool pan_active_ = false;
  double pan_x_ = 0;
  double pan_y_ = 0;

  std::vector<FlutterPointerEvent> events_;

  FML_DISALLOW_COPY_AND_ASSIGN(PointerEventConverter);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_POINTER_EVENT_CONVERTER_H_
