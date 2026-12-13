// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/display_list/testing/dl_test_snippets.h"
#include "flutter/testing/testing.h"
#include "gtest/gtest.h"
#include "impeller/core/host_buffer.h"
#include "impeller/playground/playground.h"
#include "impeller/playground/playground_test.h"
#include "impeller/typographer/backends/skia/text_frame_skia.h"
#include "impeller/typographer/backends/skia/typographer_context_skia.h"
#include "impeller/typographer/font_glyph_pair.h"
#include "impeller/typographer/lazy_glyph_atlas.h"
#include "impeller/typographer/rectangle_packer.h"
#include "third_party/skia/include/core/SkFont.h"
#include "third_party/skia/include/core/SkFontMgr.h"
#include "third_party/skia/include/core/SkRect.h"
#include "third_party/skia/include/core/SkTextBlob.h"
#include "third_party/skia/include/core/SkTypeface.h"
#include "txt/platform.h"

// TODO(zanderso): https://github.com/flutter/flutter/issues/127701
// NOLINTBEGIN(bugprone-unchecked-optional-access)

namespace impeller {
namespace testing {

using TypographerTest = PlaygroundTest;
INSTANTIATE_PLAYGROUND_SUITE(TypographerTest);

static std::shared_ptr<GlyphAtlas> CreateGlyphAtlas(
    Context& context,
    const TypographerContext* typographer_context,
    HostBuffer& data_host_buffer,
    GlyphAtlas::Type type,
    const Matrix& transform,
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    const std::shared_ptr<TextFrame>& frame) {
  RenderableText render_frame{
      .text_frame = frame,
      .origin_transform = transform,
      .properties = GlyphProperties{},
  };
  return typographer_context->CreateGlyphAtlas(context, type, data_host_buffer,
                                               atlas_context, {render_frame});
}

static std::shared_ptr<GlyphAtlas> CreateGlyphAtlas(
    Context& context,
    const TypographerContext* typographer_context,
    HostBuffer& data_host_buffer,
    GlyphAtlas::Type type,
    const Matrix& transform,
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    const std::vector<std::shared_ptr<TextFrame>>& frames,
    const std::vector<GlyphProperties>& properties) {
  size_t offset = 0;
  std::vector<RenderableText> render_frames;
  render_frames.reserve(frames.size());
  for (auto& frame : frames) {
    render_frames.emplace_back(frame, transform, properties[offset++]);
  }
  return typographer_context->CreateGlyphAtlas(context, type, data_host_buffer,
                                               atlas_context, render_frames);
}

TEST_P(TypographerTest, CanConvertTextBlob) {
  SkFont font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString(
      "the quick brown fox jumped over the lazy dog.", font);
  ASSERT_TRUE(blob);
  auto frame = MakeTextFrameFromTextBlobSkia(blob);
  ASSERT_EQ(frame->GetRunCount(), 1u);
  for (const auto& run : frame->GetRuns()) {
    ASSERT_TRUE(run.IsValid());
    ASSERT_EQ(run.GetGlyphCount(), 45u);
  }
}

TEST_P(TypographerTest, CanCreateRenderContext) {
  auto context = TypographerContextSkia::Make();
  ASSERT_TRUE(context && context->IsValid());
}

TEST_P(TypographerTest, CanCreateGlyphAtlas) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("hello", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));

  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  ASSERT_EQ(atlas->GetType(), GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_EQ(atlas->GetGlyphCount(), 4llu);

  std::optional<impeller::ScaledFont> first_scaled_font;
  std::optional<impeller::SubpixelGlyph> first_glyph;
  Rect first_rect;
  atlas->IterateGlyphs([&](const ScaledFont& scaled_font,
                           const SubpixelGlyph& glyph,
                           const Rect& rect) -> bool {
    first_scaled_font = scaled_font;
    first_glyph = glyph;
    first_rect = rect;
    return false;
  });

  ASSERT_TRUE(first_scaled_font.has_value());
  ASSERT_TRUE(atlas
                  ->FindFontGlyphBounds(
                      {first_scaled_font.value(), first_glyph.value()})
                  .has_value());
}

TEST_P(TypographerTest, LazyAtlasTracksColor) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
#if FML_OS_MACOSX
  auto mapping = flutter::testing::OpenFixtureAsSkData("Apple Color Emoji.ttc");
#else
  auto mapping = flutter::testing::OpenFixtureAsSkData("NotoColorEmoji.ttf");
#endif
  ASSERT_TRUE(mapping);
  sk_sp<SkFontMgr> font_mgr = txt::GetDefaultFontManager();
  SkFont emoji_font(font_mgr->makeFromData(mapping), 50.0);
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);

  auto blob = SkTextBlob::MakeFromString("hello", sk_font);
  ASSERT_TRUE(blob);
  auto frame = MakeTextFrameFromTextBlobSkia(blob);

  ASSERT_FALSE(frame->GetAtlasType() == GlyphAtlas::Type::kColorBitmap);

  LazyGlyphAtlas lazy_atlas(TypographerContextSkia::Make());

  lazy_atlas.AddTextFrame(frame, {0, 0}, Matrix(), {});

  frame = MakeTextFrameFromTextBlobSkia(
      SkTextBlob::MakeFromString("😀 ", emoji_font));

  ASSERT_TRUE(frame->GetAtlasType() == GlyphAtlas::Type::kColorBitmap);

  lazy_atlas.AddTextFrame(frame, {0, 0}, Matrix(), {});

  // Creates different atlases for color and red bitmap.
  auto color_atlas = lazy_atlas.CreateOrGetGlyphAtlas(
      *GetContext(), *data_host_buffer, GlyphAtlas::Type::kColorBitmap);

  auto bitmap_atlas = lazy_atlas.CreateOrGetGlyphAtlas(
      *GetContext(), *data_host_buffer, GlyphAtlas::Type::kAlphaBitmap);

  ASSERT_FALSE(color_atlas == bitmap_atlas);
}

TEST_P(TypographerTest, GlyphAtlasWithOddUniqueGlyphSize) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("AGH", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);

  EXPECT_EQ(atlas->GetTexture()->GetSize().width, 4096u);
  EXPECT_EQ(atlas->GetTexture()->GetSize().height, 1024u);
}

TEST_P(TypographerTest, GlyphAtlasIsRecycledIfUnchanged) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("spooky skellingtons", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  ASSERT_EQ(atlas, atlas_context->GetGlyphAtlas());

  // now attempt to re-create an atlas with the same text blob.

  auto next_atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));
  ASSERT_EQ(atlas, next_atlas);
  ASSERT_EQ(atlas_context->GetGlyphAtlas(), atlas);
}

TEST_P(TypographerTest, GlyphAtlasWithLotsOfdUniqueGlyphSize) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_TRUE(context && context->IsValid());

  const char* test_string =
      "QWERTYUIOPASDFGHJKLZXCVBNMqewrtyuiopasdfghjklzxcvbnm,.<>[]{};':"
      "2134567890-=!@#$%^&*()_+"
      "œ∑´®†¥¨ˆøπ““‘‘åß∂ƒ©˙∆˚¬…æ≈ç√∫˜µ≤≥≥≥≥÷¡™£¢∞§¶•ªº–≠⁄€‹›ﬁﬂ‡°·‚—±Œ„´‰Á¨Ø∏”’/"
      "* Í˝ */¸˛Ç◊ı˜Â¯˘¿";

  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString(test_string, sk_font);
  ASSERT_TRUE(blob);

  size_t size_count = 8;
  std::vector<RenderableText> render_frames;
  for (size_t index = 0; index < size_count; index += 1) {
    Scalar scale = 6.0f * index / 10.0f;
    render_frames.emplace_back(MakeTextFrameFromTextBlobSkia(blob),
                               Matrix::MakeScale({scale, scale, 1.0f}),
                               GlyphProperties{});
  };
  auto atlas = context->CreateGlyphAtlas(
      *GetContext(), GlyphAtlas::Type::kAlphaBitmap, *data_host_buffer,
      atlas_context, render_frames);
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);

  std::set<uint16_t> unique_glyphs;
  std::vector<uint16_t> total_glyphs;
  atlas->IterateGlyphs([&](const ScaledFont& scaled_font,
                           const SubpixelGlyph& glyph, const Rect& rect) {
    unique_glyphs.insert(glyph.glyph.index);
    total_glyphs.push_back(glyph.glyph.index);
    return true;
  });

  // These numbers may be different due to subpixel positions.
  EXPECT_LE(unique_glyphs.size() * size_count, atlas->GetGlyphCount());
  EXPECT_EQ(total_glyphs.size(), atlas->GetGlyphCount());

  EXPECT_TRUE(atlas->GetGlyphCount() > 0);
  EXPECT_TRUE(atlas->GetTexture()->GetSize().width > 0);
  EXPECT_TRUE(atlas->GetTexture()->GetSize().height > 0);
}

TEST_P(TypographerTest, GlyphAtlasTextureIsRecycledIfUnchanged) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("spooky 1", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));
  auto old_packer = atlas_context->GetRectPacker();

  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  ASSERT_EQ(atlas, atlas_context->GetGlyphAtlas());

  auto* first_texture = atlas->GetTexture().get();

  // Now create a new glyph atlas with a nearly identical blob.

  auto blob2 = SkTextBlob::MakeFromString("spooky 2", sk_font);
  auto next_atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob2));
  ASSERT_EQ(atlas, next_atlas);
  auto* second_texture = next_atlas->GetTexture().get();

  auto new_packer = atlas_context->GetRectPacker();

  ASSERT_EQ(second_texture, first_texture);
  ASSERT_EQ(old_packer, new_packer);
}

TEST_P(TypographerTest, GlyphColorIsPartOfCacheKey) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
#if FML_OS_MACOSX
  auto mapping = flutter::testing::OpenFixtureAsSkData("Apple Color Emoji.ttc");
#else
  auto mapping = flutter::testing::OpenFixtureAsSkData("NotoColorEmoji.ttf");
#endif
  ASSERT_TRUE(mapping);
  sk_sp<SkFontMgr> font_mgr = txt::GetDefaultFontManager();
  SkFont emoji_font(font_mgr->makeFromData(mapping), 50.0);

  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kColorBitmap);

  // Create two frames with the same character and a different color, expect
  // that it adds a character.
  auto frame = MakeTextFrameFromTextBlobSkia(
      SkTextBlob::MakeFromString("😂", emoji_font));
  auto frame_2 = MakeTextFrameFromTextBlobSkia(
      SkTextBlob::MakeFromString("😂", emoji_font));
  std::vector<GlyphProperties> properties = {
      GlyphProperties{.tone_or_color = Color::Red()},
      GlyphProperties{.tone_or_color = Color::Blue()},
  };

  auto next_atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kColorBitmap, Matrix(), atlas_context,
                       {frame, frame_2}, properties);

  EXPECT_EQ(next_atlas->GetGlyphCount(), 2u);
}

TEST_P(TypographerTest, GlyphColorIsIgnoredForNonEmojiFonts) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  sk_sp<SkFontMgr> font_mgr = txt::GetDefaultFontManager();
  sk_sp<SkTypeface> typeface =
      font_mgr->matchFamilyStyle("Arial", SkFontStyle::Normal());
  SkFont sk_font(typeface, 0.5f);

  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kColorBitmap);

  // Create two frames with the same character and a different color, but as a
  // non-emoji font the text frame constructor will ignore it.
  auto frame =
      MakeTextFrameFromTextBlobSkia(SkTextBlob::MakeFromString("A", sk_font));
  auto frame_2 =
      MakeTextFrameFromTextBlobSkia(SkTextBlob::MakeFromString("A", sk_font));
  std::vector<GlyphProperties> properties = {
      GlyphProperties{},
      GlyphProperties{},
  };

  auto next_atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kColorBitmap, Matrix(), atlas_context,
                       {frame, frame_2}, properties);

  EXPECT_EQ(next_atlas->GetGlyphCount(), 1u);
}

TEST_P(TypographerTest, GlyphIsLightIsPartOfCacheKey) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);

  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob1 = SkTextBlob::MakeFromString("A", sk_font);
  auto blob2 = SkTextBlob::MakeFromString("A", sk_font);
  auto frame1 = MakeTextFrameFromTextBlobSkia(blob1);
  auto frame2 = MakeTextFrameFromTextBlobSkia(blob2);

  std::vector<GlyphProperties> properties = {
      GlyphProperties{},
      GlyphProperties{},
  };
  // One light color, one dark color
  properties[0].tone_or_color = GlyphProperties::ComputeTone(Color::Beige());
  properties[1].tone_or_color = GlyphProperties::ComputeTone(Color::Crimson());

  auto next_atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       {frame1, frame2}, properties);

#if defined(FML_OS_MACOSX)
  // On Apple platforms, they should be separated into 2 entries
  EXPECT_EQ(next_atlas->GetGlyphCount(), 2u);
#else
  // On other platforms, both are classified as "dark" (false) and share 1 entry
  EXPECT_EQ(next_atlas->GetGlyphCount(), 1u);
#endif
}

TEST_P(TypographerTest, RectanglePackerAddsNonoverlapingRectangles) {
  auto packer = RectanglePacker::Factory(200, 100);
  ASSERT_NE(packer, nullptr);
  ASSERT_EQ(packer->PercentFull(), 0);

  const SkIRect packer_area = SkIRect::MakeXYWH(0, 0, 200, 100);

  IPoint16 first_output = {-1, -1};  // Fill with sentinel values
  ASSERT_TRUE(packer->AddRect(20, 20, &first_output));
  // Make sure the rectangle is placed such that it is inside the bounds of
  // the packer's area.
  const SkIRect first_rect =
      SkIRect::MakeXYWH(first_output.x(), first_output.y(), 20, 20);
  ASSERT_TRUE(SkIRect::Intersects(packer_area, first_rect));

  // Initial area was 200 x 100 = 20_000
  // We added 20x20 = 400. 400 / 20_000 == 0.02 == 2%
  ASSERT_TRUE(flutter::testing::NumberNear(packer->PercentFull(), 0.02));

  IPoint16 second_output = {-1, -1};
  ASSERT_TRUE(packer->AddRect(140, 90, &second_output));
  const SkIRect second_rect =
      SkIRect::MakeXYWH(second_output.x(), second_output.y(), 140, 90);
  // Make sure the rectangle is placed such that it is inside the bounds of
  // the packer's area but not in the are of the first rectangle.
  ASSERT_TRUE(SkIRect::Intersects(packer_area, second_rect));
  ASSERT_FALSE(SkIRect::Intersects(first_rect, second_rect));

  // We added another 90 x 140 = 12_600 units, now taking us to 13_000
  // 13_000 / 20_000 == 0.65 == 65%
  ASSERT_TRUE(flutter::testing::NumberNear(packer->PercentFull(), 0.65));

  // There's enough area to add this rectangle, but no space big enough for
  // the 50 units of width.
  IPoint16 output{};
  ASSERT_FALSE(packer->AddRect(50, 50, &output));
  // Should be unchanged.
  ASSERT_TRUE(flutter::testing::NumberNear(packer->PercentFull(), 0.65));

  packer->Reset();
  // Should be empty now.
  ASSERT_EQ(packer->PercentFull(), 0);
}

TEST(TypographerTest, RectanglePackerFillsRows) {
  auto skyline = RectanglePacker::Factory(257, 256);

  // Fill up the first row.
  IPoint16 loc{};
  for (auto i = 0u; i < 16; i++) {
    skyline->AddRect(16, 16, &loc);
  }
  // Last rectangle still in first row.
  EXPECT_EQ(loc.x(), 256 - 16);
  EXPECT_EQ(loc.y(), 0);

  // Fill up second row.
  for (auto i = 0u; i < 16; i++) {
    skyline->AddRect(16, 16, &loc);
  }

  EXPECT_EQ(loc.x(), 256 - 16);
  EXPECT_EQ(loc.y(), 16);
}

TEST_P(TypographerTest, GlyphAtlasTextureWillGrowTilMaxTextureSize) {
  if (GetBackend() == PlaygroundBackend::kOpenGLES ||
      GetBackend() == PlaygroundBackend::kOpenGLESSDF) {
    GTEST_SKIP() << "Atlas growth isn't supported for OpenGLES currently.";
  }

  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("A", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));

  SkFont sk_font_small = flutter::testing::CreateTestFontOfSize(10);

  ISize prev_atlas_size;
  for (int i = 0; i < 100; i++) {
    SkTextBlobBuilder builder;

    auto add_char = [&](const SkFont& sk_font, char c) {
      int count = sk_font.countText(&c, 1, SkTextEncoding::kUTF8);
      auto buffer = builder.allocRunPos(sk_font, count);
      sk_font.textToGlyphs(&c, 1, SkTextEncoding::kUTF8,
                           {buffer.glyphs, count});
      sk_font.getPos({buffer.glyphs, count}, {buffer.points(), count},
                     {0, 0} /*=origin*/);
    };

    SkFont sk_font = flutter::testing::CreateTestFontOfSize(50 + i);
    add_char(sk_font, 'A');
    add_char(sk_font_small, 'B');
    auto blob = builder.make();

    Matrix transform = Matrix::MakeScale({50.0f + i, 50.0f + i, 1.0f});
    atlas =
        CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                         GlyphAtlas::Type::kAlphaBitmap, transform,
                         atlas_context, MakeTextFrameFromTextBlobSkia(blob));
    ASSERT_TRUE(!!atlas);
    ISize atlas_size = atlas->GetTexture()->GetTextureDescriptor().size;
    if (atlas_size.width < prev_atlas_size.width ||
        atlas_size.height < prev_atlas_size.height) {
      // We've triggered an atlas flush and recreate. We're done.

      // The final atlas should contain both the "A" glyph (which was not
      // present in the previous atlas) and the "B" glyph (which existed
      // in the previous atlas).
      ASSERT_EQ(atlas->GetGlyphCount(), 2u);
      return;
    }
    prev_atlas_size = atlas_size;
  }

  // We never triggered the atlas recreate after 100 text calls.
  // Either something is wrong with the atlas code or we need to fix this test.
  GTEST_FAIL() << "Test did not encounter an atlas growth situation";
}

// Regression test for https://github.com/flutter/flutter/issues/190519 and
// https://github.com/flutter/flutter/issues/197306.
//
// When the atlas fails to grow because a glyph can't fit (here, a glyph wider
// than the atlas), glyphs added on later frames must not be placed on top of
// glyphs that are already in the atlas.
TEST_P(TypographerTest, FailedAtlasGrowthDoesNotCorruptLaterGlyphs) {
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_TRUE(context && context->IsValid());

  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);

  // Frame 1: populate the atlas with a few glyphs.
  auto first_blob = SkTextBlob::MakeFromString("abc", sk_font);
  ASSERT_TRUE(first_blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(first_blob));
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  ASSERT_EQ(atlas->GetGlyphCount(), 3u);

  // Frame 2: a glyph that is wider than the atlas (4096px) at any height, so
  // the atlas can't grow to fit it. The last atlas is still used.
  SkFont huge_font = flutter::testing::CreateTestFontOfSize(200);
  auto huge_blob = SkTextBlob::MakeFromString("W", huge_font);
  ASSERT_TRUE(huge_blob);
  auto failed_atlas = CreateGlyphAtlas(
      *GetContext(), context.get(), *data_host_buffer,
      GlyphAtlas::Type::kAlphaBitmap, Matrix::MakeScale({48.0f, 48.0f, 1.0f}),
      atlas_context, MakeTextFrameFromTextBlobSkia(huge_blob));
  EXPECT_EQ(failed_atlas, atlas);
  EXPECT_EQ(failed_atlas->GetGlyphCount(), 3u);

  // Frame 3: draw glyphs that weren't in the atlas before.
  auto second_blob = SkTextBlob::MakeFromString("xyz", sk_font);
  ASSERT_TRUE(second_blob);
  atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(second_blob));
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);

  // The glyphs from frame 1 are kept, and every glyph in the atlas has its own
  // region inside the texture.
  Rect texture_bounds = Rect::MakeSize(atlas->GetTexture()->GetSize());
  std::vector<Rect> glyph_rects;
  atlas->IterateGlyphs([&](const ScaledFont& scaled_font,
                           const SubpixelGlyph& glyph, const Rect& rect) {
    glyph_rects.push_back(rect);
    return true;
  });
  EXPECT_EQ(glyph_rects.size(), 6u);
  for (size_t i = 0; i < glyph_rects.size(); i++) {
    EXPECT_TRUE(texture_bounds.Contains(glyph_rects[i]))
        << "Glyph " << glyph_rects[i] << " is outside of the atlas texture "
        << texture_bounds;
    for (size_t j = i + 1; j < glyph_rects.size(); j++) {
      EXPECT_FALSE(glyph_rects[i].IntersectsWithRect(glyph_rects[j]))
          << "Glyph " << glyph_rects[i] << " overlaps glyph " << glyph_rects[j];
    }
  }
}

TEST_P(TypographerTest, InvalidAtlasForcesRepopulation) {
  SkFont font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString(
      "the quick brown fox jumped over the lazy dog.", font);
  ASSERT_TRUE(blob);
  auto frame = MakeTextFrameFromTextBlobSkia(blob);

  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());

  auto atlas = CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                                GlyphAtlas::Type::kAlphaBitmap, Matrix(),
                                atlas_context, frame);

  auto second_context = TypographerContextSkia::Make();
  auto second_atlas_context =
      second_context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);

  EXPECT_FALSE(second_atlas_context->GetGlyphAtlas()->IsValid());

  atlas = CreateGlyphAtlas(*GetContext(), second_context.get(),
                           *data_host_buffer, GlyphAtlas::Type::kAlphaBitmap,
                           Matrix(), second_atlas_context, frame);

  EXPECT_TRUE(second_atlas_context->GetGlyphAtlas()->IsValid());
}

TEST_P(TypographerTest, ColorBitmapAtlasSkiaBitmapIsRGBA8888) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kColorBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("A", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kColorBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));

  SkImageInfo image_info = TypographerContextSkia::GetImageInfo(
      *atlas, Size{100, 100}, /*support_light_glyphs=*/false);
  EXPECT_EQ(image_info.colorType(), kRGBA_8888_SkColorType);
}

TEST_P(TypographerTest, AlphaBitmapAtlasSkiaBitmapIsA8) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("A", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));

  SkImageInfo image_info = TypographerContextSkia::GetImageInfo(
      *atlas, Size{100, 100}, /*support_light_glyphs=*/false);
  EXPECT_EQ(image_info.colorType(), kAlpha_8_SkColorType);
}

TEST_P(TypographerTest, AlphaBitmapAtlasWithLightGlyphsSkiaBitmapIsRGBA8888) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("A", sk_font);
  ASSERT_TRUE(blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));

  SkImageInfo image_info = TypographerContextSkia::GetImageInfo(
      *atlas, Size{100, 100}, /*support_light_glyphs=*/true);
  EXPECT_EQ(image_info.colorType(), kRGBA_8888_SkColorType);
}

TEST(TypographerTest, SubpixelGlyphHashIsConsistentWithEquality) {
  const Glyph glyph_a(42, Glyph::Type::kPath);
  const Glyph glyph_b(43, Glyph::Type::kPath);
  const Glyph glyph_high(0xFF42, Glyph::Type::kPath);
  const Glyph glyph_a_bitmap(42, Glyph::Type::kBitmap);

  GlyphProperties dark;
  GlyphProperties dark_copy;
  GlyphProperties light;
  light.tone_or_color = GlyphProperties::kLightTone;
  GlyphProperties light_copy;
  light_copy.tone_or_color = GlyphProperties::kLightTone;
  GlyphProperties transparent;
  transparent.tone_or_color = Color::BlackTransparent();
  GlyphProperties red;
  red.tone_or_color = Color::Red();
  GlyphProperties red_copy;
  red_copy.tone_or_color = Color::Red();
  GlyphProperties blue;
  blue.tone_or_color = Color::Blue();
  GlyphProperties stroked_default;
  stroked_default.stroke = StrokeParameters{};
  GlyphProperties stroked_neg_zero;
  stroked_neg_zero.stroke = StrokeParameters{.width = -0.0f};
  GlyphProperties stroked;
  stroked.stroke = StrokeParameters{.width = 2.0f};
  GlyphProperties stroked_copy;
  stroked_copy.stroke = StrokeParameters{.width = 2.0f};
  GlyphProperties stroked_wide;
  stroked_wide.stroke = StrokeParameters{.width = 3.0f};
  GlyphProperties stroked_round;
  stroked_round.stroke = StrokeParameters{.width = 2.0f, .cap = Cap::kRound};
  GlyphProperties stroked_bevel;
  stroked_bevel.stroke = StrokeParameters{.width = 2.0f, .join = Join::kBevel};
  GlyphProperties stroked_miter;
  stroked_miter.stroke = StrokeParameters{.width = 2.0f, .miter_limit = 8.0f};
  GlyphProperties red_stroked;
  red_stroked.tone_or_color = Color::Red();
  red_stroked.stroke = StrokeParameters{.width = 2.0f};
  GlyphProperties red_stroked_copy;
  red_stroked_copy.tone_or_color = Color::Red();
  red_stroked_copy.stroke = StrokeParameters{.width = 2.0f};

  // Keys that compare equal must hash equally.
  const absl::Hash<SubpixelGlyph> hash;
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel00, dark)),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, dark_copy)));
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel00, light)),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, light_copy)));
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel10, red)),
            hash(SubpixelGlyph(glyph_a, kSubpixel10, red_copy)));
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel01, stroked)),
            hash(SubpixelGlyph(glyph_a, kSubpixel01, stroked_copy)));
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel01, stroked_default)),
            hash(SubpixelGlyph(glyph_a, kSubpixel01, stroked_neg_zero)));
  EXPECT_EQ(hash(SubpixelGlyph(glyph_a, kSubpixel33, red_stroked)),
            hash(SubpixelGlyph(glyph_a, kSubpixel33, red_stroked_copy)));

  // Varying any hashed field should change the hash.
  const SubpixelGlyph base(glyph_a, kSubpixel00, dark);
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_b, kSubpixel00, dark)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_high, kSubpixel00, dark)));
  EXPECT_NE(hash(SubpixelGlyph(glyph_high, kSubpixel00, dark)),
            hash(SubpixelGlyph(glyph_high, kSubpixel10, dark)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel10, dark)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel01, dark)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel00, light)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel00, transparent)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel00, red)));
  EXPECT_NE(hash(SubpixelGlyph(glyph_a, kSubpixel00, red)),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, blue)));
  EXPECT_NE(hash(base),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked_default)));
  EXPECT_NE(hash(base), hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked)));
  const SubpixelGlyph base_stroked(glyph_a, kSubpixel00, stroked);
  EXPECT_NE(hash(base_stroked),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked_wide)));
  EXPECT_NE(hash(base_stroked),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked_round)));
  EXPECT_NE(hash(base_stroked),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked_bevel)));
  EXPECT_NE(hash(base_stroked),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, stroked_miter)));
  EXPECT_NE(hash(base_stroked),
            hash(SubpixelGlyph(glyph_a, kSubpixel00, red_stroked)));

  // Every distinct combination of glyph, subpixel offset and properties must
  // be a distinct key in a hash map, and each must be found again.
  absl::flat_hash_map<SubpixelGlyph, size_t, absl::Hash<SubpixelGlyph>,
                      SubpixelGlyph::Equal>
      map;
  std::vector<SubpixelGlyph> keys;
  for (const Glyph& glyph : {glyph_a, glyph_b, glyph_high, glyph_a_bitmap}) {
    for (SubpixelPosition subpixel :
         {kSubpixel00, kSubpixel10, kSubpixel01, kSubpixel33}) {
      for (const GlyphProperties& properties :
           {dark, light, transparent, red, blue, stroked_default, stroked,
            stroked_wide, stroked_round, stroked_bevel, stroked_miter,
            red_stroked}) {
        keys.emplace_back(glyph, subpixel, properties);
      }
    }
  }
  for (size_t i = 0; i < keys.size(); i++) {
    EXPECT_TRUE(map.emplace(keys[i], i).second) << i;
  }
  EXPECT_EQ(map.size(), keys.size());
  for (size_t i = 0; i < keys.size(); i++) {
    auto found = map.find(keys[i]);
    ASSERT_NE(found, map.end()) << i;
    EXPECT_EQ(found->second, i);
  }
  // An equal key is found rather than inserted again.
  EXPECT_FALSE(
      map.emplace(SubpixelGlyph(glyph_a, kSubpixel10, red_copy), 0u).second);
}

TEST(TypographerTest, ComputeDirtyRegionBoundsNewGlyphsOnly) {
  GlyphAtlas atlas(GlyphAtlas::Type::kAlphaBitmap, /*initial_generation=*/0);
  const ScaledFont scaled_font{
      .font = Font(nullptr, Font::Metrics{}, AxisAlignment::kNone),
      .scale = Rational(1, 1),
  };
  atlas.GetOrCreateFontGlyphAtlas(scaled_font);

  auto make_pair = [&](uint16_t glyph_id) {
    return FontGlyphPair{
        scaled_font,
        SubpixelGlyph(Glyph(glyph_id, Glyph::Type::kPath),
                      SubpixelPosition::kSubpixel00, GlyphProperties{}),
    };
  };

  std::vector<FontGlyphPair> pairs = {
      make_pair(1), make_pair(2), make_pair(3), make_pair(4), make_pair(5),
  };
  // Old glyphs in top half [0, 1024).
  atlas.AddTypefaceGlyphPositionAndBounds(
      pairs[0], Rect::MakeXYWH(10, 10, 20, 20), Rect::MakeXYWH(0, 0, 20, 20));
  atlas.AddTypefaceGlyphPositionAndBounds(
      pairs[1], Rect::MakeXYWH(50, 10, 20, 20), Rect::MakeXYWH(0, 0, 20, 20));
  // Newly grown glyphs in bottom half [1024, 2048), plus one empty whitespace
  // glyph.
  atlas.AddTypefaceGlyphPositionAndBounds(
      pairs[2], Rect::MakeXYWH(10, 1030, 30, 40), Rect::MakeXYWH(0, 0, 30, 40));
  atlas.AddTypefaceGlyphPositionAndBounds(pairs[3],
                                          Rect::MakeXYWH(100, 1040, 20, 30),
                                          Rect::MakeXYWH(0, 0, 20, 30));
  atlas.AddTypefaceGlyphPositionAndBounds(pairs[4], Rect::MakeXYWH(0, 0, 0, 0),
                                          Rect::MakeXYWH(0, 0, 0, 0));

  std::optional<IRect> dirty = TypographerContextSkia::ComputeDirtyRegion(
      atlas, pairs, /*start_index=*/2, /*end_index=*/5, ISize(4096, 2048));
  ASSERT_TRUE(dirty.has_value());
  // Expanded by 1px padding on each side around pairs[2] and pairs[3]:
  // x: [10-1, 120+1] = [9, 121], y: [1030-1, 1070+1] = [1029, 1071].
  EXPECT_EQ(dirty.value(), IRect::MakeLTRB(9, 1029, 121, 1071));

  // Whitespace-only slice has no non-empty glyphs to upload.
  std::optional<IRect> empty_dirty = TypographerContextSkia::ComputeDirtyRegion(
      atlas, pairs, /*start_index=*/4, /*end_index=*/5, ISize(4096, 2048));
  EXPECT_FALSE(empty_dirty.has_value());
}

TEST_P(TypographerTest,
       SmallGlyphUploadReusesHostBufferWithoutOversizedStaging) {
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());

  SkFont sk_font = flutter::testing::CreateTestFontOfSize(12);
  auto blob = SkTextBlob::MakeFromString("hello", sk_font);
  ASSERT_TRUE(blob);

  const uint8_t probe = 0;
  // Measure probe-only cursor advance (including any alignment padding) so
  // the assertion below isolates the actual glyph staging payload.
  const BufferView control_a =
      data_host_buffer->Emplace(&probe, sizeof(probe), /*align=*/1);
  const BufferView control_b =
      data_host_buffer->Emplace(&probe, sizeof(probe), /*align=*/1);
  const size_t probe_only_delta =
      control_b.GetRange().offset - control_a.GetRange().offset;

  const BufferView before =
      data_host_buffer->Emplace(&probe, sizeof(probe), /*align=*/1);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(blob));
  const BufferView after =
      data_host_buffer->Emplace(&probe, sizeof(probe), /*align=*/1);
  const size_t upload_delta =
      after.GetRange().offset - before.GetRange().offset;

  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  EXPECT_EQ(atlas->GetGlyphCount(), 4u);
  // Uploading a small dirty region for "hello" enters the existing 1 MiB
  // HostBuffer block rather than taking the >1 MiB one-off DeviceBuffer
  // allocation path for the entire 4096x1024 (4 MiB) atlas.
  EXPECT_EQ(data_host_buffer->GetStateForTest().total_buffer_count, 1u);
  EXPECT_GT(upload_delta, probe_only_delta);
  EXPECT_LT(upload_delta, 64u * 1024u);
}

TEST_P(TypographerTest,
       AtlasGrowthRetainsOldGlyphsAndPlacesOverflowBelowOldRegion) {
  if (GetBackend() == PlaygroundBackend::kOpenGLES ||
      GetBackend() == PlaygroundBackend::kOpenGLESSDF) {
    GTEST_SKIP() << "Atlas growth isn't supported for OpenGLES currently.";
  }

  auto data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  auto context = TypographerContextSkia::Make();
  auto atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  ASSERT_TRUE(context && context->IsValid());

  SkFont small_font = flutter::testing::CreateTestFontOfSize(12);
  auto initial_blob = SkTextBlob::MakeFromString("A", small_font);
  ASSERT_TRUE(initial_blob);
  auto atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       MakeTextFrameFromTextBlobSkia(initial_blob));
  ASSERT_NE(atlas, nullptr);
  ASSERT_NE(atlas->GetTexture(), nullptr);
  const ISize initial_size = atlas->GetTexture()->GetSize();

  std::optional<FontGlyphPair> initial_pair;
  Rect initial_rect;
  atlas->IterateGlyphs(
      [&](const ScaledFont& sf, const SubpixelGlyph& g, const Rect& rect) {
        initial_pair = FontGlyphPair{sf, g};
        initial_rect = rect;
        return false;
      });
  ASSERT_TRUE(initial_pair.has_value());

  bool did_grow = false;
  for (int i = 0; i < 64; i++) {
    SkFont large_font = flutter::testing::CreateTestFontOfSize(50 + i);
    auto large_blob =
        SkTextBlob::MakeFromString("ABCDEFGHIJKLMNOPQRSTUVWXYZ", large_font);
    ASSERT_TRUE(large_blob);
    atlas = CreateGlyphAtlas(
        *GetContext(), context.get(), *data_host_buffer,
        GlyphAtlas::Type::kAlphaBitmap, Matrix::MakeScale({8.0f, 8.0f, 1.0f}),
        atlas_context, MakeTextFrameFromTextBlobSkia(large_blob));
    ASSERT_NE(atlas, nullptr);
    ASSERT_NE(atlas->GetTexture(), nullptr);
    if (atlas->GetTexture()->GetSize().height > initial_size.height) {
      did_grow = true;
      break;
    }
  }
  ASSERT_TRUE(did_grow) << "Expected glyph atlas texture to grow.";

  const ISize grown_size = atlas->GetTexture()->GetSize();
  EXPECT_GT(grown_size.height, initial_size.height);

  // Original cached glyph must still exist at its original position inside the
  // top region copied from the previous texture.
  auto retained = atlas->FindFontGlyphBounds(*initial_pair);
  ASSERT_TRUE(retained.has_value());
  EXPECT_EQ(retained->atlas_bounds, initial_rect);
  EXPECT_LT(retained->atlas_bounds.GetBottom(),
            static_cast<Scalar>(initial_size.height));

  // Verify newly grown glyphs placed below initial_size.height produce a dirty
  // region strictly disjoint from the old texture copy region [0, initial_h),
  // and that all glyph rects remain in-bounds and non-overlapping.
  std::vector<FontGlyphPair> overflow_pairs;
  std::vector<Rect> all_rects;
  const Rect grown_bounds = Rect::MakeSize(grown_size);
  atlas->IterateGlyphs(
      [&](const ScaledFont& sf, const SubpixelGlyph& g, const Rect& rect) {
        all_rects.push_back(rect);
        EXPECT_TRUE(grown_bounds.Contains(rect));
        if (rect.GetTop() >= static_cast<Scalar>(initial_size.height)) {
          overflow_pairs.push_back(FontGlyphPair{sf, g});
        }
        return true;
      });
  ASSERT_FALSE(overflow_pairs.empty());
  for (size_t i = 0; i < all_rects.size(); i++) {
    for (size_t j = i + 1; j < all_rects.size(); j++) {
      EXPECT_FALSE(all_rects[i].IntersectsWithRect(all_rects[j]));
    }
  }

  std::optional<IRect> overflow_dirty =
      TypographerContextSkia::ComputeDirtyRegion(
          *atlas, overflow_pairs, 0, overflow_pairs.size(), grown_size);
  ASSERT_TRUE(overflow_dirty.has_value());
  EXPECT_GE(overflow_dirty->GetY(), initial_size.height);
  EXPECT_LE(overflow_dirty->GetBottom(), grown_size.height);
}

}  // namespace testing
}  // namespace impeller

// NOLINTEND(bugprone-unchecked-optional-access)
