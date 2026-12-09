// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_TEST_KEYMAP_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_TEST_KEYMAP_H_

#include <cstdint>

namespace flutter {
namespace testing {

// An XKB keymap with the A and left Shift keys of the US layout.
constexpr char kTestKeymap[] = R"(xkb_keymap {
  xkb_keycodes {
    minimum = 8;
    maximum = 255;
    <AC01> = 38;
    <LFSH> = 50;
  };
  xkb_types {
    type "ONE_LEVEL" {
      modifiers = none;
      level_name[Level1] = "Any";
    };
    type "ALPHABETIC" {
      modifiers = Shift;
      map[Shift] = Level2;
      level_name[Level1] = "Base";
      level_name[Level2] = "Caps";
    };
  };
  xkb_compatibility {
    interpret Shift_L {
      action = SetMods(modifiers = Shift);
    };
  };
  xkb_symbols {
    key <AC01> { type = "ALPHABETIC", [ a, A ] };
    key <LFSH> { [ Shift_L ] };
    modifier_map Shift { <LFSH> };
  };
};
)";

// The XKB keycodes of the keys in kTestKeymap.
constexpr uint32_t kTestKeycodeA = 38;
constexpr uint32_t kTestKeycodeShiftLeft = 50;

}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_TEST_KEYMAP_H_
