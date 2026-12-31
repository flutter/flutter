// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Checks that a compile's arguments reach the compiler whole when a
// response file carries them: defines with a space, a double quote, a
// backslash and a single quote in them, the characters Bazel writes behind
// a backslash into the file (toolchains/windows_toolchain.bzl). The compile
// is most of the test: each define is checked where the compiler has it, so
// a define cut at a space does not get as far as a program.

#include <cstring>

#include "gtest/gtest.h"

#if !defined(FLUTTER_RESPONSE_FILE_WORDS) ||     \
    !defined(FLUTTER_RESPONSE_FILE_LIST) ||      \
    !defined(FLUTTER_RESPONSE_FILE_BACKSLASH) || \
    !defined(FLUTTER_RESPONSE_FILE_QUOTE)
#error "the target's defines did not arrive"
#endif

namespace {

// A string of two words: the space and the two double quotes.
static_assert(sizeof(FLUTTER_RESPONSE_FILE_WORDS) == sizeof("two words"),
              "a define with a space in it was cut short");

// A braced list, as ANGLE's Direct3D backend defines its DLL names.
constexpr int kList[] = FLUTTER_RESPONSE_FILE_LIST;
static_assert(sizeof(kList) / sizeof(kList[0]) == 3,
              "a braced list with spaces lost an element");
static_assert(kList[0] == 1 && kList[1] == 2 && kList[2] == 3,
              "a braced list with spaces changed");

// Character literals: the backslash, and the single quote.
static_assert(FLUTTER_RESPONSE_FILE_BACKSLASH == 92,
              "a define with a backslash in it changed");
static_assert(FLUTTER_RESPONSE_FILE_QUOTE == 39,
              "a define with a single quote in it changed");

TEST(WindowsResponseFile, ArgumentsArriveWhole) {
  EXPECT_STREQ("two words", FLUTTER_RESPONSE_FILE_WORDS);
  EXPECT_EQ(6, kList[0] + kList[1] + kList[2]);
  EXPECT_EQ('\\', FLUTTER_RESPONSE_FILE_BACKSLASH);
  EXPECT_EQ('\'', FLUTTER_RESPONSE_FILE_QUOTE);
}

}  // namespace
