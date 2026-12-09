// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/key_event_converter.h"

#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "flutter/shell/platform/linux_next/testing/test_keymap.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

constexpr uint32_t kKeysymA = 0x61;
constexpr uint32_t kKeysymShiftA = 0x41;
constexpr uint32_t kKeysymShiftLeft = 0xffe1;

constexpr uint32_t kShiftMask = 1 << 0;

constexpr uint64_t kPhysicalKeyA = 0x00070004;
constexpr uint64_t kPhysicalShiftLeft = 0x000700e1;

constexpr uint64_t kLogicalKeyA = 0x00000000061;
constexpr uint64_t kLogicalShiftLeft = 0x00200000102;

struct RecordedEvent {
  FlutterKeyEventType type;
  uint64_t physical;
  uint64_t logical;
  std::optional<std::string> character;
  bool synthesized;
};

KeyboardKey KeyA() {
  return {.keycode = kTestKeycodeA,
          .keysym = kKeysymA,
          .logical_key = kLogicalKeyA,
          .character = 'a'};
}

KeyboardKey ShiftLeft() {
  return {.keycode = kTestKeycodeShiftLeft,
          .keysym = kKeysymShiftLeft,
          .logical_key = kLogicalShiftLeft};
}

class KeyEventConverterTest : public ::testing::Test {
 protected:
  KeyEventConverterTest()
      : converter_([this](const FlutterKeyEvent& event) {
          events_.push_back({event.type, event.physical, event.logical,
                             event.character != nullptr
                                 ? std::optional<std::string>(event.character)
                                 : std::nullopt,
                             event.synthesized});
        }) {}

  std::vector<RecordedEvent> events_;
  KeyEventConverter converter_;
};

}  // namespace

TEST(KeyEventConverterFunctionsTest, PhysicalKey) {
  EXPECT_EQ(GetPhysicalKey(kTestKeycodeA), kPhysicalKeyA);
  EXPECT_EQ(GetPhysicalKey(kTestKeycodeShiftLeft), kPhysicalShiftLeft);

  // Unknown keycodes are in the Linux plane.
  EXPECT_EQ(GetPhysicalKey(0xfff), 0x01500000fffu);
}

TEST(KeyEventConverterFunctionsTest, LogicalKey) {
  // Keysyms in the mapping table.
  EXPECT_EQ(GetLogicalKey(kKeysymShiftLeft, 0), kLogicalShiftLeft);

  // Characters use their lowercase form in the Unicode plane.
  EXPECT_EQ(GetLogicalKey(kKeysymShiftA, 'a'), kLogicalKeyA);
  EXPECT_EQ(GetLogicalKey(0x6e4, 0x444), 0x444u);

  // Other keysyms are in the Linux plane.
  EXPECT_EQ(GetLogicalKey(0x1008ff99, 0), 0x0151008ff99u);
}

TEST(KeyEventConverterFunctionsTest, CharacterToUtf8) {
  EXPECT_EQ(CharacterToUtf8('a'), "a");
  EXPECT_EQ(CharacterToUtf8(0xe9), "\xc3\xa9");
  EXPECT_EQ(CharacterToUtf8(0x20ac), "\xe2\x82\xac");
  EXPECT_EQ(CharacterToUtf8(0x1f600), "\xf0\x9f\x98\x80");
}

TEST(KeyEventConverterFunctionsTest, IsPrintable) {
  EXPECT_TRUE(IsPrintable('a'));
  EXPECT_TRUE(IsPrintable(' '));
  EXPECT_TRUE(IsPrintable(0xe9));
  EXPECT_FALSE(IsPrintable(0));
  EXPECT_FALSE(IsPrintable('\r'));
  EXPECT_FALSE(IsPrintable(0x7f));
  EXPECT_FALSE(IsPrintable(0x9f));
}

TEST(KeyEventConverterFunctionsTest, ResolveKey) {
  std::unique_ptr<XkbKeyboard> keyboard = XkbKeyboard::Create(kTestKeymap);
  ASSERT_NE(keyboard, nullptr);

  KeyboardKey key = ResolveKey(*keyboard, kTestKeycodeA);
  EXPECT_EQ(key.keycode, kTestKeycodeA);
  EXPECT_EQ(key.keysym, kKeysymA);
  EXPECT_EQ(key.logical_key, kLogicalKeyA);
  EXPECT_EQ(key.character, static_cast<uint32_t>('a'));
  EXPECT_EQ(keyboard->GetModifiers(), 0u);

  // Shifted keys keep the logical key of the unshifted key.
  keyboard->UpdateState(kShiftMask, 0, 0, 0);
  key = ResolveKey(*keyboard, kTestKeycodeA);
  EXPECT_EQ(key.keysym, kKeysymShiftA);
  EXPECT_EQ(key.logical_key, kLogicalKeyA);
  EXPECT_EQ(key.character, static_cast<uint32_t>('A'));
  EXPECT_EQ(keyboard->GetModifiers(), kShiftMask);

  key = ResolveKey(*keyboard, kTestKeycodeShiftLeft);
  EXPECT_EQ(key.keysym, kKeysymShiftLeft);
  EXPECT_EQ(key.logical_key, kLogicalShiftLeft);
  EXPECT_EQ(key.character, 0u);
}

TEST(KeyEventConverterFunctionsTest, InvalidKeymap) {
  EXPECT_EQ(XkbKeyboard::Create("invalid"), nullptr);
}

TEST_F(KeyEventConverterTest, PressAndRelease) {
  converter_.HandleKey(1000, KeyA(), KeyAction::kDown);
  EXPECT_EQ(converter_.pressed_keys().at(kPhysicalKeyA), kLogicalKeyA);

  converter_.HandleKey(2000, KeyA(), KeyAction::kUp);
  EXPECT_TRUE(converter_.pressed_keys().empty());

  ASSERT_EQ(events_.size(), 2u);
  EXPECT_EQ(events_[0].type, kFlutterKeyEventTypeDown);
  EXPECT_EQ(events_[0].physical, kPhysicalKeyA);
  EXPECT_EQ(events_[0].logical, kLogicalKeyA);
  EXPECT_EQ(events_[0].character, "a");
  EXPECT_FALSE(events_[0].synthesized);
  EXPECT_EQ(events_[1].type, kFlutterKeyEventTypeUp);
  EXPECT_EQ(events_[1].physical, kPhysicalKeyA);
  EXPECT_EQ(events_[1].logical, kLogicalKeyA);
  EXPECT_EQ(events_[1].character, std::nullopt);
}

TEST_F(KeyEventConverterTest, PressPressedKey) {
  converter_.HandleKey(1000, KeyA(), KeyAction::kDown);

  // Shift was pressed while A was held.
  KeyboardKey shifted = KeyA();
  shifted.keysym = kKeysymShiftA;
  shifted.character = 'A';
  converter_.HandleKey(2000, shifted, KeyAction::kDown);

  ASSERT_EQ(events_.size(), 2u);
  EXPECT_EQ(events_[1].type, kFlutterKeyEventTypeRepeat);
  EXPECT_EQ(events_[1].logical, kLogicalKeyA);
  EXPECT_EQ(events_[1].character, "A");
}

TEST_F(KeyEventConverterTest, ReleaseUnpressedKey) {
  converter_.HandleKey(1000, KeyA(), KeyAction::kUp);

  // An empty event is sent, as each key event must send one.
  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].physical, 0u);
  EXPECT_EQ(events_[0].logical, 0u);
}

TEST_F(KeyEventConverterTest, SyncPressedKeys) {
  converter_.HandleKey(1000, KeyA(), KeyAction::kDown);
  events_.clear();

  // Focus returns with Shift held and A released.
  converter_.SyncPressedKeys(2000, {ShiftLeft()});
  ASSERT_EQ(events_.size(), 2u);
  EXPECT_EQ(events_[0].type, kFlutterKeyEventTypeUp);
  EXPECT_EQ(events_[0].physical, kPhysicalKeyA);
  EXPECT_TRUE(events_[0].synthesized);
  EXPECT_EQ(events_[1].type, kFlutterKeyEventTypeDown);
  EXPECT_EQ(events_[1].physical, kPhysicalShiftLeft);
  EXPECT_EQ(events_[1].logical, kLogicalShiftLeft);
  EXPECT_TRUE(events_[1].synthesized);

  // Focus is lost.
  events_.clear();
  converter_.SyncPressedKeys(3000, {});
  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].type, kFlutterKeyEventTypeUp);
  EXPECT_EQ(events_[0].physical, kPhysicalShiftLeft);
  EXPECT_TRUE(converter_.pressed_keys().empty());
}

TEST(KeyEventConverterReentrancyTest, SyncPressedKeysWhileSyncing) {
  std::vector<std::pair<FlutterKeyEventType, uint64_t>> events;
  std::unique_ptr<KeyEventConverter> converter;
  bool nested = false;
  converter =
      std::make_unique<KeyEventConverter>([&](const FlutterKeyEvent& event) {
        events.emplace_back(event.type, event.physical);
        // The framework handling the event loses focus, e.g. by destroying
        // the window.
        if (event.synthesized && !nested) {
          nested = true;
          converter->SyncPressedKeys(4000, {});
        }
      });
  converter->HandleKey(1000, KeyA(), KeyAction::kDown);
  converter->HandleKey(2000, ShiftLeft(), KeyAction::kDown);
  events.clear();

  converter->SyncPressedKeys(3000, {});
  EXPECT_EQ(events, (std::vector<std::pair<FlutterKeyEventType, uint64_t>>{
                        {kFlutterKeyEventTypeUp, kPhysicalKeyA},
                        {kFlutterKeyEventTypeUp, kPhysicalShiftLeft}}));
  EXPECT_TRUE(converter->pressed_keys().empty());
}

}  // namespace testing
}  // namespace flutter
