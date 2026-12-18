// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_keyboard_layout.h"

#include <ostream>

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

struct LogicalKeyCase {
  const char* description;
  uint8_t group;
  uint16_t keycode;
  uint64_t logical_key;
  uint64_t expected;
};

// Prints the description in place of the bytes of the struct when a case
// fails.
void PrintTo(const LogicalKeyCase& c, std::ostream* os) {
  *os << c.description;
}

class FlKeyboardLayoutLogicalKeyTest
    : public FlKeyboardLayoutTest,
      public ::testing::WithParamInterface<LogicalKeyCase> {};

// Checks that a logical key is returned as it was set.
TEST_P(FlKeyboardLayoutLogicalKeyTest, RoundTrip) {
  const LogicalKeyCase& c = GetParam();

  fl_keyboard_layout_set_logical_key(layout, c.group, c.keycode, c.logical_key);

  EXPECT_EQ(fl_keyboard_layout_get_logical_key(layout, c.group, c.keycode),
            c.expected);
}

INSTANTIATE_TEST_SUITE_P(
    FlKeyboardLayoutTest,
    FlKeyboardLayoutLogicalKeyTest,
    ::testing::Values(
        LogicalKeyCase{"PositiveOrdinaryKey", 0, 38, 'a', 'a'},
        LogicalKeyCase{"PositiveSecondGroup", 1, 94, 'd', 'd'},
        LogicalKeyCase{"NegativeKeycodePastEndOfLayout", 0, 128, 'b', 0},
        LogicalKeyCase{"BoundaryLastKeycodeInLayout", 0, 127, 'c', 'c'},
        LogicalKeyCase{"BoundaryLargestSigned32BitValue", 0, 1, 0x7fffffff,
                       0x7fffffff},
        LogicalKeyCase{"BoundarySmallestValueWithBit31Set", 0, 2, 0x80000000,
                       0x80000000},
        LogicalKeyCase{"BoundarySmallestValueWithBit32Set", 0, 3, 0x100000000,
                       0x100000000},
        LogicalKeyCase{"BoundaryLargest64BitValue", 0, 4, UINT64_MAX,
                       UINT64_MAX},
        LogicalKeyCase{"CornerIntlBackslashAbove32Bits", 0, 94, 0x200000020,
                       0x200000020}),
    [](const ::testing::TestParamInfo<LogicalKeyCase>& info) {
      return info.param.description;
    });
