// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <ios>

#include "flutter/fml/icu_util.h"
#include "flutter/fml/string_conversion.h"
#include "gtest/gtest.h"
#include "third_party/icu/source/common/unicode/uchar.h"

namespace fml {
namespace testing {

// IsEmoji replaces ICU's UCHAR_EMOJI where ICU is not linked; it must agree
// with the bundled ICU on every code point, including unassigned ones
TEST(StringConversion, IsEmojiMatchesIcuForAllCodePoints) {
  // Emoji properties live in icudtl.dat (uemoji.icu), copied next to the
  // test executable; a relative path is resolved against its directory
  fml::icu::InitializeICU("icudtl.dat");
  for (UChar32 c = 0; c <= 0x10FFFF; ++c) {
    ASSERT_EQ(IsEmoji(c),
              static_cast<bool>(u_hasBinaryProperty(c, UCHAR_EMOJI)))
        << "code point 0x" << std::hex << c;
  }
}

}  // namespace testing
}  // namespace fml
