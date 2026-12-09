// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/keyboard_manager.h"

#include <memory>
#include <vector>

#include "flutter/shell/platform/common/client_wrapper/include/flutter/standard_method_codec.h"
#include "flutter/shell/platform/common/json_message_codec.h"
#include "flutter/shell/platform/linux_next/testing/fake_platform_messenger.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

constexpr uint32_t kKeycodeA = 38;
constexpr uint32_t kKeycodeShiftLeft = 50;
constexpr uint64_t kPhysicalKeyA = 0x00070004;
constexpr uint64_t kLogicalKeyA = 0x00000000061;
constexpr uint64_t kPhysicalShiftLeft = 0x000700e1;
constexpr uint64_t kLogicalShiftLeft = 0x00200000102;

constexpr uint32_t kMod4Mask = 1 << 6;
constexpr uint32_t kGdkSuperMask = 1 << 26;

KeyboardKey KeyA() {
  return {.keycode = kKeycodeA,
          .keysym = 0x61,
          .logical_key = kLogicalKeyA,
          .character = 'a'};
}

KeyboardKey ShiftLeft() {
  return {.keycode = kKeycodeShiftLeft,
          .keysym = 0xffe1,
          .logical_key = kLogicalShiftLeft};
}

class KeyboardManagerTest : public ::testing::Test {
 protected:
  KeyboardManagerTest()
      : manager_(&messenger_, [this](const FlutterKeyEvent& event) {
          events_.push_back(event);
        }) {}

  // Decodes the |index|th message sent to the framework.
  std::unique_ptr<rapidjson::Document> SentJson(size_t index) {
    const std::vector<uint8_t>& message =
        messenger_.sent_messages[index].second;
    return JsonMessageCodec::GetInstance().DecodeMessage(message);
  }

  // Calls |method| on the flutter/keyboard channel, returning the response.
  std::vector<uint8_t> CallKeyboardMethod(const std::string& method) {
    MethodCall<EncodableValue> call(method, nullptr);
    return messenger_.Receive(
        "flutter/keyboard",
        *StandardMethodCodec::GetInstance().EncodeMethodCall(call));
  }

  FakePlatformMessenger messenger_;
  std::vector<FlutterKeyEvent> events_;
  KeyboardManager manager_;
};

}  // namespace

TEST_F(KeyboardManagerTest, SendsKeyEventAndChannelMessage) {
  manager_.OnKey(1000, KeyA(), KeyAction::kDown, kMod4Mask);

  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].type, kFlutterKeyEventTypeDown);
  EXPECT_EQ(events_[0].physical, kPhysicalKeyA);
  EXPECT_EQ(events_[0].logical, kLogicalKeyA);

  ASSERT_EQ(messenger_.sent_messages.size(), 1u);
  EXPECT_EQ(messenger_.sent_messages[0].first, "flutter/keyevent");
  auto message = SentJson(0);
  ASSERT_NE(message, nullptr);
  EXPECT_STREQ((*message)["type"].GetString(), "keydown");
  EXPECT_STREQ((*message)["keymap"].GetString(), "linux");
  EXPECT_STREQ((*message)["toolkit"].GetString(), "gtk");
  EXPECT_EQ((*message)["scanCode"].GetInt(), static_cast<int>(kKeycodeA));
  EXPECT_EQ((*message)["keyCode"].GetInt(), 0x61);
  EXPECT_EQ((*message)["modifiers"].GetUint(), kMod4Mask | kGdkSuperMask);
  EXPECT_EQ((*message)["unicodeScalarValues"].GetInt(), 'a');

  manager_.OnKey(2000, ShiftLeft(), KeyAction::kUp, 0);
  ASSERT_EQ(events_.size(), 2u);
  ASSERT_EQ(messenger_.sent_messages.size(), 2u);
  auto up_message = SentJson(1);
  ASSERT_NE(up_message, nullptr);
  EXPECT_STREQ((*up_message)["type"].GetString(), "keyup");
  EXPECT_EQ((*up_message)["modifiers"].GetUint(), 0u);
  EXPECT_FALSE(up_message->HasMember("unicodeScalarValues"));
}

TEST_F(KeyboardManagerTest, EnterAndLeaveSyncPressedKeys) {
  manager_.OnKeyboardEnter(1000, {ShiftLeft()});
  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].type, kFlutterKeyEventTypeDown);
  EXPECT_EQ(events_[0].physical, kPhysicalShiftLeft);
  EXPECT_TRUE(events_[0].synthesized);

  manager_.OnKeyboardLeave(2000);
  ASSERT_EQ(events_.size(), 2u);
  EXPECT_EQ(events_[1].type, kFlutterKeyEventTypeUp);
  EXPECT_EQ(events_[1].physical, kPhysicalShiftLeft);
  EXPECT_TRUE(events_[1].synthesized);

  // Synthesized events are not sent on the channel.
  EXPECT_TRUE(messenger_.sent_messages.empty());
}

TEST_F(KeyboardManagerTest, GetKeyboardState) {
  manager_.OnKeyboardEnter(1000, {ShiftLeft()});

  std::vector<uint8_t> response = CallKeyboardMethod("getKeyboardState");
  EncodableMap expected = {
      {EncodableValue(static_cast<int64_t>(kPhysicalShiftLeft)),
       EncodableValue(static_cast<int64_t>(kLogicalShiftLeft))}};
  EncodableValue result(expected);
  EXPECT_EQ(response,
            *StandardMethodCodec::GetInstance().EncodeSuccessEnvelope(&result));
}

TEST_F(KeyboardManagerTest, UnknownKeyboardMethod) {
  EXPECT_TRUE(CallKeyboardMethod("foo").empty());
}

}  // namespace testing
}  // namespace flutter
