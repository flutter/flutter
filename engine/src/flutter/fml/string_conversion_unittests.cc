// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/fml/string_conversion.h"

#include "gtest/gtest.h"

namespace fml {
namespace testing {

TEST(StringConversion, Utf16ToUtf16Empty) {
  EXPECT_EQ(Utf8ToUtf16(""), u"");
}

TEST(StringConversion, Utf8ToUtf16Ascii) {
  EXPECT_EQ(Utf8ToUtf16("abc123"), u"abc123");
}

TEST(StringConversion, Utf8ToUtf16Unicode) {
  EXPECT_EQ(Utf8ToUtf16("\xe2\x98\x83"), u"\x2603");
}

TEST(StringConversion, Utf16ToUtf8Empty) {
  EXPECT_EQ(Utf16ToUtf8(u""), "");
}

TEST(StringConversion, Utf16ToUtf8Ascii) {
  EXPECT_EQ(Utf16ToUtf8(u"abc123"), "abc123");
}

TEST(StringConversion, Utf16ToUtf8Unicode) {
  EXPECT_EQ(Utf16ToUtf8(u"\x2603"), "\xe2\x98\x83");
}

TEST(StringConversion, PathToUtf8) {
  EXPECT_EQ(PathToUtf8(std::filesystem::path("abc")), "abc");
  EXPECT_EQ(PathToUtf8(std::filesystem::path(u"\x2603")), "\xe2\x98\x83");
}

// Well-formed input, including the BMP edges around the surrogate block
TEST(StringConversion, IsValidUtf16ValidSequences) {
  EXPECT_TRUE(IsValidUtf16(u""));
  EXPECT_TRUE(IsValidUtf16(u"Hello World"));
  EXPECT_TRUE(IsValidUtf16(u"\u2603\u4E2D\u0430"));
  EXPECT_TRUE(IsValidUtf16(u"\U0001F600"));
  EXPECT_TRUE(IsValidUtf16(u"abc\U0001F600def"));
  EXPECT_TRUE(IsValidUtf16(std::u16string{0xD7FF}));
  EXPECT_TRUE(IsValidUtf16(std::u16string{0xD800, 0xDC00}));
  EXPECT_TRUE(IsValidUtf16(std::u16string{0xD83D, 0xDE00}));
  EXPECT_TRUE(IsValidUtf16(std::u16string{0xDBFF, 0xDFFF}));
  EXPECT_TRUE(IsValidUtf16(std::u16string{0xE000}));
  EXPECT_TRUE(IsValidUtf16(std::u16string{u'a', 0x0000, u'b'}));
}

// Lone, reversed, or doubled surrogates must be rejected
TEST(StringConversion, IsValidUtf16InvalidSequences) {
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xD800}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xD800, u'a'}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xD800, 0xD800}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xDC00}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xDC00, u'b'}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xDC00, 0xD800}));
  EXPECT_FALSE(IsValidUtf16(std::u16string{0xD800, 0xD83D, 0xDE00}));
  // The check covers the whole length, not just up to an embedded NUL
  EXPECT_FALSE(IsValidUtf16(std::u16string{u'a', 0x0000, 0xD800}));
}

// Spot checks for builds without ICU; the exhaustive check against ICU is in
// string_conversion_icu_unittests.cc
TEST(StringConversion, IsEmojiClassification) {
  EXPECT_TRUE(IsEmoji(0x1F600));
  EXPECT_TRUE(IsEmoji(0x1F389));
  EXPECT_TRUE(IsEmoji(0x2764));
  EXPECT_TRUE(IsEmoji(0x1F44D));
  EXPECT_TRUE(IsEmoji(0x00A9));
  EXPECT_TRUE(IsEmoji(0x00AE));
  EXPECT_TRUE(IsEmoji('#'));
  EXPECT_TRUE(IsEmoji('*'));
  EXPECT_TRUE(IsEmoji('5'));
  EXPECT_TRUE(IsEmoji(0x1F004));
  EXPECT_TRUE(IsEmoji(0x1FAF8));

  EXPECT_FALSE(IsEmoji('a'));
  EXPECT_FALSE(IsEmoji('Z'));
  EXPECT_FALSE(IsEmoji(' '));
  EXPECT_FALSE(IsEmoji(0x044F));
  EXPECT_FALSE(IsEmoji(0x4E2D));
  EXPECT_FALSE(IsEmoji(0x0024));
  // Gaps inside emoji blocks: symbols without the Emoji property
  EXPECT_FALSE(IsEmoji(0x2605));
  EXPECT_FALSE(IsEmoji(0x1F000));
  EXPECT_FALSE(IsEmoji(0x1FAF9));
  EXPECT_FALSE(IsEmoji(0x10FFFF));
}

}  // namespace testing
}  // namespace fml
