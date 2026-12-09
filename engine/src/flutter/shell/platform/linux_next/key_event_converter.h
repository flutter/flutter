// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_EVENT_CONVERTER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_EVENT_CONVERTER_H_

#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux_next/input_handler.h"
#include "flutter/shell/platform/linux_next/xkb.h"

namespace flutter {

// Returns the Flutter physical key for an XKB keycode.
uint64_t GetPhysicalKey(uint32_t keycode);

// Returns the Flutter logical key for a key that produces |keysym|.
// |lower_character| is the character the lowercase form of the keysym
// produces, or 0 if none.
uint64_t GetLogicalKey(uint32_t keysym, uint32_t lower_character);

// Returns true if |character| is printable, i.e. not a control character.
bool IsPrintable(uint32_t character);

// Returns a Unicode |character| in UTF-8.
std::string CharacterToUtf8(uint32_t character);

// Returns the key |keycode| produces in the current state of |keyboard|.
KeyboardKey ResolveKey(const XkbKeyboard& keyboard, uint32_t keycode);

// Converts key events from the keyboard into Flutter key events, keeping
// track of the keys that Flutter has been told are pressed.
class KeyEventConverter {
 public:
  using SendCallback = std::function<void(const FlutterKeyEvent& event)>;

  explicit KeyEventConverter(SendCallback send);

  // Converts a key event. At least one event is always sent, so each key
  // event can be matched with the message sent on the flutter/keyevent
  // channel.
  void HandleKey(uint64_t time, const KeyboardKey& key, KeyAction action);

  // Sends synthesized events so Flutter considers exactly |keys| pressed.
  void SyncPressedKeys(uint64_t time, const std::vector<KeyboardKey>& keys);

  // The logical key for each pressed physical key.
  const std::map<uint64_t, uint64_t>& pressed_keys() const {
    return pressed_keys_;
  }

 private:
  // Sends an event that didn't come from the keyboard.
  void SendSynthesized(uint64_t time,
                       FlutterKeyEventType type,
                       uint64_t physical,
                       uint64_t logical);

  SendCallback send_;
  std::map<uint64_t, uint64_t> pressed_keys_;

  FML_DISALLOW_COPY_AND_ASSIGN(KeyEventConverter);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_EVENT_CONVERTER_H_
