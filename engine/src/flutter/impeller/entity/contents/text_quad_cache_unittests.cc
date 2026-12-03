// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/text_quad_cache.h"

#include <cstddef>
#include <memory>
#include <new>
#include <vector>

#include "impeller/typographer/glyph_atlas.h"
#include "impeller/typographer/text_frame.h"
#include "third_party/googletest/googletest/include/gtest/gtest.h"

namespace impeller::testing {
namespace {

std::shared_ptr<TextFrame> MakeFrame(size_t glyph_count = 1) {
  std::vector<TextRun> runs = {TextRun(Font(nullptr, {}, AxisAlignment::kX))};
  for (size_t i = 0; i < glyph_count; ++i) {
    runs[0].AddGlyph(Glyph(i, Glyph::Type::kPath), {});
  }
  return std::make_shared<TextFrame>(runs, Rect(), false);
}

class TextQuadCacheTest : public ::testing::Test {
 protected:
  TextQuadCache::LookupResult Lookup(TextQuadCache& target,
                                     const std::shared_ptr<TextFrame>& frame,
                                     size_t count = 1) {
    return target.Lookup(frame, atlas, transform, basis, properties, count);
  }

  void Populate(TextQuadCache& target,
                const std::shared_ptr<TextFrame>& frame,
                size_t count = 1) {
    EXPECT_FALSE(Lookup(target, frame, count).should_prepare);
    target.MarkFrameEnd();
    ASSERT_TRUE(Lookup(target, frame, count).should_prepare);
    target.Store(frame, atlas, transform, basis, properties,
                 std::make_unique<PreparedGlyphQuad[]>(count), count);
    ASSERT_EQ(Lookup(target, frame, count).quads.size(), count);
  }

  TextQuadCache cache;
  std::shared_ptr<GlyphAtlas> atlas =
      std::make_shared<GlyphAtlas>(GlyphAtlas::Type::kAlphaBitmap, 0);
  Matrix transform;
  Matrix basis;
  GlyphProperties properties;
};

TEST_F(TextQuadCacheTest, PromotesOnlyAfterMatchingAcrossFrames) {
  auto frame = MakeFrame();
  EXPECT_FALSE(Lookup(cache, frame).should_prepare);
  EXPECT_FALSE(Lookup(cache, frame).should_prepare);  // Same-frame duplicate.
  cache.MarkFrameEnd();
  // Y translation is inactive for kX alignment, so it still promotes.
  transform = Matrix::MakeTranslation({0, 0.25f, 0});
  ASSERT_TRUE(Lookup(cache, frame).should_prepare);
  cache.Store(frame, atlas, transform, basis, properties,
              std::make_unique<PreparedGlyphQuad[]>(1), 1);
  ASSERT_EQ(Lookup(cache, frame).quads.size(), 1u);

  // Changing active X translation or draw basis misses without preparing.
  for (int x = 1; x <= 3; ++x) {
    cache.MarkFrameEnd();
    transform = Matrix::MakeTranslation({x * 0.25f, 0, 0});
    const auto miss = Lookup(cache, frame);
    EXPECT_TRUE(miss.quads.empty());
    EXPECT_FALSE(miss.should_prepare);
  }
  cache.MarkFrameEnd();
  basis = Matrix::MakeScale({-1, 1, 1});
  EXPECT_FALSE(Lookup(cache, frame).should_prepare);
}

TEST_F(TextQuadCacheTest, InvalidatesOnAtlasRevisionAndColorBoundary) {
  auto frame = MakeFrame();
  const Font& font = frame->GetRuns().front().GetFont();
  auto* font_atlas = atlas->GetOrCreateFontGlyphAtlas(
      {font, TextFrame::RoundScaledFontSize(1)});
  const SubpixelGlyph glyph(Glyph(0, Glyph::Type::kPath), kSubpixel00, {});
  const FrameBounds resident{Rect::MakeXYWH(1, 2, 3, 4),
                             Rect::MakeXYWH(0, 0, 3, 4), false};
  font_atlas->AppendGlyph(glyph, {});
  font_atlas->AppendGlyph(glyph, resident);

  properties.tone_or_color = Color(0.4999f, 0, 0, 1);  // 0xff7f0000
  Populate(cache, frame);

  // Unchanged generation, same resident bounds, and same-ARGB8 float color hit.
  atlas->SetAtlasGeneration(0);
  font_atlas->AppendGlyph(glyph, resident);
  properties.tone_or_color = Color(0.4998f, 0, 0, 1);  // 0xff7f0000
  EXPECT_EQ(Lookup(cache, frame).quads.size(), 1u);

  // Crossing an ARGB8 rounding boundary misses.
  properties.tone_or_color = Color(0.5001f, 0, 0, 1);  // 0xff800000
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());

  // Resident replacement, generation change, and texture replacement invalidate.
  Populate(cache, frame);
  auto moved = resident;
  moved.atlas_bounds = Rect::MakeXYWH(2, 2, 3, 4);
  font_atlas->AppendGlyph(glyph, moved);
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());

  Populate(cache, frame);
  atlas->SetAtlasGeneration(1);
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());

  Populate(cache, frame);
  atlas->SetTexture(nullptr);
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());
}

TEST_F(TextQuadCacheTest, RejectsReusedFrameOrAtlasAddresses) {
  alignas(TextFrame) std::byte frame_storage[sizeof(TextFrame)];
  alignas(GlyphAtlas) std::byte atlas_storage[sizeof(GlyphAtlas)];
  auto make_frame_at = [&] {
    std::vector<TextRun> runs = {TextRun(Font(nullptr, {}, AxisAlignment::kX))};
    runs[0].AddGlyph(Glyph(0, Glyph::Type::kPath), {});
    return std::shared_ptr<TextFrame>(
        new (frame_storage) TextFrame(runs, Rect(), false),
        [](TextFrame* p) { p->~TextFrame(); });
  };
  auto make_atlas_at = [&] {
    return std::shared_ptr<GlyphAtlas>(
        new (atlas_storage) GlyphAtlas(GlyphAtlas::Type::kAlphaBitmap, 0),
        [](GlyphAtlas* p) { p->~GlyphAtlas(); });
  };

  atlas = make_atlas_at();
  auto frame = make_frame_at();
  Populate(cache, frame);

  frame.reset();
  frame = make_frame_at();
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());

  Populate(cache, frame);
  atlas.reset();
  atlas = make_atlas_at();
  EXPECT_TRUE(Lookup(cache, frame).quads.empty());
  frame.reset();
  atlas.reset();
}

TEST_F(TextQuadCacheTest, EvictsIdleEntriesByBudgetCapAndKeepAlive) {
  // Small injected limits: 2 quads budget, 2 max entries, 2-frame TTL.
  TextQuadCache small(/*byte_budget=*/2 * sizeof(PreparedGlyphQuad),
                      /*max_entries=*/2, /*keep_alive_frames=*/2);
  auto a = MakeFrame(1);
  auto b = MakeFrame(1);
  auto c = MakeFrame(1);
  auto d = MakeFrame(1);

  // Frame 1-2: populate a and b (fills both entry cap and byte budget).
  EXPECT_FALSE(Lookup(small, a).should_prepare);
  EXPECT_FALSE(Lookup(small, b).should_prepare);
  EXPECT_FALSE(Lookup(small, c).should_prepare);  // Over max_entries=2.
  small.MarkFrameEnd();
  for (const auto& f : {a, b}) {
    ASSERT_TRUE(Lookup(small, f).should_prepare);
    small.Store(f, atlas, transform, basis, properties,
                std::make_unique<PreparedGlyphQuad[]>(1), 1);
  }
  EXPECT_FALSE(Lookup(small, c).should_prepare);
  small.MarkFrameEnd();

  // Reversed order: c enters, b stays protected, a is capped and evicted.
  EXPECT_FALSE(Lookup(small, c).should_prepare);
  EXPECT_EQ(Lookup(small, b).quads.size(), 1u);
  EXPECT_TRUE(Lookup(small, a).quads.empty());  // Active cap reached.
  small.MarkFrameEnd();
  // Next frame: c promotes and fits; a was evicted at frame end.
  ASSERT_TRUE(Lookup(small, c).should_prepare);
  small.Store(c, atlas, transform, basis, properties,
              std::make_unique<PreparedGlyphQuad[]>(1), 1);
  EXPECT_EQ(Lookup(small, b).quads.size(), 1u);
  small.MarkFrameEnd();

  // Idle byte eviction: d replaces idle c/b without waiting for TTL.
  EXPECT_FALSE(Lookup(small, d).should_prepare);
  small.MarkFrameEnd();
  ASSERT_TRUE(Lookup(small, d).should_prepare);
  small.Store(d, atlas, transform, basis, properties,
              std::make_unique<PreparedGlyphQuad[]>(1), 1);
  EXPECT_EQ(Lookup(small, d).quads.size(), 1u);
  small.MarkFrameEnd();

  // Text-free frames expire remaining entries after keep_alive_frames + 1 ends.
  for (size_t i = 0; i <= 2; ++i) {
    small.MarkFrameEnd();
  }
  EXPECT_TRUE(Lookup(small, d).quads.empty());
  EXPECT_TRUE(Lookup(small, MakeFrame(0), 0).quads.empty());
  EXPECT_FALSE(Lookup(small, MakeFrame(TextQuadCache::kMaxGlyphsPerFrame + 1),
                      TextQuadCache::kMaxGlyphsPerFrame + 1)
                   .should_prepare);
}

}  // namespace
}  // namespace impeller::testing
