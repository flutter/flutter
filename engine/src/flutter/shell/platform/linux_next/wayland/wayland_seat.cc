// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_seat.h"

#include <sys/mman.h>
#include <unistd.h>

#include <ctime>
#include <string_view>
#include <vector>

#include "flutter/shell/platform/linux_next/key_event_converter.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"

namespace flutter {

namespace {

uint64_t MonotonicMillis() {
  timespec time;
  clock_gettime(CLOCK_MONOTONIC, &time);
  return static_cast<uint64_t>(time.tv_sec) * 1000 + time.tv_nsec / 1000000;
}

// Converts a Wayland event time, which is in milliseconds and wraps every 49
// days, to microseconds on CLOCK_MONOTONIC. Compositors use CLOCK_MONOTONIC
// for event times, but if this one doesn't the current time is used.
uint64_t EventTime(uint32_t time) {
  constexpr uint32_t kMaxEventAge = 10000;
  uint64_t now = MonotonicMillis();
  uint32_t age = static_cast<uint32_t>(now) - time;
  if (age > kMaxEventAge) {
    return now * 1000;
  }
  return (now - age) * 1000;
}

}  // namespace

const wl_seat_listener WaylandSeat::kSeatListener = {
    .capabilities = SeatCapabilities,
    .name = SeatName,
};

const wl_pointer_listener WaylandSeat::kPointerListener = {
    .enter = PointerEnter,
    .leave = PointerLeave,
    .motion = PointerMotion,
    .button = PointerButton,
    .axis = PointerAxis,
    .frame = PointerFrame,
    .axis_source = PointerAxisSource,
    .axis_stop = PointerAxisStop,
    .axis_discrete = PointerAxisDiscrete,
};

const wl_keyboard_listener WaylandSeat::kKeyboardListener = {
    .keymap = KeyboardKeymap,
    .enter = KeyboardEnter,
    .leave = KeyboardLeave,
    .key = KeyboardKeyEvent,
    .modifiers = KeyboardModifiers,
    .repeat_info = KeyboardRepeatInfo,
};

WaylandSeat::WaylandSeat(WaylandDisplay* display, WlSeat seat)
    : display_(display), seat_(std::move(seat)) {
  wl_seat_add_listener(seat_.get(), &kSeatListener, this);
}

WaylandSeat::~WaylandSeat() = default;

void WaylandSeat::SetInputHandler(wl_surface* surface, InputHandler* handler) {
  if (handler != nullptr) {
    handlers_[surface] = handler;
    return;
  }
  handlers_.erase(surface);
  if (pointer_focus_ == surface) {
    pointer_focus_ = nullptr;
    has_scroll_ = false;
  }
}

void WaylandSeat::SetKeyboardHandler(wl_surface* surface,
                                     KeyboardHandler* handler) {
  if (handler != nullptr) {
    keyboard_handlers_[surface] = handler;
    return;
  }
  keyboard_handlers_.erase(surface);
  if (keyboard_focus_ == surface) {
    keyboard_focus_ = nullptr;
  }
}

void WaylandSeat::SetCursor(uint32_t shape) {
  if (!pointer_ || pointer_focus_ == nullptr) {
    return;
  }
  if (shape == kHiddenCursorShape) {
    wl_pointer_set_cursor(pointer_.get(), enter_serial_, nullptr, 0, 0);
    return;
  }
  wp_cursor_shape_manager_v1* manager = display_->cursor_shape_manager();
  if (manager == nullptr) {
    return;
  }
  if (!cursor_shape_device_) {
    cursor_shape_device_.reset(
        wp_cursor_shape_manager_v1_get_pointer(manager, pointer_.get()));
  }
  wp_cursor_shape_device_v1_set_shape(cursor_shape_device_.get(), enter_serial_,
                                      shape);
}

InputHandler* WaylandSeat::HandlerFor(wl_surface* surface) const {
  auto it = handlers_.find(surface);
  return it != handlers_.end() ? it->second : nullptr;
}

KeyboardHandler* WaylandSeat::KeyboardHandlerFor(wl_surface* surface) const {
  auto it = keyboard_handlers_.find(surface);
  return it != keyboard_handlers_.end() ? it->second : nullptr;
}

void WaylandSeat::AddScroll(uint32_t time) {
  if (!has_scroll_) {
    has_scroll_ = true;
    scroll_ = PointerScroll();
  }
  scroll_time_ = EventTime(time);
}

void WaylandSeat::FlushScroll() {
  if (!has_scroll_) {
    return;
  }
  has_scroll_ = false;
  InputHandler* handler = HandlerFor(pointer_focus_);
  if (handler != nullptr) {
    handler->OnPointerScroll(scroll_time_, scroll_);
  }
}

void WaylandSeat::SeatCapabilities(void* data,
                                   wl_seat* seat,
                                   uint32_t capabilities) {
  auto* self = static_cast<WaylandSeat*>(data);
  bool has_pointer = (capabilities & WL_SEAT_CAPABILITY_POINTER) != 0;
  if (has_pointer && !self->pointer_) {
    self->pointer_.reset(wl_seat_get_pointer(seat));
    wl_pointer_add_listener(self->pointer_.get(), &kPointerListener, self);
  } else if (!has_pointer && self->pointer_) {
    InputHandler* handler = self->HandlerFor(self->pointer_focus_);
    self->cursor_shape_device_.reset();
    self->pointer_.reset();
    self->pointer_focus_ = nullptr;
    self->has_scroll_ = false;
    if (handler != nullptr) {
      handler->OnPointerLeave(MonotonicMillis() * 1000);
    }
  }

  bool has_keyboard = (capabilities & WL_SEAT_CAPABILITY_KEYBOARD) != 0;
  if (has_keyboard && !self->keyboard_) {
    self->keyboard_.reset(wl_seat_get_keyboard(seat));
    wl_keyboard_add_listener(self->keyboard_.get(), &kKeyboardListener, self);
  } else if (!has_keyboard && self->keyboard_) {
    KeyboardHandler* handler = self->KeyboardHandlerFor(self->keyboard_focus_);
    self->keyboard_.reset();
    self->keyboard_focus_ = nullptr;
    self->xkb_keyboard_.reset();
    if (handler != nullptr) {
      handler->OnKeyboardLeave(MonotonicMillis() * 1000);
    }
  }
}

void WaylandSeat::SeatName(void* data, wl_seat* seat, const char* name) {}

void WaylandSeat::PointerEnter(void* data,
                               wl_pointer* pointer,
                               uint32_t serial,
                               wl_surface* surface,
                               wl_fixed_t x,
                               wl_fixed_t y) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->pointer_focus_ = surface;
  self->enter_serial_ = serial;
  self->has_scroll_ = false;
  InputHandler* handler = self->HandlerFor(surface);
  if (handler != nullptr) {
    // The handler sets the cursor.
    handler->OnPointerEnter(MonotonicMillis() * 1000, wl_fixed_to_double(x),
                            wl_fixed_to_double(y));
  } else {
    // The cursor is undefined until it is set.
    self->SetCursor(WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
  }
}

void WaylandSeat::PointerLeave(void* data,
                               wl_pointer* pointer,
                               uint32_t serial,
                               wl_surface* surface) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->FlushScroll();
  InputHandler* handler = self->HandlerFor(self->pointer_focus_);
  self->pointer_focus_ = nullptr;
  if (handler != nullptr) {
    handler->OnPointerLeave(MonotonicMillis() * 1000);
  }
}

void WaylandSeat::PointerMotion(void* data,
                                wl_pointer* pointer,
                                uint32_t time,
                                wl_fixed_t x,
                                wl_fixed_t y) {
  auto* self = static_cast<WaylandSeat*>(data);
  InputHandler* handler = self->HandlerFor(self->pointer_focus_);
  if (handler != nullptr) {
    handler->OnPointerMotion(EventTime(time), wl_fixed_to_double(x),
                             wl_fixed_to_double(y));
  }
}

void WaylandSeat::PointerButton(void* data,
                                wl_pointer* pointer,
                                uint32_t serial,
                                uint32_t time,
                                uint32_t button,
                                uint32_t state) {
  auto* self = static_cast<WaylandSeat*>(data);
  InputHandler* handler = self->HandlerFor(self->pointer_focus_);
  if (handler != nullptr) {
    handler->OnPointerButton(EventTime(time), button,
                             state == WL_POINTER_BUTTON_STATE_PRESSED);
  }
}

void WaylandSeat::PointerAxis(void* data,
                              wl_pointer* pointer,
                              uint32_t time,
                              uint32_t axis,
                              wl_fixed_t value) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->AddScroll(time);
  if (axis == WL_POINTER_AXIS_HORIZONTAL_SCROLL) {
    self->scroll_.dx += wl_fixed_to_double(value);
  } else {
    self->scroll_.dy += wl_fixed_to_double(value);
  }
  // Before version 5 events aren't grouped into frames.
  if (wl_pointer_get_version(pointer) < WL_POINTER_FRAME_SINCE_VERSION) {
    self->FlushScroll();
  }
}

void WaylandSeat::PointerFrame(void* data, wl_pointer* pointer) {
  static_cast<WaylandSeat*>(data)->FlushScroll();
}

void WaylandSeat::PointerAxisSource(void* data,
                                    wl_pointer* pointer,
                                    uint32_t axis_source) {
  auto* self = static_cast<WaylandSeat*>(data);
  if (!self->has_scroll_) {
    self->has_scroll_ = true;
    self->scroll_ = PointerScroll();
    self->scroll_time_ = MonotonicMillis() * 1000;
  }
  self->scroll_.source = axis_source;
}

void WaylandSeat::PointerAxisStop(void* data,
                                  wl_pointer* pointer,
                                  uint32_t time,
                                  uint32_t axis) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->AddScroll(time);
  self->scroll_.stop = true;
}

// The distance in PointerAxis is used instead, as it is also provided for
// high resolution wheels.
void WaylandSeat::PointerAxisDiscrete(void* data,
                                      wl_pointer* pointer,
                                      uint32_t axis,
                                      int32_t discrete) {}

void WaylandSeat::KeyboardKeymap(void* data,
                                 wl_keyboard* keyboard,
                                 uint32_t format,
                                 int32_t fd,
                                 uint32_t size) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->xkb_keyboard_.reset();
  if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) {
    close(fd);
    return;
  }

  // The keymap must be mapped privately, as it may be shared with other
  // clients.
  void* keymap = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (keymap == MAP_FAILED) {
    return;
  }
  self->xkb_keyboard_ = XkbKeyboard::Create(
      std::string_view(static_cast<const char*>(keymap), size));
  munmap(keymap, size);
}

void WaylandSeat::KeyboardEnter(void* data,
                                wl_keyboard* keyboard,
                                uint32_t serial,
                                wl_surface* surface,
                                wl_array* keys) {
  auto* self = static_cast<WaylandSeat*>(data);
  self->keyboard_focus_ = surface;
  KeyboardHandler* handler = self->KeyboardHandlerFor(surface);
  if (handler == nullptr || self->xkb_keyboard_ == nullptr) {
    return;
  }

  std::vector<KeyboardKey> pressed_keys;
  const auto* codes = static_cast<const uint32_t*>(keys->data);
  for (size_t i = 0; i < keys->size / sizeof(uint32_t); i++) {
    pressed_keys.push_back(ResolveKey(*self->xkb_keyboard_, codes[i] + 8));
  }
  handler->OnKeyboardEnter(MonotonicMillis() * 1000, pressed_keys);
}

void WaylandSeat::KeyboardLeave(void* data,
                                wl_keyboard* keyboard,
                                uint32_t serial,
                                wl_surface* surface) {
  auto* self = static_cast<WaylandSeat*>(data);
  KeyboardHandler* handler = self->KeyboardHandlerFor(self->keyboard_focus_);
  self->keyboard_focus_ = nullptr;
  if (handler != nullptr) {
    handler->OnKeyboardLeave(MonotonicMillis() * 1000);
  }
}

void WaylandSeat::KeyboardKeyEvent(void* data,
                                   wl_keyboard* keyboard,
                                   uint32_t serial,
                                   uint32_t time,
                                   uint32_t key,
                                   uint32_t state) {
  auto* self = static_cast<WaylandSeat*>(data);
  KeyboardHandler* handler = self->KeyboardHandlerFor(self->keyboard_focus_);
  if (handler == nullptr || self->xkb_keyboard_ == nullptr) {
    return;
  }

  // Wayland sends Linux input event codes, which are 8 less than XKB
  // keycodes.
  handler->OnKey(EventTime(time), ResolveKey(*self->xkb_keyboard_, key + 8),
                 state == WL_KEYBOARD_KEY_STATE_PRESSED ? KeyAction::kDown
                                                        : KeyAction::kUp,
                 self->xkb_keyboard_->GetModifiers());
}

void WaylandSeat::KeyboardModifiers(void* data,
                                    wl_keyboard* keyboard,
                                    uint32_t serial,
                                    uint32_t mods_depressed,
                                    uint32_t mods_latched,
                                    uint32_t mods_locked,
                                    uint32_t group) {
  auto* self = static_cast<WaylandSeat*>(data);
  if (self->xkb_keyboard_ != nullptr) {
    self->xkb_keyboard_->UpdateState(mods_depressed, mods_latched, mods_locked,
                                     group);
  }
}

void WaylandSeat::KeyboardRepeatInfo(void* data,
                                     wl_keyboard* keyboard,
                                     int32_t rate,
                                     int32_t delay) {}

}  // namespace flutter
