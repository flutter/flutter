// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/key_event_converter.h"

#include "flutter/shell/platform/linux_next/key_mapping.h"

namespace flutter {

uint64_t GetPhysicalKey(uint32_t keycode) {
  auto it = kXkbKeycodeToPhysicalKey.find(keycode);
  if (it != kXkbKeycodeToPhysicalKey.end()) {
    return it->second;
  }
  return (keycode & kValueMask) | kLinuxPlane;
}

uint64_t GetLogicalKey(uint32_t keysym, uint32_t lower_character) {
  auto it = kKeysymToLogicalKey.find(keysym);
  if (it != kKeysymToLogicalKey.end()) {
    return it->second;
  }
  if (IsPrintable(lower_character)) {
    return lower_character | kUnicodePlane;
  }
  return (keysym & kValueMask) | kLinuxPlane;
}

bool IsPrintable(uint32_t character) {
  return character >= 0x20 && !(character >= 0x7f && character < 0xa0) &&
         character <= 0x10ffff;
}

std::string CharacterToUtf8(uint32_t character) {
  std::string result;
  if (character < 0x80) {
    result += static_cast<char>(character);
  } else if (character < 0x800) {
    result += static_cast<char>(0xc0 | (character >> 6));
    result += static_cast<char>(0x80 | (character & 0x3f));
  } else if (character < 0x10000) {
    result += static_cast<char>(0xe0 | (character >> 12));
    result += static_cast<char>(0x80 | ((character >> 6) & 0x3f));
    result += static_cast<char>(0x80 | (character & 0x3f));
  } else {
    result += static_cast<char>(0xf0 | (character >> 18));
    result += static_cast<char>(0x80 | ((character >> 12) & 0x3f));
    result += static_cast<char>(0x80 | ((character >> 6) & 0x3f));
    result += static_cast<char>(0x80 | (character & 0x3f));
  }
  return result;
}

KeyboardKey ResolveKey(const XkbKeyboard& keyboard, uint32_t keycode) {
  KeyboardKey key;
  key.keycode = keycode;
  key.keysym = keyboard.GetKeysym(keycode);
  key.character = KeysymToUtf32(key.keysym);
  key.logical_key =
      GetLogicalKey(key.keysym, KeysymToUtf32(KeysymToLower(key.keysym)));
  return key;
}

KeyEventConverter::KeyEventConverter(SendCallback send)
    : send_(std::move(send)) {}

void KeyEventConverter::HandleKey(uint64_t time,
                                  const KeyboardKey& key,
                                  KeyAction action) {
  uint64_t physical = GetPhysicalKey(key.keycode);
  auto pressed = pressed_keys_.find(physical);

  FlutterKeyEvent event = {};
  event.struct_size = sizeof(FlutterKeyEvent);
  event.timestamp = static_cast<double>(time);
  event.physical = physical;
  event.logical = key.logical_key;
  event.synthesized = false;
  event.device_type = kFlutterKeyEventDeviceTypeKeyboard;

  std::string character;
  if (action == KeyAction::kUp) {
    if (pressed == pressed_keys_.end()) {
      // Flutter doesn't think this key is pressed, e.g. it was pressed
      // before the window had focus.
      FlutterKeyEvent empty = {};
      empty.struct_size = sizeof(FlutterKeyEvent);
      empty.timestamp = static_cast<double>(time);
      empty.type = kFlutterKeyEventTypeDown;
      send_(empty);
      return;
    }
    event.type = kFlutterKeyEventTypeUp;
    event.logical = pressed->second;
    pressed_keys_.erase(pressed);
  } else {
    if (pressed != pressed_keys_.end()) {
      // Pressed keys keep the logical key they were pressed with, even if
      // the modifiers have changed.
      event.type = kFlutterKeyEventTypeRepeat;
      event.logical = pressed->second;
    } else {
      event.type = kFlutterKeyEventTypeDown;
      pressed_keys_[physical] = event.logical;
    }
    if (IsPrintable(key.character)) {
      character = CharacterToUtf8(key.character);
      event.character = character.c_str();
    }
  }

  send_(event);
}

void KeyEventConverter::SyncPressedKeys(uint64_t time,
                                        const std::vector<KeyboardKey>& keys) {
  std::map<uint64_t, uint64_t> target;
  for (const KeyboardKey& key : keys) {
    target.emplace(GetPhysicalKey(key.keycode), key.logical_key);
  }

  // The state is updated before sending events, as the framework may handle
  // them immediately and cause the keys to be synchronized again.
  struct Event {
    FlutterKeyEventType type;
    uint64_t physical;
    uint64_t logical;
  };
  std::vector<Event> events;
  for (auto it = pressed_keys_.begin(); it != pressed_keys_.end();) {
    if (target.count(it->first) > 0) {
      ++it;
      continue;
    }
    events.push_back({kFlutterKeyEventTypeUp, it->first, it->second});
    it = pressed_keys_.erase(it);
  }
  for (const auto& [physical, logical] : target) {
    if (pressed_keys_.count(physical) > 0) {
      continue;
    }
    pressed_keys_[physical] = logical;
    events.push_back({kFlutterKeyEventTypeDown, physical, logical});
  }

  for (const Event& event : events) {
    SendSynthesized(time, event.type, event.physical, event.logical);
  }
}

void KeyEventConverter::SendSynthesized(uint64_t time,
                                        FlutterKeyEventType type,
                                        uint64_t physical,
                                        uint64_t logical) {
  FlutterKeyEvent event = {};
  event.struct_size = sizeof(FlutterKeyEvent);
  event.timestamp = static_cast<double>(time);
  event.type = type;
  event.physical = physical;
  event.logical = logical;
  event.synthesized = true;
  event.device_type = kFlutterKeyEventDeviceTypeKeyboard;
  send_(event);
}

}  // namespace flutter
