// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_INPUT_HANDLER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_INPUT_HANDLER_H_

#include <cstdint>

// Provides the wl_pointer_axis_source and wp_cursor_shape_device_v1 values
// used by input handlers.
#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/wayland-client-protocol.h"

// Uses the core protocol, so is included after it.
#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/cursor-shape-v1-client-protocol.h"

namespace flutter {

// Scrolling from a single pointer frame.
struct PointerScroll {
  // A wl_pointer_axis_source value, e.g. WL_POINTER_AXIS_SOURCE_WHEEL.
  uint32_t source = WL_POINTER_AXIS_SOURCE_WHEEL;

  // The distance scrolled in surface coordinates. Positive values scroll
  // right and down.
  double dx = 0;
  double dy = 0;

  // True if scrolling stopped, e.g. the fingers were lifted from a touchpad.
  bool stop = false;
};

// Receives input events for a window. Called on the platform thread.
//
// Coordinates are in logical pixels relative to the window. Times are in
// microseconds on CLOCK_MONOTONIC.
class InputHandler {
 public:
  virtual ~InputHandler() = default;

  // The cursor is undefined when the pointer enters, so the handler must
  // set it.
  virtual void OnPointerEnter(uint64_t time, double x, double y) = 0;
  virtual void OnPointerLeave(uint64_t time) = 0;
  virtual void OnPointerMotion(uint64_t time, double x, double y) = 0;

  // |button| is a Linux input event code, e.g. BTN_LEFT.
  virtual void OnPointerButton(uint64_t time,
                               uint32_t button,
                               bool pressed) = 0;

  virtual void OnPointerScroll(uint64_t time, const PointerScroll& scroll) = 0;
};

// A cursor shape that hides the cursor. wp_cursor_shape_device_v1 shapes
// start at 1.
constexpr uint32_t kHiddenCursorShape = 0;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_INPUT_HANDLER_H_
