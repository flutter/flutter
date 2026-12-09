// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/keyboard_manager.h"

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/standard_method_codec.h"
#include "flutter/shell/platform/common/json_message_codec.h"

namespace flutter {

namespace {

constexpr char kKeyEventChannel[] = "flutter/keyevent";
constexpr char kKeyboardChannel[] = "flutter/keyboard";

constexpr char kGetKeyboardStateMethod[] = "getKeyboardState";

// The flutter/keyevent message uses the format of the GTK embedder, which
// the framework decodes as RawKeyEventDataLinux.
constexpr char kTypeKey[] = "type";
constexpr char kTypeDown[] = "keydown";
constexpr char kTypeUp[] = "keyup";
constexpr char kKeymapKey[] = "keymap";
constexpr char kKeymapLinux[] = "linux";
constexpr char kToolkitKey[] = "toolkit";
constexpr char kToolkitGtk[] = "gtk";
constexpr char kScanCodeKey[] = "scanCode";
constexpr char kKeyCodeKey[] = "keyCode";
constexpr char kModifiersKey[] = "modifiers";
constexpr char kUnicodeScalarValuesKey[] = "unicodeScalarValues";

// The GDK modifier for the Super key, which XKB usually maps to Mod4, and
// which the framework treats as Meta.
constexpr uint32_t kMod4Mask = 1 << 6;
constexpr uint32_t kGdkSuperMask = 1 << 26;

}  // namespace

KeyboardManager::KeyboardManager(PlatformMessenger* messenger,
                                 KeyEventConverter::SendCallback send_key_event)
    : messenger_(messenger), converter_(std::move(send_key_event)) {
  messenger_->SetMessageHandler(
      kKeyboardChannel,
      [this](const uint8_t* data, size_t size,
             const PlatformMessenger::ResponseCallback& respond) {
        respond(HandleKeyboardMethodCall(data, size));
      });
}

KeyboardManager::~KeyboardManager() {
  messenger_->SetMessageHandler(kKeyboardChannel, nullptr);
}

void KeyboardManager::OnKeyboardEnter(uint64_t time,
                                      const std::vector<KeyboardKey>& keys) {
  converter_.SyncPressedKeys(time, keys);
}

void KeyboardManager::OnKeyboardLeave(uint64_t time) {
  converter_.SyncPressedKeys(time, {});
}

void KeyboardManager::OnKey(uint64_t time,
                            const KeyboardKey& key,
                            KeyAction action,
                            uint32_t modifiers) {
  converter_.HandleKey(time, key, action);
  SendChannelEvent(key, action, modifiers);
}

void KeyboardManager::SendChannelEvent(const KeyboardKey& key,
                                       KeyAction action,
                                       uint32_t modifiers) {
  if ((modifiers & kMod4Mask) != 0) {
    modifiers |= kGdkSuperMask;
  }

  rapidjson::Document message(rapidjson::kObjectType);
  auto& allocator = message.GetAllocator();
  message.AddMember(
      kTypeKey,
      rapidjson::StringRef(action == KeyAction::kUp ? kTypeUp : kTypeDown),
      allocator);
  message.AddMember(kKeymapKey, kKeymapLinux, allocator);
  message.AddMember(kToolkitKey, kToolkitGtk, allocator);
  message.AddMember(kScanCodeKey, key.keycode, allocator);
  message.AddMember(kKeyCodeKey, key.keysym, allocator);
  message.AddMember(kModifiersKey, modifiers, allocator);
  if (IsPrintable(key.character)) {
    message.AddMember(kUnicodeScalarValuesKey, key.character, allocator);
  }

  messenger_->SendMessage(
      kKeyEventChannel,
      *JsonMessageCodec::GetInstance().EncodeMessage(message));
}

std::vector<uint8_t> KeyboardManager::HandleKeyboardMethodCall(
    const uint8_t* data,
    size_t size) {
  const StandardMethodCodec& codec = StandardMethodCodec::GetInstance();
  std::unique_ptr<MethodCall<EncodableValue>> call =
      codec.DecodeMethodCall(data, size);
  if (call == nullptr) {
    FML_LOG(ERROR) << "Failed to decode keyboard method call";
    return {};
  }

  if (call->method_name() != kGetKeyboardStateMethod) {
    return {};
  }

  // A map of the pressed physical keys to their logical keys.
  EncodableMap state;
  for (const auto& [physical, logical] : converter_.pressed_keys()) {
    state[EncodableValue(static_cast<int64_t>(physical))] =
        EncodableValue(static_cast<int64_t>(logical));
  }
  EncodableValue result(state);
  return *codec.EncodeSuccessEnvelope(&result);
}

}  // namespace flutter
