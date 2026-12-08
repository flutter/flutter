// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/pointer_event_converter.h"

#include <linux/input-event-codes.h>

namespace flutter {

namespace {

// Pointer device IDs.
constexpr int32_t kMouseDevice = 0;
constexpr int32_t kPanZoomDevice = 1;

// Compositors send 10 units of scrolling per mouse wheel step. Each step
// scrolls 53 logical pixels, as in other Flutter desktop embedders.
constexpr double kScrollUnitsPerStep = 10.0;
constexpr double kScrollPixelsPerStep = 53.0;

// Returns the Flutter button for a Linux input event code, or 0 if it has
// no equivalent.
int64_t ToFlutterButton(uint32_t button) {
  switch (button) {
    case BTN_LEFT:
      return kFlutterPointerButtonMousePrimary;
    case BTN_RIGHT:
      return kFlutterPointerButtonMouseSecondary;
    case BTN_MIDDLE:
      return kFlutterPointerButtonMouseMiddle;
    case BTN_SIDE:
    case BTN_BACK:
      return kFlutterPointerButtonMouseBack;
    case BTN_EXTRA:
    case BTN_FORWARD:
      return kFlutterPointerButtonMouseForward;
    default:
      return 0;
  }
}

}  // namespace

PointerEventConverter::PointerEventConverter(Delegate* delegate,
                                             FlutterViewId view_id)
    : delegate_(delegate), view_id_(view_id) {}

void PointerEventConverter::OnPointerEnter(uint64_t time, double x, double y) {
  pointer_inside_ = true;
  pointer_x_ = x;
  pointer_y_ = y;
  buttons_ = 0;
  delegate_->OnPointerEntered();
  QueueMouseEvent(kAdd, time);
  SendEvents();
}

void PointerEventConverter::OnPointerLeave(uint64_t time) {
  if (!pointer_inside_) {
    return;
  }
  EndPan(time);
  // The engine cancels any press in progress.
  QueueMouseEvent(kRemove, time);
  pointer_inside_ = false;
  buttons_ = 0;
  SendEvents();
}

void PointerEventConverter::OnPointerMotion(uint64_t time, double x, double y) {
  if (!pointer_inside_) {
    return;
  }
  pointer_x_ = x;
  pointer_y_ = y;
  QueueMouseEvent(buttons_ != 0 ? kMove : kHover, time);
  SendEvents();
}

void PointerEventConverter::OnPointerButton(uint64_t time,
                                            uint32_t button,
                                            bool pressed) {
  int64_t flutter_button = ToFlutterButton(button);
  if (!pointer_inside_ || flutter_button == 0) {
    return;
  }
  FlutterPointerPhase phase;
  if (pressed) {
    if ((buttons_ & flutter_button) != 0) {
      return;
    }
    phase = buttons_ == 0 ? kDown : kMove;
    buttons_ |= flutter_button;
  } else {
    if ((buttons_ & flutter_button) == 0) {
      return;
    }
    buttons_ &= ~flutter_button;
    phase = buttons_ == 0 ? kUp : kMove;
  }
  QueueMouseEvent(phase, time);
  SendEvents();
}

void PointerEventConverter::OnPointerScroll(uint64_t time,
                                            const PointerScroll& scroll) {
  if (!pointer_inside_) {
    return;
  }
  double pixels_per_unit =
      kScrollPixelsPerStep / kScrollUnitsPerStep * delegate_->GetPointerScale();
  double dx = scroll.dx * pixels_per_unit;
  double dy = scroll.dy * pixels_per_unit;

  if (scroll.source == WL_POINTER_AXIS_SOURCE_FINGER) {
    if (!pan_active_ && !scroll.stop) {
      StartPan(time);
    }
    if (pan_active_ && (dx != 0 || dy != 0)) {
      // Panning moves the content with the fingers, the opposite direction
      // to scrolling.
      pan_x_ -= dx;
      pan_y_ -= dy;
      QueuePanZoomEvent(kPanZoomUpdate, time);
    }
    if (scroll.stop) {
      EndPan(time);
    }
    SendEvents();
    return;
  }

  if (dx == 0 && dy == 0) {
    return;
  }
  FlutterPointerEvent event =
      MakePointerEvent(buttons_ != 0 ? kMove : kHover, time);
  event.device = kMouseDevice;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = buttons_;
  event.signal_kind = kFlutterPointerSignalKindScroll;
  event.scroll_delta_x = dx;
  event.scroll_delta_y = dy;
  events_.push_back(event);
  SendEvents();
}

FlutterPointerEvent PointerEventConverter::MakePointerEvent(
    FlutterPointerPhase phase,
    uint64_t time) const {
  double scale = delegate_->GetPointerScale();
  FlutterPointerEvent event = {};
  event.struct_size = sizeof(FlutterPointerEvent);
  event.phase = phase;
  event.timestamp = time;
  event.x = pointer_x_ * scale;
  event.y = pointer_y_ * scale;
  event.view_id = view_id_;
  return event;
}

void PointerEventConverter::QueueMouseEvent(FlutterPointerPhase phase,
                                            uint64_t time) {
  FlutterPointerEvent event = MakePointerEvent(phase, time);
  event.device = kMouseDevice;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = buttons_;
  events_.push_back(event);
}

void PointerEventConverter::QueuePanZoomEvent(FlutterPointerPhase phase,
                                              uint64_t time) {
  FlutterPointerEvent event = MakePointerEvent(phase, time);
  event.device = kPanZoomDevice;
  event.device_kind = kFlutterPointerDeviceKindTrackpad;
  event.pan_x = pan_x_;
  event.pan_y = pan_y_;
  event.scale = 1.0;
  events_.push_back(event);
}

void PointerEventConverter::StartPan(uint64_t time) {
  pan_active_ = true;
  pan_x_ = 0;
  pan_y_ = 0;
  QueuePanZoomEvent(kPanZoomStart, time);
}

void PointerEventConverter::EndPan(uint64_t time) {
  if (!pan_active_) {
    return;
  }
  pan_active_ = false;
  QueuePanZoomEvent(kPanZoomEnd, time);
}

void PointerEventConverter::SendEvents() {
  if (events_.empty()) {
    return;
  }
  delegate_->SendPointerEvents(events_.data(), events_.size());
  events_.clear();
}

}  // namespace flutter
