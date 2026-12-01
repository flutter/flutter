// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/geometry/geometry_asserts.h"
#include "flutter/impeller/renderer/testing/mocks.h"
#include "flutter/testing/testing.h"
#include "impeller/entity/contents/text_contents.h"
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
}  // namespace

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

// Glyphs that aren't in the atlas, for example because they didn't fit, are
// skipped, and only the glyphs that were written are reported so that the
// uninitialized remainder of the vertex buffer isn't drawn.
TEST_P(TextContentsTest, ComputeVertexDataSkipsGlyphsMissingFromAtlas) {
  std::shared_ptr<TypographerContext> context = TypographerContextSkia::Make();
  std::shared_ptr<GlyphAtlasContext> atlas_context =
      context->CreateGlyphAtlasContext(GlyphAtlas::Type::kAlphaBitmap);
  std::shared_ptr<HostBuffer> data_host_buffer = HostBuffer::Create(
      GetContext()->GetResourceAllocator(), GetContext()->GetIdleWaiter(),
      GetContext()->GetCapabilities()->GetMinimumUniformAlignment());
  ASSERT_TRUE(context && context->IsValid());

  // Both frames must use the same typeface so that the font is in the atlas.
  auto mapping = flutter::testing::OpenFixtureAsSkData("ahem.ttf");
  ASSERT_TRUE(mapping);
  SkFont sk_font(txt::GetDefaultFontManager()->makeFromData(mapping), 50);

  // The atlas only contains "1".
  std::shared_ptr<GlyphAtlas> atlas = CreateGlyphAtlas(
      *GetContext(), context.get(), *data_host_buffer,
      GlyphAtlas::Type::kAlphaBitmap, Matrix(), atlas_context,
      MakeTextFrameFromTextBlobSkia(SkTextBlob::MakeFromString("1", sk_font)),
      /*offset=*/{0, 0});
  ASSERT_TRUE(atlas && atlas->IsValid());

  std::shared_ptr<TextFrame> text_frame =
      MakeTextFrameFromTextBlobSkia(SkTextBlob::MakeFromString("212", sk_font));
  std::vector<GlyphAtlasPipeline::VertexShader::PerVertexData> data(3 * 4);
  size_t written_glyph_count =
      TextContents::ComputeVertexData(data.data(),
                                      /*entity_transform=*/Matrix(),
                                      /*frame=*/text_frame,
                                      /*position=*/Point(0, 0),
                                      /*screen_transform=*/Matrix(),
                                      /*glyph_properties=*/GlyphProperties{},
                                      /*atlas=*/atlas);
  EXPECT_EQ(written_glyph_count, 1u);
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

TEST(TextContentsTest, DarkTextCoverageGammaRamp) {
  constexpr Scalar kFull = 1.0f / 1.26f;

  // Above kDarkTextLumaRange the ramp is the identity: mid greys, light greys
  // and chromatic colours keep the appearance they have today. This is the
  // regression that is easiest to reintroduce.
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.26f), 1.0f);
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.44f), 1.0f);
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(1.0f), 1.0f);

  // At or below kDarkTextLumaFull the correction is saturated. The near-blacks
  // themes actually use for body text must get full strength, not a partial
  // one — an earlier linear fade gave #1A1A1A only 64% and #212121 only 54%.
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.0f), kFull);
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.102f), kFull);
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.129f), kFull);
  EXPECT_FLOAT_EQ(TextContents::ComputeDarkTextCoverageGamma(0.20f), kFull);

  // Across the fade window the ramp is monotonically increasing and
  // continuous: it rises from kFull at 0.20 to 1.0 at 0.26 with no jump.
  Scalar previous = TextContents::ComputeDarkTextCoverageGamma(0.20f);
  for (int i = 1; i <= 60; ++i) {
    const Scalar luma = 0.20f + 0.06f * i / 60;
    const Scalar gamma = TextContents::ComputeDarkTextCoverageGamma(luma);
    EXPECT_GE(gamma, previous - 1e-6f);
    EXPECT_LE(gamma, 1.0f);
    previous = gamma;
  }
  EXPECT_NEAR(previous, 1.0f, 1e-6f);
}

}  // namespace testing
}  // namespace impeller
