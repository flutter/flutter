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

TEST(StringConversion, SurrogatePairsRoundTrip) {
  const std::u16string utf16 = u"a\xD83D\xDE00\x05D0\xDBFF\xDFFF";
  const std::string utf8 = "a\xF0\x9F\x98\x80\xD7\x90\xF4\x8F\xBF\xBF";
  EXPECT_EQ(Utf16ToUtf8(utf16), utf8);
  EXPECT_EQ(Utf8ToUtf16(utf8), utf16);
}

TEST(StringConversion, Utf16ToUtf8ReplacesUnpairedSurrogates) {
  EXPECT_EQ(Utf16ToUtf8(u"\xD83D"), "\xEF\xBF\xBD");
  EXPECT_EQ(Utf16ToUtf8(u"\xDE00"), "\xEF\xBF\xBD");
  // A pair split by a typed character.
  EXPECT_EQ(Utf16ToUtf8(u"\xD83D\x05D0\xDE00"),
            "\xEF\xBF\xBD\xD7\x90\xEF\xBF\xBD");
  EXPECT_EQ(Utf16ToUtf8(u"\xD83D\xD83D\xDE00"), "\xEF\xBF\xBD\xF0\x9F\x98\x80");
}

TEST(StringConversion, Utf8ToUtf16ReplacesIllFormedSequences) {
  // A stray continuation byte, a truncated sequence, an overlong form, an
  // encoded surrogate, and a value above U+10FFFF.
  EXPECT_EQ(Utf8ToUtf16("\x80"), u"\xFFFD");
  EXPECT_EQ(Utf8ToUtf16("\xF0\x9F\x98"), u"\xFFFD");
  EXPECT_EQ(Utf8ToUtf16("\xE2\x98z"), u"\xFFFDz");
  EXPECT_EQ(Utf8ToUtf16("\xC0\x80"), u"\xFFFD\xFFFD");
  EXPECT_EQ(Utf8ToUtf16("\xED\xA0\x80"), u"\xFFFD\xFFFD\xFFFD");
  EXPECT_EQ(Utf8ToUtf16("\xF4\x90\x80\x80"), u"\xFFFD\xFFFD\xFFFD\xFFFD");
}

TEST(StringConversion, ConvertsTheWholeView) {
  EXPECT_EQ(Utf16ToUtf8(std::u16string_view(u"abcdef", 3)), "abc");
  EXPECT_EQ(Utf8ToUtf16(std::string_view("abcdef", 3)), u"abc");
  EXPECT_EQ(Utf16ToUtf8(std::u16string_view(u"a\0b", 3)),
            std::string("a\0b", 3));
  EXPECT_EQ(Utf8ToUtf16(std::string_view("a\0b", 3)),
            std::u16string(u"a\0b", 3));
}

TEST(StringConversion, PathToUtf8) {
  EXPECT_EQ(PathToUtf8(std::filesystem::path("abc")), "abc");
  EXPECT_EQ(PathToUtf8(std::filesystem::path(u"\x2603")), "\xe2\x98\x83");
}

}  // namespace testing
}  // namespace fml
