// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_KEYCODEMAP_INTERNAL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_KEYCODEMAP_INTERNAL_H_

#import <Cocoa/Cocoa.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <cinttypes>
#include <vector>

namespace flutter {

/**
 * Maps macOS-specific key code values representing |PhysicalKeyboardKey|.
 *
 * MacOS doesn't provide a scan code, but a virtual keycode to represent a physical key.
 */
extern const NSDictionary* keyCodeToPhysicalKey;

/**
 * A map from macOS key codes to Flutter's logical key values.
 *
 * This is used to derive logical keys that can't or shouldn't be derived from
 * |charactersIgnoringModifiers|.
 */
extern const NSDictionary* keyCodeToLogicalKey;

// Several mask constants. See KeyCodeMap.g.mm for their descriptions.

/**
 * Mask for the 32-bit value portion of the key code.
 */
extern const uint64_t kValueMask;

/**
 * The plane value for keys which have a Unicode representation.
 */
extern const uint64_t kUnicodePlane;

/**
 * The plane value for the private keys defined by the macOS embedding.
 */
extern const uint64_t kMacosPlane;

/**
 * Map |NSEvent.keyCode| to its corresponding bitmask of NSEventModifierFlags.
 *
 * This does not include CapsLock, for it is handled specially.
 */
extern const NSDictionary* keyCodeToModifierFlag;

/**
 * Map a bit of bitmask of NSEventModifierFlags to its corresponding
 * |NSEvent.keyCode|.
 *
 * This does not include CapsLock, for it is handled specially.
 */
extern const NSDictionary* modifierFlagToKeyCode;

/**
 * The physical key for CapsLock, which needs special handling.
 */
extern const uint64_t kCapsLockPhysicalKey;

/**
 * The logical key for CapsLock, which needs special handling.
 */
extern const uint64_t kCapsLockLogicalKey;

/**
 * Bits in |NSEvent.modifierFlags| indicating whether a modifier key is pressed.
 *
 * These device-dependent masks from <IOKit/hidsystem/IOLLEvent.h> distinguish
 * one-sided modifier keys (such as ShiftLeft or ControlRight) from the general
 * combined modifier state (such as Shift or Control).
 */
typedef enum {
  kModifierFlagControlLeft = NX_DEVICELCTLKEYMASK,   // 0x0001
  kModifierFlagShiftLeft = NX_DEVICELSHIFTKEYMASK,   // 0x0002
  kModifierFlagShiftRight = NX_DEVICERSHIFTKEYMASK,  // 0x0004
  kModifierFlagMetaLeft = NX_DEVICELCMDKEYMASK,      // 0x0008
  kModifierFlagMetaRight = NX_DEVICERCMDKEYMASK,     // 0x0010
  kModifierFlagAltLeft = NX_DEVICELALTKEYMASK,       // 0x0020
  kModifierFlagAltRight = NX_DEVICERALTKEYMASK,      // 0x0040
  kModifierFlagControlRight = NX_DEVICERCTLKEYMASK,  // 0x2000
} ModifierFlag;

/**
 * A character that Flutter wants to derive layout for, and guides on how to
 * derive it.
 */
typedef struct {
  // The key code for a key that prints `keyChar` in the US keyboard layout.
  uint16_t keyCode;

  // The printable string to derive logical key for.
  uint64_t keyChar;

  // If the goal is mandatory, the keyboard manager will make sure to find a
  // logical key for this character, falling back to the US keyboard layout.
  bool mandatory;
} LayoutGoal;

/**
 * All keys that Flutter wants to derive layout for, and guides on how to derive
 * them.
 */
extern const std::vector<LayoutGoal> kLayoutGoals;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_KEYCODEMAP_INTERNAL_H_
