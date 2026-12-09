// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_keyboard_layout.h"

#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

class FlKeyboardLayoutTest : public flutter::testing::LinuxTest {
 protected:
  void SetUp() override { layout = fl_keyboard_layout_new(); }

  ~FlKeyboardLayoutTest() { g_clear_object(&layout); }

  FlKeyboardLayout* layout = nullptr;
};

TEST_F(FlKeyboardLayoutTest, SetLogicalKey) {
  EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, 0, 42),
            static_cast<uint64_t>(0));

  fl_keyboard_layout_set_logical_key(layout, 0, 42, 1234);

  EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, 0, 42),
            static_cast<uint64_t>(1234));
}

TEST_F(FlKeyboardLayoutTest, MaxValues) {
  EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, 255, 127),
            static_cast<uint64_t>(0));

  fl_keyboard_layout_set_logical_key(layout, 255, 127, 12345678);

  EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, 255, 127),
            static_cast<uint64_t>(12345678));
}

TEST_F(FlKeyboardLayoutTest, HasGroup) {
  EXPECT_FALSE(fl_keyboard_layout_has_group(layout, 42));

  fl_keyboard_layout_set_logical_key(layout, 42, 11, 22);

  EXPECT_TRUE(fl_keyboard_layout_has_group(layout, 42));
}

// Checks that logical keys are returned as they were set.
TEST_F(FlKeyboardLayoutTest, LogicalKeyValues) {
  struct Case {
    const char* description;
    uint8_t group;
    uint16_t keycode;
    uint64_t logical_key;
    uint64_t expected;
  };
  const Case cases[] = {
      {"positive: ordinary key", 0, 38, 'a', 'a'},
      {"negative: keycode past the end of the layout", 0, 128, 'b', 0},
      {"boundary: last keycode in the layout", 0, 127, 'c', 'c'},
      {"boundary: largest signed 32 bit value", 0, 1, 0x7fffffff, 0x7fffffff},
      {"boundary: smallest value with bit 31 set", 0, 2, 0x80000000,
       0x80000000},
      {"boundary: smallest value with bit 32 set", 0, 3, 0x100000000,
       0x100000000},
      {"boundary: largest 64 bit value", 0, 4, UINT64_MAX, UINT64_MAX},
      {"corner: IntlBackslash, which is above 32 bits", 0, 94, 0x200000020,
       0x200000020},
      {"corner: keycode already used in another group", 1, 94, 'd', 'd'},
  };

  for (const Case& c : cases) {
    fl_keyboard_layout_set_logical_key(layout, c.group, c.keycode,
                                       c.logical_key);
  }
  for (const Case& c : cases) {
    EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, c.group, c.keycode),
              c.expected)
        << c.description;
  }
}
