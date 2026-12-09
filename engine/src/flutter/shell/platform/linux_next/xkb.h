// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_XKB_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_XKB_H_

#include <cstdint>
#include <memory>
#include <string_view>

#include "flutter/fml/macros.h"

struct xkb_context;
struct xkb_keymap;
struct xkb_state;

namespace flutter {

// Returns the Unicode character |keysym| produces, or 0 if none.
uint32_t KeysymToUtf32(uint32_t keysym);

// Returns the lowercase form of |keysym|.
uint32_t KeysymToLower(uint32_t keysym);

// An XKB keymap and the state of the keyboard using it.
class XkbKeyboard {
 public:
  // Compiles |keymap|, a keymap in the XKB text format. Returns nullptr on
  // failure.
  static std::unique_ptr<XkbKeyboard> Create(std::string_view keymap);

  ~XkbKeyboard();

  // Sets the state of the keyboard, as sent in wl_keyboard.modifiers.
  void UpdateState(uint32_t depressed_mods,
                   uint32_t latched_mods,
                   uint32_t locked_mods,
                   uint32_t group);

  // Returns the keysym |keycode| produces in the current state, or 0 if it
  // produces none or more than one.
  uint32_t GetKeysym(uint32_t keycode) const;

  // Returns a mask of the X11 modifiers that are active, with bits in the
  // order Shift, Lock, Control, Mod1 to Mod5, as GDK reports them.
  uint32_t GetModifiers() const;

 private:
  XkbKeyboard() = default;

  xkb_context* context_ = nullptr;
  xkb_keymap* keymap_ = nullptr;
  xkb_state* state_ = nullptr;

  FML_DISALLOW_COPY_AND_ASSIGN(XkbKeyboard);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_XKB_H_
