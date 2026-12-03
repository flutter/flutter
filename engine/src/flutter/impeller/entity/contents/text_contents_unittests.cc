// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <bit>
#include <cstdint>

#include "flutter/impeller/geometry/geometry_asserts.h"
#include "flutter/impeller/renderer/testing/mocks.h"
#include "flutter/testing/testing.h"
#include "impeller/base/validation.h"
#include "impeller/entity/contents/text_contents.h"
#include "impeller/entity/contents/text_quad_cache.h"
#include "impeller/playground/playground_test.h"
#include "impeller/typographer/backends/skia/text_frame_skia.h"
#include "impeller/typographer/backends/skia/typographer_context_skia.h"
#include "third_party/googletest/googletest/include/gtest/gtest.h"
#include "txt/platform.h"

#pragma GCC diagnostic ignored "-Wunreachable-code"

namespace impeller {
namespace testing {

using TextContentsTest = PlaygroundTest;
INSTANTIATE_PLAYGROUND_SUITE(TextContentsTest);

using ::testing::Return;

namespace {
struct TextOptions {
  Scalar font_size = 50;
  bool is_subpixel = false;
};

std::shared_ptr<TextFrame> MakeTextFrame(const std::string& text,
                                         const std::string_view& font_fixture,
                                         const TextOptions& options) {
  auto c_font_fixture = std::string(font_fixture);
  auto mapping = flutter::testing::OpenFixtureAsSkData(c_font_fixture.c_str());
  if (!mapping) {
    return nullptr;
  }
  sk_sp<SkFontMgr> font_mgr = txt::GetDefaultFontManager();
  SkFont sk_font(font_mgr->makeFromData(mapping), options.font_size);
  if (options.is_subpixel) {
    sk_font.setSubpixel(true);
  }
  auto blob = SkTextBlob::MakeFromString(text.c_str(), sk_font);
  if (!blob) {
    return nullptr;
  }

  return MakeTextFrameFromTextBlobSkia(blob);
}

std::shared_ptr<GlyphAtlas> CreateGlyphAtlas(
    Context& context,
    const TypographerContext* typographer_context,
    HostBuffer& data_host_buffer,
    GlyphAtlas::Type type,
    const Matrix& transform,
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    const std::shared_ptr<TextFrame>& frame,
    Point offset) {
  RenderableText render_frame{
      .text_frame = frame,
      .origin_transform = transform * Matrix::MakeTranslation(offset),
  };
  return typographer_context->CreateGlyphAtlas(context, type, data_host_buffer,
                                               atlas_context, {render_frame});
}

Rect PerVertexDataPositionToRect(
    std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData>::iterator
        data) {
  Scalar right = FLT_MIN;
  Scalar left = FLT_MAX;
  Scalar top = FLT_MAX;
  Scalar bottom = FLT_MIN;
  for (int i = 0; i < 4; ++i) {
    right = std::max(right, data[i].position.x);
    left = std::min(left, data[i].position.x);
    top = std::min(top, data[i].position.y);
    bottom = std::max(bottom, data[i].position.y);
  }

  return Rect::MakeLTRB(left, top, right, bottom);
}

Rect PerVertexDataUVToRect(
    std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData>::iterator data,
    ISize texture_size) {
  Scalar right = FLT_MIN;
  Scalar left = FLT_MAX;
  Scalar top = FLT_MAX;
  Scalar bottom = FLT_MIN;
  for (int i = 0; i < 4; ++i) {
    right = std::max(right, data[i].uv.x * texture_size.width);
    left = std::min(left, data[i].uv.x * texture_size.width);
    top = std::min(top, data[i].uv.y * texture_size.height);
    bottom = std::max(bottom, data[i].uv.y * texture_size.height);
  }

  return Rect::MakeLTRB(left, top, right, bottom);
}

double GetAspectRatio(Rect rect) {
  return static_cast<double>(rect.GetWidth()) / rect.GetHeight();
}

using Vertex = GlyphAtlasPipeline::VertexShader::PerVertexData;

std::shared_ptr<GlyphAtlas> MakeVertexTestAtlas() {
  auto texture =
      std::make_shared<::testing::NiceMock<MockTexture>>(TextureDescriptor{});
  ON_CALL(*texture, GetSize()).WillByDefault(Return(ISize(128, 128)));
  auto atlas = std::make_shared<GlyphAtlas>(GlyphAtlas::Type::kAlphaBitmap, 0);
  atlas->SetTexture(std::move(texture));
  return atlas;
}

void ExpectQuad(const Vertex* quad,
                Point near_pos,
                Point far_pos,
                Point uv_min,
                Point uv_max) {
  EXPECT_EQ(quad[0].position, near_pos);
  EXPECT_EQ(quad[0].uv, uv_min);
  EXPECT_EQ(quad[1].position, Point(far_pos.x, near_pos.y));
  EXPECT_EQ(quad[1].uv, Point(uv_max.x, uv_min.y));
  EXPECT_EQ(quad[2].position, Point(near_pos.x, far_pos.y));
  EXPECT_EQ(quad[2].uv, Point(uv_min.x, uv_max.y));
  EXPECT_EQ(quad[3].position, far_pos);
  EXPECT_EQ(quad[3].uv, uv_max);
}
}  // namespace

TEST(TextContentsVertexDataTest, TranslationScaleSnapsAndRoundsEdges) {
  const Font font(nullptr, {}, AxisAlignment::kX);
  std::vector<TextRun> runs = {TextRun(font), TextRun(font)};
  runs[0].AddGlyph(Glyph(1, Glyph::Type::kPath), {1.5f, 2.0f});
  auto frame = std::make_shared<TextFrame>(runs, Rect(), false);
  auto atlas = MakeVertexTestAtlas();

  // Separate screen and entity transforms (e.g. SaveLayer offset) with
  // fractional translation and X subpixel alignment.
  const Matrix screen = Matrix::MakeTranslation({0.25f, 0.0f, 0.0f});
  const Matrix entity = Matrix::MakeTranslation({10.5f, -5.25f, 0.0f});
  const auto subpixel = TextFrame::ComputeSubpixelPosition(
      frame->GetRuns()[0].GetGlyphPositions()[0], AxisAlignment::kX, screen);
  atlas->GetOrCreateFontGlyphAtlas({font, TextFrame::RoundScaledFontSize(1.0f)})
      ->AppendGlyph(SubpixelGlyph(Glyph(1, Glyph::Type::kPath), subpixel, {}),
                    {Rect::MakeXYWH(16, 32, 8, 16),
                     Rect::MakeLTRB(0.0f, -4.0f, 3.5f, 0.0f), false});

  std::vector<Vertex> vertices(4);
  TextContents::ComputeVertexData(vertices.data(), entity, frame, {}, screen,
                                  {}, atlas);
  ExpectQuad(vertices.data(), {12, -7}, {16, -3}, {0.125f, 0.25f},
             {0.1875f, 0.375f});

  // Flipped X scale preserves signed extent on the far edge (rounds to -0).
  const Matrix scaled = Matrix::MakeScale({2.0f, 2.0f, 1.0f});
  const Matrix flipped = Matrix::MakeScale({-0.25f, 2.0f, 1.0f});
  atlas->GetOrCreateFontGlyphAtlas({font, TextFrame::RoundScaledFontSize(2.0f)})
      ->AppendGlyph(SubpixelGlyph(Glyph(1, Glyph::Type::kPath), kSubpixel00, {}),
                    {Rect::MakeXYWH(16, 32, 8, 16),
                     Rect::MakeLTRB(0.0f, 0.0f, 3.5f, 4.0f), false});
  std::vector<TextRun> flipped_runs = {TextRun(font)};
  flipped_runs[0].AddGlyph(Glyph(1, Glyph::Type::kPath), {0.0f, 0.0f});
  auto flipped_frame =
      std::make_shared<TextFrame>(flipped_runs, Rect(), false);
  TextContents::ComputeVertexData(vertices.data(), flipped, flipped_frame, {},
                                  scaled, {}, atlas);
  ExpectQuad(vertices.data(), {0, 0}, {-0.0f, 4}, {0.125f, 0.25f},
             {0.1875f, 0.375f});
  EXPECT_EQ(std::bit_cast<uint32_t>(vertices[1].position.x), 0x80000000u);
}

TEST(TextContentsVertexDataTest, PreparedQuadReusesScrolledAndRejectsStale) {
  const Font font(nullptr, {}, AxisAlignment::kX);
  std::vector<TextRun> runs = {TextRun(font)};
  runs[0].AddGlyph(Glyph(1, Glyph::Type::kPath), {1.5f, 2.0f});
  auto frame = std::make_shared<TextFrame>(runs, Rect(), false);
  auto atlas = MakeVertexTestAtlas();
  TextQuadCache cache;

  const GlyphProperties red127{.tone_or_color = Color(0.4999f, 0, 0, 1)};
  const GlyphProperties red128{.tone_or_color = Color(0.5001f, 0, 0, 1)};
  const Matrix screen = Matrix::MakeTranslation({0.25f, 0.0f, 0.0f});
  const auto subpixel = TextFrame::ComputeSubpixelPosition(
      frame->GetRuns()[0].GetGlyphPositions()[0], AxisAlignment::kX, screen);
  auto* font_atlas = atlas->GetOrCreateFontGlyphAtlas(
      {font, TextFrame::RoundScaledFontSize(1.0f)});
  font_atlas->AppendGlyph(SubpixelGlyph(Glyph(1, Glyph::Type::kPath), subpixel,
                                        red127),
                          {Rect::MakeXYWH(16, 32, 8, 16),
                           Rect::MakeLTRB(0.0f, -4.0f, 3.5f, 0.0f), false});
  font_atlas->AppendGlyph(SubpixelGlyph(Glyph(1, Glyph::Type::kPath), subpixel,
                                        red128),
                          {Rect::MakeXYWH(48, 32, 8, 16),
                           Rect::MakeLTRB(0.0f, -4.0f, 3.5f, 0.0f), false});

  // Frame 1 records, frame 2 stores, frame 3 hits with scrolled translation.
  std::vector<Vertex> uncached(4), cached(4);
  for (Scalar y : {0.0f, -0.25f, 12.75f}) {
    const Matrix scrolled = Matrix::MakeTranslation({0.25f, y, 0.0f});
    TextContents::ComputeVertexData(uncached.data(), scrolled, frame, {},
                                    scrolled, red127, atlas);
    TextContents::ComputeVertexData(cached.data(), scrolled, frame, {},
                                    scrolled, red127, atlas, &cache);
    ExpectQuad(cached.data(), uncached[0].position, uncached[3].position,
               uncached[0].uv, uncached[3].uv);
    cache.MarkFrameEnd();
  }
  EXPECT_EQ(cache.Lookup(frame, atlas, screen, Matrix(), red127, 1).quads.size(),
            1u);

  // Crossing the ARGB8 boundary misses and emits the new atlas UV.
  TextContents::ComputeVertexData(cached.data(), screen, frame, {}, screen,
                                  red128, atlas, &cache);
  ExpectQuad(cached.data(), {1, -2}, {5, 2}, {0.375f, 0.25f},
             {0.4375f, 0.375f});

  // Incomplete draws (missing glyph) never populate the cache.
  ScopedValidationDisable disable;
  std::vector<TextRun> missing_runs = {TextRun(font)};
  missing_runs[0].AddGlyph(Glyph(99, Glyph::Type::kPath), {});
  auto missing = std::make_shared<TextFrame>(missing_runs, Rect(), false);
  for (int i = 0; i < 3; ++i) {
    TextContents::ComputeVertexData(cached.data(), screen, missing, {}, screen,
                                    red127, atlas, &cache);
    EXPECT_TRUE(
        cache.Lookup(missing, atlas, screen, Matrix(), red127, 1).quads.empty());
    cache.MarkFrameEnd();
  }
}

TEST_P(TextContentsTest, SimpleComputeVertexData) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);

  std::shared_ptr<TextFrame> text_frame =
      MakeTextFrame("1", "ahem.ttf", TextOptions{.font_size = 50});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       text_frame, /*offset=*/{0, 0});

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(data.data(),
                                  /*entity_transform=*/Matrix(),
                                  /*frame=*/text_frame,
                                  /*position=*/Point(0, 0),
                                  /*screen_transform=*/Matrix(),
                                  /*glyph_properties=*/GlyphProperties{},
                                  /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  // The -1 offset comes from Skia in `ComputeGlyphSize`. So since the font size
  // is 50, the math appears to be to get back a 50x50 rect and apply 1 pixel
  // of padding.
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -41, 52, 52));
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 52, 52));
}

TEST_P(TextContentsTest, SimpleComputeVertexData2x) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);
  std::shared_ptr<TextFrame> text_frame =
      MakeTextFrame("1", "ahem.ttf", TextOptions{.font_size = 50});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  Matrix render_transform = Matrix::MakeScale({2.0f, 2.0f, 1.0f});
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, render_transform,
                       atlas_context, text_frame, /*offset=*/{0, 0});

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(
      /*vtx_contents=*/data.data(),
      /*entity_transform=*/render_transform,
      /*frame=*/text_frame,
      /*position=*/Point(0, 0),
      /*screen_transform=*/render_transform,
      /*glyph_properties=*/GlyphProperties{},
      /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -81, 102, 102));
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 102, 102));
}

TEST_P(TextContentsTest, MaintainsShape) {
  std::shared_ptr<TextFrame> text_frame =
      MakeTextFrame("th", "ahem.ttf", TextOptions{.font_size = 50});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());

  for (int i = 0; i <= 1000; ++i) {
    Scalar scale = (440.0f + i) / 1000.0f;
    Matrix transform = Matrix::MakeScale({scale, scale, 1.0f});
    Rect position_rect[2];
    Rect uv_rect[2];

    {
      std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(12);

      std::shared_ptr<GlyphAtlas> atlas =
          CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                           GlyphAtlas::Type::kAlphaBitmap, transform,
                           atlas_context, text_frame, /*offset=*/{0, 0});
      ISize texture_size = atlas->GetTexture()->GetSize();

      TextContents::ComputeVertexData(
          /*vtx_contents=*/data.data(),
          /*entity_transform=*/transform,
          /*frame=*/text_frame,
          /*position=*/Point(0, 0),
          /*screen_transform=*/transform,
          /*glyph_properties=*/GlyphProperties{},
          /*atlas=*/atlas);
      position_rect[0] = PerVertexDataPositionToRect(data.begin());
      uv_rect[0] = PerVertexDataUVToRect(data.begin(), texture_size);
      position_rect[1] = PerVertexDataPositionToRect(data.begin() + 4);
      uv_rect[1] = PerVertexDataUVToRect(data.begin() + 4, texture_size);
    }
    EXPECT_NEAR(GetAspectRatio(position_rect[1]), GetAspectRatio(uv_rect[1]),
                0.001)
        << i;
  }
}

TEST_P(TextContentsTest, SimpleSubpixel) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);

  std::shared_ptr<TextFrame> text_frame = MakeTextFrame(
      "1", "ahem.ttf", TextOptions{.font_size = 50, .is_subpixel = true});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  Point offset = Point(0.5, 0);
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       text_frame, offset);

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(
      /*vtx_contents=*/data.data(),
      /*entity_transform=*/Matrix(),
      /*frame=*/text_frame,
      /*position=*/offset,
      /*screen_transform=*/Matrix(),
      /*glyph_properties=*/GlyphProperties{},
      /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  // The values at Point(0, 0).
  // EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -41, 52, 52));
  // EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 52, 52));
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-2, -41, 54, 52));
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 54, 52));
}

TEST_P(TextContentsTest, SimpleSubpixel3x) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);

  std::shared_ptr<TextFrame> text_frame = MakeTextFrame(
      "1", "ahem.ttf", TextOptions{.font_size = 50, .is_subpixel = true});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  Matrix transform = Matrix::MakeScale({3.0f, 3.0f, 1.0f});
  Point offset = {0.16667, 0};
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, transform, atlas_context,
                       text_frame, offset);

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(
      /*vtx_contents=*/data.data(),
      /*entity_transform=*/transform,
      /*frame=*/text_frame,
      /*position=*/offset,
      /*screen_transform=*/transform,
      /*glyph_properties=*/GlyphProperties{},
      /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  // Values at Point(0, 0)
  // EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -121, 152, 152));
  // EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 152, 152));
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-2, -121, 154, 152))
      << "position size:" << position_rect.GetSize();
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 154, 152))
      << "position size:" << position_rect.GetSize();
}

TEST_P(TextContentsTest, SimpleSubpixel26) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);

  std::shared_ptr<TextFrame> text_frame = MakeTextFrame(
      "1", "ahem.ttf", TextOptions{.font_size = 50, .is_subpixel = true});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  Point offset = Point(0.26, 0);
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       text_frame, offset);

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(
      /*vtx_contents=*/data.data(),
      /*entity_transform=*/Matrix(),
      /*frame=*/text_frame,
      /*position=*/offset,
      /*screen_transform=*/Matrix(),
      /*glyph_properties=*/GlyphProperties{},
      /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  // The values without subpixel.
  // EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -41, 52, 52));
  // EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 52, 52));
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-2, -41, 54, 52));
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 54, 52));
}

TEST_P(TextContentsTest, SimpleSubpixel80) {
#ifndef FML_OS_MACOSX
  GTEST_SKIP() << "Results aren't stable across linux and macos.";
#endif

  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(4);

  std::shared_ptr<TextFrame> text_frame = MakeTextFrame(
      "1", "ahem.ttf", TextOptions{.font_size = 50, .is_subpixel = true});

  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());
  Point offset = Point(0.80, 0);
  std::shared_ptr<GlyphAtlas> atlas =
      CreateGlyphAtlas(*GetContext(), context.get(), *data_host_buffer,
                       GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
                       text_frame, offset);

  ISize texture_size = atlas->GetTexture()->GetSize();
  TextContents::ComputeVertexData(
      /*vtx_contents=*/data.data(),
      /*entity_transform=*/Matrix(),
      /*frame=*/text_frame,
      /*position=*/offset,
      /*screen_transform=*/Matrix(),
      /*glyph_properties=*/GlyphProperties{},
      /*atlas=*/atlas);

  Rect position_rect = PerVertexDataPositionToRect(data.begin());
  Rect uv_rect = PerVertexDataUVToRect(data.begin(), texture_size);
  // The values without subpixel.
  // EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-1, -41, 52, 52));
  // EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 52, 52));
  EXPECT_RECT_NEAR(position_rect, Rect::MakeXYWH(-2, -41, 54, 52));
  EXPECT_RECT_NEAR(uv_rect, Rect::MakeXYWH(1.0, 1.0, 54, 52));
}

}  // namespace testing
}  // namespace impeller
