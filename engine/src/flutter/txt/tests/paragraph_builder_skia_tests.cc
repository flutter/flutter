// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "gtest/gtest.h"

#include <sstream>

#include "skia/paragraph_builder_skia.h"
#include "txt/paragraph_style.h"

namespace txt {

class SkiaParagraphBuilderTests : public ::testing::Test {
 public:
  SkiaParagraphBuilderTests() {}

  void SetUp() override {}
};

TEST_F(SkiaParagraphBuilderTests, ParagraphStrutStyle) {
  ParagraphStyle style = ParagraphStyle();
  auto collection = std::make_shared<FontCollection>();
  auto builder = ParagraphBuilderSkia(style, collection, false);

  auto strut_style = builder.TxtToSkia(style).getStrutStyle();
  ASSERT_FALSE(strut_style.getHalfLeading());

  style.strut_half_leading = true;
  strut_style = builder.TxtToSkia(style).getStrutStyle();
  ASSERT_TRUE(strut_style.getHalfLeading());
}

TEST_F(SkiaParagraphBuilderTests, RenderSoftHyphensEnabled) {
  ParagraphStyle style = ParagraphStyle();
  auto collection = std::make_shared<FontCollection>();
  auto builder = ParagraphBuilderSkia(style, collection, false);

  // Defaults to rendering the soft hyphen glyph (Hyphens.manual).
  ASSERT_TRUE(builder.TxtToSkia(style).getRenderSoftHyphens());

  // Hyphens.hidden suppresses the soft hyphen glyph.
  style.render_soft_hyphens = false;
  ASSERT_FALSE(builder.TxtToSkia(style).getRenderSoftHyphens());
}

TEST_F(SkiaParagraphBuilderTests, SoftHyphenString) {
  ParagraphStyle style = ParagraphStyle();
  auto collection = std::make_shared<FontCollection>();
  auto builder = ParagraphBuilderSkia(style, collection, false);

  // Unset keeps Skia's default hyphen.
  ASSERT_EQ(builder.TxtToSkia(style).getSoftHyphenString(), SkString("-"));

  style.soft_hyphen_string = u"\u2010";
  ASSERT_EQ(builder.TxtToSkia(style).getSoftHyphenString(), SkString("\u2010"));

  // The empty string is passed through and draws nothing.
  style.soft_hyphen_string = u"";
  ASSERT_EQ(builder.TxtToSkia(style).getSoftHyphenString(), SkString(""));
}

TEST_F(SkiaParagraphBuilderTests, AppleUnicodeSelection) {
  ParagraphStyle style = ParagraphStyle();
  ASSERT_FALSE(style.enable_skunicode_apple);

#if defined(SK_UNICODE_APPLE_IMPLEMENTATION) && \
    !defined(SK_UNICODE_ICU_IMPLEMENTATION)
  ASSERT_TRUE(ParagraphBuilderSkia::ShouldUseAppleUnicode(style));
#elif defined(SK_UNICODE_APPLE_IMPLEMENTATION)
  ASSERT_FALSE(ParagraphBuilderSkia::ShouldUseAppleUnicode(style));

  // Enabling SkUnicode_apple on its own selects Apple Unicode.
  style.enable_skunicode_apple = true;
  ASSERT_TRUE(ParagraphBuilderSkia::ShouldUseAppleUnicode(style));
#else
  ASSERT_FALSE(ParagraphBuilderSkia::ShouldUseAppleUnicode(style));

  // Ignored on non-Apple platforms.
  style.enable_skunicode_apple = true;
  ASSERT_FALSE(ParagraphBuilderSkia::ShouldUseAppleUnicode(style));
#endif
}

#if defined(SK_UNICODE_APPLE_IMPLEMENTATION)
TEST_F(SkiaParagraphBuilderTests, SkUnicodeAppleStandaloneWithHarfBuzzLayout) {
  auto collection = std::make_shared<FontCollection>();
  collection->SetupDefaultFontManager(0);

  auto measure_apple_ui_font = [&](bool enable_skunicode_apple,
                                   double font_size) {
    ParagraphStyle style;
    style.enable_skunicode_apple = enable_skunicode_apple;
    TextStyle text_style;
    text_style.font_families = {".AppleSystemUIFont"};
    text_style.font_size = font_size;

    ParagraphBuilderSkia builder(style, collection, /*impeller_enabled=*/true);
    builder.PushStyle(text_style);
    builder.AddText(u"DynamicTrackingTest Hello World");
    builder.Pop();
    auto paragraph = builder.Build();
    paragraph->Layout(2000.0);
    return paragraph->GetLongestLine();
  };

  // Standalone SkUnicode_apple keeps HarfBuzz shaping (matching default
  // HarfBuzz + ICU width).
  const double hb_icu_48 = measure_apple_ui_font(false, 48.0);
  const double hb_apple_48 = measure_apple_ui_font(true, 48.0);
  EXPECT_NEAR(hb_apple_48, hb_icu_48, 0.01);

  // Verify standalone SkUnicode_apple preserves a leading UTF-8 U+FEFF and
  // computes word boundaries accurately with HarfBuzz shaping.
  ParagraphStyle bom_style;
  bom_style.enable_skunicode_apple = true;
  TextStyle bom_text_style;
  bom_text_style.font_families = {"Helvetica"};
  bom_text_style.font_size = 16.0;

  ParagraphBuilderSkia bom_builder(bom_style, collection,
                                   /*impeller_enabled=*/true);
  bom_builder.PushStyle(bom_text_style);
  constexpr std::string_view kBomText = "\xEF\xBB\xBFHello World";
  bom_builder.AddText(reinterpret_cast<const uint8_t*>(kBomText.data()),
                      kBomText.size());
  bom_builder.Pop();
  auto bom_paragraph = bom_builder.Build();
  bom_paragraph->Layout(1000.0);

  EXPECT_GT(bom_paragraph->GetLongestLine(), 0.0);
  EXPECT_EQ(bom_paragraph->GetWordBoundary(1), Paragraph::Range<size_t>(1, 6));
}
#endif  // defined(SK_UNICODE_APPLE_IMPLEMENTATION)
}  // namespace txt
