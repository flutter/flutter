// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_MAPPING_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_MAPPING_H_

#include <cstdint>
#include <unordered_map>

namespace flutter {

// Maps XKB keycodes to Flutter physical keys.
extern const std::unordered_map<uint32_t, uint64_t> kXkbKeycodeToPhysicalKey;

// Maps XKB keysyms to Flutter logical keys, for keys that don't produce a
// printable character.
extern const std::unordered_map<uint32_t, uint64_t> kKeysymToLogicalKey;

// The bits of a logical key that hold its value within its plane.
extern const uint64_t kValueMask;

// The plane of logical keys that are Unicode characters.
extern const uint64_t kUnicodePlane;

// The plane of logical keys that are keysyms Flutter doesn't recognize.
extern const uint64_t kLinuxPlane;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_KEY_MAPPING_H_
