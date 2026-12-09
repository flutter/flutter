// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEYBOARD_MANAGER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEYBOARD_MANAGER_H_

#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/input_handler.h"
#include "flutter/shell/platform/linux_next/key_event_converter.h"
#include "flutter/shell/platform/linux_next/platform_messenger.h"

namespace flutter {

// Sends keyboard input for an engine to Flutter.
//
// Each key event is sent both as a FlutterKeyEvent and on the
// flutter/keyevent channel, as the framework requires.
class KeyboardManager : public KeyboardHandler {
 public:
  // |messenger| must outlive the manager.
  KeyboardManager(PlatformMessenger* messenger,
                  KeyEventConverter::SendCallback send_key_event);
  ~KeyboardManager() override;

  // |KeyboardHandler|
  void OnKeyboardEnter(uint64_t time,
                       const std::vector<KeyboardKey>& keys) override;

  // |KeyboardHandler|
  void OnKeyboardLeave(uint64_t time) override;

  // |KeyboardHandler|
  void OnKey(uint64_t time,
             const KeyboardKey& key,
             KeyAction action,
             uint32_t modifiers) override;

 private:
  // Sends |key| on the flutter/keyevent channel.
  void SendChannelEvent(const KeyboardKey& key,
                        KeyAction action,
                        uint32_t modifiers);

  // Handles a method call on the flutter/keyboard channel, returning the
  // encoded response.
  std::vector<uint8_t> HandleKeyboardMethodCall(const uint8_t* data,
                                                size_t size);

  PlatformMessenger* messenger_;
  KeyEventConverter converter_;

  FML_DISALLOW_COPY_AND_ASSIGN(KeyboardManager);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEYBOARD_MANAGER_H_
