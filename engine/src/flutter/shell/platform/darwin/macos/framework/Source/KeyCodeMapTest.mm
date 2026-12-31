// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "KeyCodeMap_Internal.h"

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/testing/testing.h"
#include "third_party/googletest/googletest/include/gtest/gtest.h"

FLUTTER_ASSERT_ARC

namespace flutter {

bool operator==(const LayoutGoal& a, const LayoutGoal& b) {
  return a.keyCode == b.keyCode && a.keyChar == b.keyChar && a.mandatory == b.mandatory;
}

namespace testing {

// Spot check some expected values so that we know that some classes of key
// aren't excluded.
TEST(KeyMappingTest, HasExpectedValues) {
  // Has Space
  EXPECT_NE(std::find(kLayoutGoals.begin(), kLayoutGoals.end(), LayoutGoal{0x31, 0x20, false}),
            kLayoutGoals.end());
  // Has Digit0
  EXPECT_NE(std::find(kLayoutGoals.begin(), kLayoutGoals.end(), LayoutGoal{0x1d, 0x30, true}),
            kLayoutGoals.end());
  // Has KeyA
  EXPECT_NE(std::find(kLayoutGoals.begin(), kLayoutGoals.end(), LayoutGoal{0x00, 0x61, true}),
            kLayoutGoals.end());
  // Has Equal
  EXPECT_NE(std::find(kLayoutGoals.begin(), kLayoutGoals.end(), LayoutGoal{0x18, 0x3d, false}),
            kLayoutGoals.end());
  // Has IntlBackslash
  EXPECT_NE(
      std::find(kLayoutGoals.begin(), kLayoutGoals.end(), LayoutGoal{0x0a, 0x200000020, false}),
      kLayoutGoals.end());
}

TEST(KeyMappingTest, ModifierFlagsMatchIOKitMasks) {
  EXPECT_EQ(kModifierFlagControlLeft, 0x0001);
  EXPECT_EQ(kModifierFlagShiftLeft, 0x0002);
  EXPECT_EQ(kModifierFlagShiftRight, 0x0004);
  EXPECT_EQ(kModifierFlagMetaLeft, 0x0008);
  EXPECT_EQ(kModifierFlagMetaRight, 0x0010);
  EXPECT_EQ(kModifierFlagAltLeft, 0x0020);
  EXPECT_EQ(kModifierFlagAltRight, 0x0040);
  EXPECT_EQ(kModifierFlagControlRight, 0x2000);

  EXPECT_EQ([keyCodeToModifierFlag count], 8u);
  EXPECT_EQ([modifierFlagToKeyCode count], 8u);
  for (NSNumber* keyCode in keyCodeToModifierFlag) {
    NSNumber* flag = keyCodeToModifierFlag[keyCode];
    ASSERT_NE(flag, nil);
    EXPECT_TRUE([modifierFlagToKeyCode[flag] isEqualToNumber:keyCode]);
  }
  EXPECT_EQ([keyCodeToModifierFlag[@0x3b] unsignedLongValue],
            static_cast<NSUInteger>(kModifierFlagControlLeft));
  EXPECT_EQ([keyCodeToModifierFlag[@0x3e] unsignedLongValue],
            static_cast<NSUInteger>(kModifierFlagControlRight));
}
}  // namespace testing
}  // namespace flutter
