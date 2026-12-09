// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_SEAT_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_SEAT_H_

#include <cstdint>
#include <map>
#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/input_handler.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_object.h"
#include "flutter/shell/platform/linux_next/xkb.h"

namespace flutter {

class WaylandDisplay;

// The input devices of a user, which send events to the surface that has
// focus.
class WaylandSeat {
 public:
  // Takes ownership of |seat|. |display| must outlive the seat.
  WaylandSeat(WaylandDisplay* display, WlSeat seat);
  ~WaylandSeat();

  // Sends input events on |surface| to |handler|, or stops sending them if
  // |handler| is nullptr. The handler must be removed before it or the
  // surface is destroyed.
  void SetInputHandler(wl_surface* surface, InputHandler* handler);

  // Sends keyboard events to |handler| while |surface| has keyboard focus,
  // or stops sending them if |handler| is nullptr. The handler must be
  // removed before it or the surface is destroyed.
  void SetKeyboardHandler(wl_surface* surface, KeyboardHandler* handler);

  // The surface the pointer is over, or nullptr.
  wl_surface* pointer_focus() const { return pointer_focus_; }

  // Sets the cursor shown over the surface the pointer is over. |shape| is a
  // wp_cursor_shape_device_v1 shape, or kHiddenCursorShape. The cursor is
  // unchanged if the compositor doesn't support cursor shapes.
  void SetCursor(uint32_t shape);

 private:
  // Returns the handler for |surface|, or nullptr if it has none.
  InputHandler* HandlerFor(wl_surface* surface) const;

  // Returns the keyboard handler for |surface|, or nullptr if it has none.
  KeyboardHandler* KeyboardHandlerFor(wl_surface* surface) const;

  // Records |time| as the time of the scroll in the current frame.
  void AddScroll(uint32_t time);

  // Sends the scrolling accumulated in the current pointer frame.
  void FlushScroll();

  static void SeatCapabilities(void* data,
                               wl_seat* seat,
                               uint32_t capabilities);
  static void SeatName(void* data, wl_seat* seat, const char* name);
  static void PointerEnter(void* data,
                           wl_pointer* pointer,
                           uint32_t serial,
                           wl_surface* surface,
                           wl_fixed_t x,
                           wl_fixed_t y);
  static void PointerLeave(void* data,
                           wl_pointer* pointer,
                           uint32_t serial,
                           wl_surface* surface);
  static void PointerMotion(void* data,
                            wl_pointer* pointer,
                            uint32_t time,
                            wl_fixed_t x,
                            wl_fixed_t y);
  static void PointerButton(void* data,
                            wl_pointer* pointer,
                            uint32_t serial,
                            uint32_t time,
                            uint32_t button,
                            uint32_t state);
  static void PointerAxis(void* data,
                          wl_pointer* pointer,
                          uint32_t time,
                          uint32_t axis,
                          wl_fixed_t value);
  static void PointerFrame(void* data, wl_pointer* pointer);
  static void PointerAxisSource(void* data,
                                wl_pointer* pointer,
                                uint32_t axis_source);
  static void PointerAxisStop(void* data,
                              wl_pointer* pointer,
                              uint32_t time,
                              uint32_t axis);
  static void PointerAxisDiscrete(void* data,
                                  wl_pointer* pointer,
                                  uint32_t axis,
                                  int32_t discrete);

  static void KeyboardKeymap(void* data,
                             wl_keyboard* keyboard,
                             uint32_t format,
                             int32_t fd,
                             uint32_t size);
  static void KeyboardEnter(void* data,
                            wl_keyboard* keyboard,
                            uint32_t serial,
                            wl_surface* surface,
                            wl_array* keys);
  static void KeyboardLeave(void* data,
                            wl_keyboard* keyboard,
                            uint32_t serial,
                            wl_surface* surface);
  static void KeyboardKeyEvent(void* data,
                               wl_keyboard* keyboard,
                               uint32_t serial,
                               uint32_t time,
                               uint32_t key,
                               uint32_t state);
  static void KeyboardModifiers(void* data,
                                wl_keyboard* keyboard,
                                uint32_t serial,
                                uint32_t mods_depressed,
                                uint32_t mods_latched,
                                uint32_t mods_locked,
                                uint32_t group);
  static void KeyboardRepeatInfo(void* data,
                                 wl_keyboard* keyboard,
                                 int32_t rate,
                                 int32_t delay);

  static const wl_seat_listener kSeatListener;
  static const wl_pointer_listener kPointerListener;
  static const wl_keyboard_listener kKeyboardListener;

  WaylandDisplay* display_;
  WlSeat seat_;
  WlPointer pointer_;
  WpCursorShapeDeviceV1 cursor_shape_device_;
  WlKeyboard keyboard_;

  std::map<wl_surface*, InputHandler*> handlers_;
  std::map<wl_surface*, KeyboardHandler*> keyboard_handlers_;

  // The surface the pointer is over, or nullptr, and the serial of the
  // event where it entered, which is needed to set the cursor.
  wl_surface* pointer_focus_ = nullptr;
  uint32_t enter_serial_ = 0;

  // The scrolling in the current pointer frame, if any.
  bool has_scroll_ = false;
  PointerScroll scroll_;
  uint64_t scroll_time_ = 0;

  // The surface with keyboard focus, or nullptr.
  wl_surface* keyboard_focus_ = nullptr;

  // The keymap from the compositor, or nullptr if it hasn't sent one or it
  // couldn't be used.
  std::unique_ptr<XkbKeyboard> xkb_keyboard_;

  FML_DISALLOW_COPY_AND_ASSIGN(WaylandSeat);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_SEAT_H_
