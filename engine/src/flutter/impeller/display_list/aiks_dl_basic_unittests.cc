// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <array>
#include <memory>
#include <vector>

#include "display_list/display_list.h"
#include "display_list/dl_sampling_options.h"
#include "display_list/dl_tile_mode.h"
#include "display_list/effects/dl_color_filter.h"
#include "display_list/effects/dl_color_source.h"
#include "display_list/effects/dl_image_filter.h"
#include "display_list/effects/dl_mask_filter.h"
#include "flutter/impeller/display_list/aiks_unittests.h"
#include "flutter/impeller/geometry/constants.h"

#include "flutter/display_list/dl_blend_mode.h"
#include "flutter/display_list/dl_builder.h"
#include "flutter/display_list/dl_color.h"
#include "flutter/display_list/dl_paint.h"
#include "flutter/display_list/geometry/dl_path_builder.h"
#include "flutter/impeller/display_list/aiks_context.h"
#include "flutter/impeller/display_list/dl_image_impeller.h"
#include "flutter/impeller/geometry/scalar.h"
#include "flutter/testing/display_list_testing.h"
#include "flutter/testing/testing.h"
#include "imgui.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture.h"
#include "impeller/geometry/color.h"
#include "impeller/playground/widgets.h"
#include "impeller/playground/yuv_test_textures.h"
#include "impeller/renderer/context.h"
#include "third_party/abseil-cpp/absl/status/status_matchers.h"

namespace impeller {
namespace testing {

using namespace flutter;

TEST_P(AiksTest, CanRenderColoredRect) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  builder.DrawPath(DlPath::MakeRectXYWH(100.0f, 100.0f, 100.0f, 100.0f), paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderColoredRectPrimitive) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  builder.DrawRect(DlRect::MakeXYWH(100.f, 100.f, 100.f, 100.f), paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

namespace {
using DrawRectProc =
    std::function<void(DisplayListBuilder&, const DlRect&, const DlPaint&)>;

sk_sp<DisplayList> MakeWideStrokedRects(Point scale,
                                        const DrawRectProc& draw_rect) {
  DisplayListBuilder builder;
  builder.Scale(scale.x, scale.y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue().withAlphaF(0.5));
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(30.0f);

  // Each of these 3 sets of rects includes (with different join types):
  // - One rectangle with a gap in the middle
  // - One rectangle with no gap because it is too narrow
  // - One rectangle with no gap because it is too short
  paint.setStrokeJoin(DlStrokeJoin::kBevel);
  draw_rect(builder, DlRect::MakeXYWH(100.0f, 100.0f, 100.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(250.0f, 100.0f, 10.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(100.0f, 250.0f, 100.0f, 10.0f), paint);

  paint.setStrokeJoin(DlStrokeJoin::kRound);
  draw_rect(builder, DlRect::MakeXYWH(350.0f, 100.0f, 100.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(500.0f, 100.0f, 10.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(350.0f, 250.0f, 100.0f, 10.0f), paint);

  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  draw_rect(builder, DlRect::MakeXYWH(600.0f, 100.0f, 100.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(750.0f, 100.0f, 10.0f, 100.0f), paint);
  draw_rect(builder, DlRect::MakeXYWH(600.0f, 250.0f, 100.0f, 10.0f), paint);

  // And now draw 3 rectangles with a stroke width so large that that it
  // overlaps in the middle in both directions (horizontal/vertical).
  paint.setStrokeWidth(110.0f);

  paint.setStrokeJoin(DlStrokeJoin::kBevel);
  draw_rect(builder, DlRect::MakeXYWH(100.0f, 400.0f, 100.0f, 100.0f), paint);

  paint.setStrokeJoin(DlStrokeJoin::kRound);
  draw_rect(builder, DlRect::MakeXYWH(350.0f, 400.0f, 100.0f, 100.0f), paint);

  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  draw_rect(builder, DlRect::MakeXYWH(600.0f, 400.0f, 100.0f, 100.0f), paint);

  return builder.Build();
}
}  // namespace

TEST_P(AiksTest, CanRenderWideStrokedRectWithoutOverlap) {
  ASSERT_TRUE(OpenPlaygroundHere(MakeWideStrokedRects(
      GetContentScale(), [](DisplayListBuilder& builder, const DlRect& rect,
                            const DlPaint& paint) {
        // Draw the rect directly
        builder.DrawRect(rect, paint);
      })));
}

TEST_P(AiksTest, CanRenderWideStrokedRectPathWithoutOverlap) {
  ASSERT_TRUE(OpenPlaygroundHere(MakeWideStrokedRects(
      GetContentScale(), [](DisplayListBuilder& builder, const DlRect& rect,
                            const DlPaint& paint) {
        // Draw the rect as a Path
        builder.DrawPath(DlPath::MakeRect(rect), paint);
      })));
}

TEST_P(AiksTest, CanRenderImage) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kRed());
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));
  builder.DrawImage(image, DlPoint(100.0, 100.0),
                    DlImageSampling::kNearestNeighbor, &paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderInvertedImageWithColorFilter) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kRed());
  paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kYellow(), DlBlendMode::kSrcOver));
  paint.setInvertColors(true);
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  builder.DrawImage(image, DlPoint(100.0, 100.0),
                    DlImageSampling::kNearestNeighbor, &paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Regression test for https://github.com/flutter/flutter/issues/195816.
//
// The display list doesn't reset the shader for ops that don't use one, such
// as saveLayer. So after a draw with an image shader, a later saveLayer's
// paint still carries that image color source, and its color filter used to
// be dropped.
//
// Expected result: on the left, the top-left 100x100 of kalimba.jpg,
// unfiltered. On the right, a solid green square. A white square on the right
// means the layer's color filter was dropped.
TEST_P(AiksTest, SaveLayerColorFilterAppliesAfterImageShaderDraw) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));
  DisplayListBuilder builder;

  // Left: an image shader draw, which leaves an image color source in the
  // display list's paint state. Shows the top-left 100x100 of the image.
  DlPaint shader_paint;
  shader_paint.setColorSource(
      DlColorSource::MakeImage(image, DlTileMode::kClamp, DlTileMode::kClamp));
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), shader_paint);

  // Right: a white square in a layer whose color filter blends green over it
  // with kSrcATop, so the layer comes out solid green.
  builder.Translate(150, 0);
  DlPaint layer_paint;
  layer_paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kGreen(), DlBlendMode::kSrcATop));
  builder.SaveLayer(std::nullopt, &layer_paint);
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100),
                   DlPaint(DlColor::kWhite()));
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Regression test for https://github.com/flutter/flutter/issues/195816.
//
// Like SaveLayerColorFilterAppliesAfterImageShaderDraw, but for drawImageRect,
// which also doesn't reset the shader. Its paint still carries the earlier
// image color source, and its invert colors filter used to be dropped.
//
// Expected result: on the left, the top-left 100x100 of kalimba.jpg,
// unfiltered. On the right, the whole of kalimba.jpg scaled into 100x100 with
// its colors inverted. Normal colors on the right mean the filter was dropped.
TEST_P(AiksTest, DrawImageColorFilterAppliesAfterImageShaderDraw) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));
  DisplayListBuilder builder;

  // Left: an image shader draw, which leaves an image color source in the
  // display list's paint state. Shows the top-left 100x100 of the image.
  DlPaint shader_paint;
  shader_paint.setColorSource(
      DlColorSource::MakeImage(image, DlTileMode::kClamp, DlTileMode::kClamp));
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), shader_paint);

  // Right: the whole image scaled into 100x100, with inverted colors.
  builder.Translate(150, 0);
  DlPaint image_paint;
  image_paint.setInvertColors(true);
  builder.DrawImageRect(image, DlRect::MakeXYWH(0, 0, 100, 100),
                        DlImageSampling::kLinear, &image_paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderColorFilterWithInvertColors) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kRed());
  paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kYellow(), DlBlendMode::kSrcOver));
  paint.setInvertColors(true);

  builder.DrawRect(DlRect::MakeLTRB(0, 0, 100, 100), paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderColorFilterWithInvertColorsDrawPaint) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kRed());
  paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kYellow(), DlBlendMode::kSrcOver));
  paint.setInvertColors(true);

  builder.DrawPaint(paint);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

namespace {
bool GenerateMipmap(const std::shared_ptr<Context>& context,
                    std::shared_ptr<Texture> texture,
                    std::string_view label) {
  auto buffer = context->CreateCommandBuffer();
  if (!buffer) {
    return false;
  }
  auto pass = buffer->CreateBlitPass();
  if (!pass) {
    return false;
  }
  pass->GenerateMipmap(std::move(texture), label);

  pass->EncodeCommands();
  return context->GetCommandQueue()->Submit({buffer}).ok();
}

void CanRenderTiledTexture(AiksTest* aiks_test,
                           DlTileMode tile_mode,
                           Matrix local_matrix = {}) {
  auto context = aiks_test->GetContext();
  ASSERT_TRUE(context);
  auto texture = aiks_test->CreateTextureForFixture("table_mountain_nx.png",
                                                    /*enable_mipmapping=*/true);
  GenerateMipmap(context, texture, "table_mountain_nx");
  auto image = DlImageImpeller::Make(texture);
  auto color_source = DlColorSource::MakeImage(
      image, tile_mode, tile_mode, DlImageSampling::kNearestNeighbor,
      &local_matrix);

  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kWhite());
  paint.setColorSource(color_source);

  builder.Scale(aiks_test->GetContentScale().x, aiks_test->GetContentScale().y);
  builder.Translate(100.0f, 100.0f);
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 600, 600), paint);

  // Should not change the image.
  constexpr auto stroke_width = 64;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(stroke_width);
  if (tile_mode == DlTileMode::kDecal) {
    builder.DrawRect(DlRect::MakeXYWH(stroke_width, stroke_width, 600, 600),
                     paint);
  } else {
    builder.DrawRect(DlRect::MakeXYWH(0, 0, 600, 600), paint);
  }

  {
    // Should not change the image.
    DlPathBuilder path_builder;
    path_builder.AddCircle(DlPoint(150, 150), 150);
    path_builder.AddRoundRect(
        RoundRect::MakeRectXY(DlRect::MakeLTRB(300, 300, 600, 600), 10, 10));
    DlPath path = path_builder.TakePath();

    // Make sure path cannot be simplified...
    EXPECT_FALSE(path.IsRect(nullptr));
    EXPECT_FALSE(path.IsOval(nullptr));
    EXPECT_FALSE(path.IsRoundRect(nullptr));

    // Make sure path will not trigger the optimal convex code
    EXPECT_FALSE(path.IsConvex());

    paint.setDrawStyle(DlDrawStyle::kFill);
    builder.DrawPath(path, paint);
  }

  {
    // Should not change the image. Tests the Convex short-cut code.

    // To avoid simplification, construct an explicit circle using conics.
    constexpr float kConicWeight = 0.707106781f;  // sqrt(2)/2
    const DlPath path = DlPathBuilder()
                            .MoveTo({150, 300})
                            .ConicCurveTo({300, 300}, {300, 450}, kConicWeight)
                            .ConicCurveTo({300, 600}, {150, 600}, kConicWeight)
                            .ConicCurveTo({0, 600}, {0, 450}, kConicWeight)
                            .ConicCurveTo({0, 300}, {150, 300}, kConicWeight)
                            .Close()
                            .TakePath();

    // Make sure path cannot be simplified...
    EXPECT_FALSE(path.IsRect(nullptr));
    EXPECT_FALSE(path.IsOval(nullptr));
    EXPECT_FALSE(path.IsRoundRect(nullptr));

    // But check that we will trigger the optimal convex code
    EXPECT_TRUE(path.IsConvex());

    paint.setDrawStyle(DlDrawStyle::kFill);
    builder.DrawPath(path, paint);
  }

  ASSERT_TRUE(aiks_test->OpenPlaygroundHere(builder.Build()));
}
}  // namespace

TEST_P(AiksTest, CanRenderTiledTextureClamp) {
  CanRenderTiledTexture(this, DlTileMode::kClamp);
}

TEST_P(AiksTest, CanRenderTiledTextureRepeat) {
  CanRenderTiledTexture(this, DlTileMode::kRepeat);
}

TEST_P(AiksTest, CanRenderTiledTextureMirror) {
  CanRenderTiledTexture(this, DlTileMode::kMirror);
}

TEST_P(AiksTest, CanRenderTiledTextureDecal) {
  CanRenderTiledTexture(this, DlTileMode::kDecal);
}

TEST_P(AiksTest, CanRenderTiledTextureClampWithTranslate) {
  CanRenderTiledTexture(this, DlTileMode::kClamp,
                        Matrix::MakeTranslation({172.f, 172.f, 0.f}));
}

// Checks that a rect filled with an image shader shows the part of the image
// under the rect, when the rect is smaller than the image and the contents are
// snapshotted. That happens with SDF rendering, with an image filter and with a
// mask blur. The snapshot used to be the whole image stretched over the rect.
//
// Expected result: four squares, each showing the same crop of kalimba.jpg
// (the wood around the sound hole). Top left: the image shader rect. Top
// right: the same crop drawn with drawImageRect, as a reference. Bottom left:
// the image shader rect with a blur image filter. Bottom right: the image
// shader rect with a blur mask filter. A square showing the whole kalimba
// shrunk into it means the image was stretched instead of cropped.
TEST_P(AiksTest, ImageShaderRectSmallerThanImageIsCropped) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));
  // Inside the 664x418 image. The image shader is in local space, so each
  // square below samples this same region of the image.
  const DlRect rect = DlRect::MakeXYWH(200, 100, 150, 150);

  DlPaint shader_paint;
  shader_paint.setColorSource(
      DlColorSource::MakeImage(image, DlTileMode::kClamp, DlTileMode::kClamp));

  DisplayListBuilder builder;
  builder.Translate(-150, -50);

  // Top left: the image shader rect.
  builder.DrawRect(rect, shader_paint);

  // Top right: the reference crop, drawn with drawImageRect.
  builder.DrawImageRect(image, rect, rect.Shift(200, 0),
                        DlImageSampling::kLinear);

  // Bottom left: the image shader rect with a blur image filter.
  builder.Save();
  builder.Translate(0, 200);
  DlPaint image_filter_paint = shader_paint;
  image_filter_paint.setImageFilter(
      DlImageFilter::MakeBlur(2, 2, DlTileMode::kDecal));
  builder.DrawRect(rect, image_filter_paint);
  builder.Restore();

  // Bottom right: the image shader rect with a blur mask filter.
  builder.Save();
  builder.Translate(200, 200);
  DlPaint mask_filter_paint = shader_paint;
  mask_filter_paint.setMaskFilter(
      DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 4));
  builder.DrawRect(rect, mask_filter_paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderImageRect) {
  DisplayListBuilder builder;
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DlISize image_half_size =
      DlISize(image->GetSize().width * 0.5f, image->GetSize().height * 0.5f);

  // Render the bottom right quarter of the source image in a stretched rect.
  auto source_rect = DlRect::MakeSize(image_half_size);
  source_rect =
      source_rect.Shift(image_half_size.width, image_half_size.height);

  builder.DrawImageRect(image, source_rect,
                        DlRect::MakeXYWH(100, 100, 600, 600),
                        DlImageSampling::kNearestNeighbor);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, DrawImageRectSrcOutsideBounds) {
  DisplayListBuilder builder;
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  // Use a source rect that is partially outside the bounds of the image.
  auto source_rect = DlRect::MakeXYWH(
      image->GetSize().width * 0.25f, image->GetSize().height * 0.4f,
      image->GetSize().width, image->GetSize().height);

  auto dest_rect = DlRect::MakeXYWH(100, 100, 600, 600);

  DlPaint paint;
  paint.setColor(DlColor::kMidGrey());
  builder.DrawRect(dest_rect, paint);

  builder.DrawImageRect(image, source_rect, dest_rect,
                        DlImageSampling::kNearestNeighbor);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderSimpleClips) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  auto draw = [&builder](const DlPaint& paint, Scalar x, Scalar y) {
    builder.Save();
    builder.Translate(x, y);
    {
      builder.Save();
      builder.ClipRect(DlRect::MakeLTRB(50, 50, 150, 150));
      builder.DrawPaint(paint);
      builder.Restore();
    }
    {
      builder.Save();
      builder.ClipOval(DlRect::MakeLTRB(200, 50, 300, 150));
      builder.DrawPaint(paint);
      builder.Restore();
    }
    {
      builder.Save();
      builder.ClipRoundRect(
          DlRoundRect::MakeRectXY(DlRect::MakeLTRB(50, 200, 150, 300), 20, 20));
      builder.DrawPaint(paint);
      builder.Restore();
    }
    {
      builder.Save();
      builder.ClipRoundRect(DlRoundRect::MakeRectXY(
          DlRect::MakeLTRB(200, 230, 300, 270), 20, 20));
      builder.DrawPaint(paint);
      builder.Restore();
    }
    {
      builder.Save();
      builder.ClipRoundRect(DlRoundRect::MakeRectXY(
          DlRect::MakeLTRB(230, 200, 270, 300), 20, 20));
      builder.DrawPaint(paint);
      builder.Restore();
    }
    builder.Restore();
  };

  paint.setColor(DlColor::kBlue());
  draw(paint, 0, 0);

  DlColor gradient_colors[7] = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0),
  };
  Scalar stops[7] = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = CreateTextureForFixture("airplane.jpg",
                                         /*enable_mipmapping=*/true);
  auto image = DlImageImpeller::Make(texture);

  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(500, 600), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  draw(paint, 0, 300);

  paint.setColorSource(
      DlColorSource::MakeImage(image, DlTileMode::kRepeat, DlTileMode::kRepeat,
                               DlImageSampling::kNearestNeighbor));
  draw(paint, 300, 0);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanSaveLayerStandalone) {
  DisplayListBuilder builder;

  DlPaint red;
  red.setColor(DlColor::kRed());

  DlPaint alpha;
  alpha.setColor(DlColor::kRed().modulateOpacity(0.5));

  builder.SaveLayer(std::nullopt, &alpha);

  builder.DrawCircle(DlPoint(125, 125), 125, red);

  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderDifferentShapesWithSameColorSource) {
  DisplayListBuilder builder;
  DlPaint paint;

  DlColor colors[2] = {
      DlColor::RGBA(0.9568, 0.2627, 0.2118, 1.0),
      DlColor::RGBA(0.1294, 0.5882, 0.9529, 1.0),
  };
  DlScalar stops[2] = {
      0.0,
      1.0,
  };

  paint.setColorSource(DlColorSource::MakeLinear(
      /*start_point=*/DlPoint(0, 0),     //
      /*end_point=*/DlPoint(100, 100),   //
      /*stop_count=*/2,                  //
      /*colors=*/colors,                 //
      /*stops=*/stops,                   //
      /*tile_mode=*/DlTileMode::kRepeat  //
      ));

  builder.Save();
  builder.Translate(100, 100);
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), paint);
  builder.Restore();

  builder.Save();
  builder.Translate(100, 400);
  builder.DrawCircle(DlPoint(100, 100), 100, paint);
  builder.Restore();
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderRoundedRectWithNonUniformRadii) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kRed());

  RoundingRadii radii = {
      .top_left = DlSize(50, 25),
      .top_right = DlSize(25, 50),
      .bottom_left = DlSize(25, 50),
      .bottom_right = DlSize(50, 25),
  };
  DlRoundRect rrect =
      DlRoundRect::MakeRectRadii(DlRect::MakeXYWH(100, 100, 500, 500), radii);

  builder.DrawRoundRect(rrect, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderRoundedRectWithUniformRadii) {
  Scalar top_left = 20.f;
  Scalar top_right = 40.f;
  Scalar bottom_left = 60.f;
  Scalar bottom_right = 80.f;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("top_left", &top_left, 0, 250);
      ImGui::SliderFloat("top_right", &top_right, 0, 250);
      ImGui::SliderFloat("bottom_left", &bottom_left, 0, 250);
      ImGui::SliderFloat("bottom_right", &bottom_right, 0, 250);
      ImGui::End();
    }

    DisplayListBuilder builder;
    DlPaint paint;
    paint.setColor(DlColor::kRed());

    RoundingRadii radii = {
        .top_left = DlSize(top_left, top_left),
        .top_right = DlSize(top_right, top_right),
        .bottom_left = DlSize(bottom_left, bottom_left),
        .bottom_right = DlSize(bottom_right, bottom_right),
    };
    DlRoundRect rrect =
        DlRoundRect::MakeRectRadii(DlRect::MakeXYWH(100, 100, 500, 500), radii);

    builder.DrawRoundRect(rrect, paint);
    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, CanDrawPaint) {
  auto medium_turquoise =
      DlColor::RGBA(72.0f / 255.0f, 209.0f / 255.0f, 204.0f / 255.0f, 1.0f);

  DisplayListBuilder builder;
  builder.Scale(0.2, 0.2);
  builder.DrawPaint(DlPaint().setColor(medium_turquoise));
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanDrawPaintMultipleTimes) {
  auto medium_turquoise =
      DlColor::RGBA(72.0f / 255.0f, 209.0f / 255.0f, 204.0f / 255.0f, 1.0f);
  auto orange_red =
      DlColor::RGBA(255.0f / 255.0f, 69.0f / 255.0f, 0.0f / 255.0f, 1.0f);

  DisplayListBuilder builder;
  builder.Scale(0.2, 0.2);
  builder.DrawPaint(DlPaint().setColor(medium_turquoise));
  builder.DrawPaint(DlPaint().setColor(orange_red.modulateOpacity(0.5f)));
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedRectsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::kPurple());
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(20.0f);

  DlPaint thin_paint = paint;
  thin_paint.setColor(DlColor::kYellow());
  thin_paint.setStrokeWidth(0.0f);

  DlRect rect = DlRect::MakeLTRB(10, 10, 90, 90);
  DlRect thin_tall_rect = DlRect::MakeLTRB(120, 10, 120, 90);
  DlRect thin_wide_rect = DlRect::MakeLTRB(10, 120, 90, 120);
  DlRect empty_rect = DlRect::MakeLTRB(120, 120, 120, 120);

  // We draw the following sets of rectangles:
  //
  //      A     E     X
  //                  X
  //      B     F     X
  //                  X
  //      C  D  G  H  X
  //
  // Purple A,B,C,D are all drawn with stroke width 20 (non-overflowing).
  // Each of those sets has 4 rectangles of dimension 80x80, 80x0, 0x80,
  // and 0,0 to demonstrate the basic behavior and also the behavior of
  // empty dimensions.
  //
  // Blue E,F,G,H are the same 80x80 rectangles, but with an overflowing
  // stroke width of 120 to show the behavior with degenerately large
  // stroke widths.
  //
  // A,E are drawn with Bevel joins.
  // B,F are drawn with Round joins.
  // C,G are drawn with Miter joins and a large enough miter limit.
  // D,H are drawn with Miter joins and a too small miter limit (== Bevel).
  //
  // All orange X rectangles are drawn with round joins and increasing stroke
  // widths to demonstrate fidelity of the rounding code at various arc sizes.
  // These X rectangles also help test that the variable sizing estimates in
  // the round join code are accurate.

  // rects (A)
  paint.setStrokeJoin(DlStrokeJoin::kBevel);
  builder.DrawRect(rect.Shift({100, 100}), paint);
  builder.DrawRect(rect.Shift({100, 100}), thin_paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 100}), paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 100}), thin_paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 100}), paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 100}), thin_paint);
  builder.DrawRect(empty_rect.Shift({100, 100}), paint);
  builder.DrawRect(empty_rect.Shift({100, 100}), thin_paint);

  // rects (B)
  paint.setStrokeJoin(DlStrokeJoin::kRound);
  builder.DrawRect(rect.Shift({100, 300}), paint);
  builder.DrawRect(rect.Shift({100, 300}), thin_paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 300}), paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 300}), thin_paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 300}), paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 300}), thin_paint);
  builder.DrawRect(empty_rect.Shift({100, 300}), paint);
  builder.DrawRect(empty_rect.Shift({100, 300}), thin_paint);

  // rects (C)
  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  paint.setStrokeMiter(kSqrt2 + flutter::kEhCloseEnough);
  builder.DrawRect(rect.Shift({100, 500}), paint);
  builder.DrawRect(rect.Shift({100, 500}), thin_paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 500}), paint);
  builder.DrawRect(thin_tall_rect.Shift({100, 500}), thin_paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 500}), paint);
  builder.DrawRect(thin_wide_rect.Shift({100, 500}), thin_paint);
  builder.DrawRect(empty_rect.Shift({100, 500}), paint);
  builder.DrawRect(empty_rect.Shift({100, 500}), thin_paint);

  // rects (D)
  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  paint.setStrokeMiter(kSqrt2 - flutter::kEhCloseEnough);
  builder.DrawRect(rect.Shift({300, 500}), paint);
  builder.DrawRect(rect.Shift({300, 500}), thin_paint);
  builder.DrawRect(thin_tall_rect.Shift({300, 500}), paint);
  builder.DrawRect(thin_tall_rect.Shift({300, 500}), thin_paint);
  builder.DrawRect(thin_wide_rect.Shift({300, 500}), paint);
  builder.DrawRect(thin_wide_rect.Shift({300, 500}), thin_paint);
  builder.DrawRect(empty_rect.Shift({300, 500}), paint);
  builder.DrawRect(empty_rect.Shift({300, 500}), thin_paint);

  paint.setStrokeWidth(120.0f);
  paint.setColor(DlColor::kBlue());
  rect = rect.Expand(-20);

  // rect (E)
  paint.setStrokeJoin(DlStrokeJoin::kBevel);
  builder.DrawRect(rect.Shift({500, 100}), paint);
  builder.DrawRect(rect.Shift({500, 100}), thin_paint);

  // rect (F)
  paint.setStrokeJoin(DlStrokeJoin::kRound);
  builder.DrawRect(rect.Shift({500, 300}), paint);
  builder.DrawRect(rect.Shift({500, 300}), thin_paint);

  // rect (G)
  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  paint.setStrokeMiter(kSqrt2 + flutter::kEhCloseEnough);
  builder.DrawRect(rect.Shift({500, 500}), paint);
  builder.DrawRect(rect.Shift({500, 500}), thin_paint);

  // rect (H)
  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  paint.setStrokeMiter(kSqrt2 - flutter::kEhCloseEnough);
  builder.DrawRect(rect.Shift({700, 500}), paint);
  builder.DrawRect(rect.Shift({700, 500}), thin_paint);

  DlPaint round_mock_paint;
  round_mock_paint.setColor(DlColor::kGreen());
  round_mock_paint.setDrawStyle(DlDrawStyle::kFill);

  // array of rects (X)
  Scalar x = 900;
  Scalar y = 50;
  for (int i = 0; i < 15; i++) {
    paint.setStrokeWidth(i);
    paint.setColor(DlColor::kOrange());
    paint.setStrokeJoin(DlStrokeJoin::kRound);
    builder.DrawRect(DlRect::MakeXYWH(x, y, 30, 30), paint);
    y += 32 + i;
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, FilledCirclesRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  const int color_count = 3;
  DlColor colors[color_count] = {
      DlColor::kBlue(),
      DlColor::kGreen(),
      DlColor::RGBA(220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f, 1.0f),
  };

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  int c_index = 0;
  int radius = 600;
  while (radius > 0) {
    paint.setColor(colors[(c_index++) % color_count]);
    builder.DrawCircle(DlPoint(10, 10), radius, paint);
    if (radius > 30) {
      radius -= 10;
    } else {
      radius -= 2;
    }
  }

  DlColor gradient_colors[7] = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0),
  };
  DlScalar stops[7] = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = CreateTextureForFixture("airplane.jpg",
                                         /*enable_mipmapping=*/true);
  auto image = DlImageImpeller::Make(texture);

  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(500, 600), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  builder.DrawCircle(DlPoint(500, 600), 100, paint);

  DlMatrix local_matrix = DlMatrix::MakeTranslation({700, 200});
  paint.setColorSource(DlColorSource::MakeImage(
      image, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kNearestNeighbor, &local_matrix));
  builder.DrawCircle(DlPoint(800, 300), 100, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, DrawThinStrokedCircle) {
  auto callback = [&]() {
    static float stroked_radius = 100.0;
    static float stroke_width = 0.0;
    static float stroke_width_fine = 2.0;
    static float stroked_alpha = 255.0;
    static float stroked_scale[2] = {1.0, 1.0};

    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Stroked Radius", &stroked_radius, 0, 500);
      ImGui::SliderFloat("Stroked Width", &stroke_width, 0, 500);
      ImGui::SliderFloat("Stroked Width Fine", &stroke_width_fine, 0, 5);
      ImGui::SliderFloat("Stroked Alpha", &stroked_alpha, 0, 10.0);
      ImGui::SliderFloat2("Stroked Scale", stroked_scale, 0, 10.0);
      ImGui::End();
    }

    flutter::DisplayListBuilder builder;

    DlPaint background_paint;
    background_paint.setColor(DlColor(1, 0.1, 0.1, 0.1, DlColorSpace::kSRGB));
    builder.DrawPaint(background_paint);

    flutter::DlPaint paint;

    paint.setColor(flutter::DlColor::kRed().withAlpha(stroked_alpha));
    paint.setDrawStyle(flutter::DlDrawStyle::kStroke);
    paint.setStrokeWidth(stroke_width + stroke_width_fine);
    builder.Save();
    builder.Translate(250, 250);
    builder.Scale(stroked_scale[0], stroked_scale[1]);
    builder.Translate(-250, -250);
    builder.DrawCircle(DlPoint(250, 250), stroked_radius, paint);
    builder.Restore();
    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, StrokedCirclesRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  const int color_count = 3;
  DlColor colors[color_count] = {
      DlColor::kBlue(),
      DlColor::kGreen(),
      DlColor::RGBA(220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f, 1.0f),
  };

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  int c_index = 0;

  auto draw = [&paint, &colors, &c_index](DlCanvas& canvas, DlPoint center,
                                          Scalar r, Scalar dr, int n) {
    for (int i = 0; i < n; i++) {
      paint.setColor(colors[(c_index++) % color_count]);
      canvas.DrawCircle(center, r, paint);
      r += dr;
    }
  };

  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(1);
  draw(builder, DlPoint(10, 10), 2, 2, 14);  // r = [2, 28], covers [1,29]
  paint.setStrokeWidth(5);
  draw(builder, DlPoint(10, 10), 35, 10, 56);  // r = [35, 585], covers [30,590]

  DlColor gradient_colors[7] = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0),
  };
  DlScalar stops[7] = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = CreateTextureForFixture("airplane.jpg",
                                         /*enable_mipmapping=*/true);
  auto image = DlImageImpeller::Make(texture);

  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(500, 600), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  draw(builder, DlPoint(500, 600), 5, 10, 10);

  DlMatrix local_matrix = DlMatrix::MakeTranslation({700, 200});
  paint.setColorSource(DlColorSource::MakeImage(
      image, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kNearestNeighbor, &local_matrix));
  draw(builder, DlPoint(800, 300), 5, 10, 10);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Circles much larger than the window. The shape-local coordinates near the
// visible edges are in the thousands, which the UberSDF shader must handle
// without losing precision (e.g. on GPUs that run mediump at fp16).
TEST_P(AiksTest, LargeCirclesRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  // A filled circle whose edge crosses the left half of the window.
  paint.setColor(DlColor::kBlue());
  builder.DrawCircle(DlPoint(-600, 400), 1000, paint);

  // A thin stroked circle whose edge crosses the bottom right of the window.
  paint.setColor(DlColor::kRed());
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(4);
  builder.DrawCircle(DlPoint(1600, 1300), 1100, paint);

  // A wide stroked circle centered off the top of the window.
  paint.setColor(DlColor::kGreen());
  paint.setStrokeWidth(150);
  builder.DrawCircle(DlPoint(700, -1500), 1700, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

namespace {
DlPath ManuallyConstructCirclePath(Scalar radius) {
  DlPathBuilder path_builder;
  // Circle as 4 cubic bezier segments (standard circle approximation)
  // Using kappa = 0.5522847498 for circular arc approximation
  const Scalar k = 0.5522847498f;

  path_builder.MoveTo(DlPoint(0.0f, -radius));  // Top
  // Top to Right
  path_builder.CubicCurveTo(DlPoint(radius * k, -radius),  //
                            DlPoint(radius, -radius * k),  //
                            DlPoint(radius, 0.0f));
  // Right to Bottom
  path_builder.CubicCurveTo(DlPoint(radius, radius * k),  //
                            DlPoint(radius * k, radius),  //
                            DlPoint(0.0f, radius));
  // Bottom to Left
  path_builder.CubicCurveTo(DlPoint(-radius * k, radius),  //
                            DlPoint(-radius, radius * k),  //
                            DlPoint(-radius, 0.0f));
  // Left to Top
  path_builder.CubicCurveTo(DlPoint(-radius, -radius * k),  //
                            DlPoint(-radius * k, -radius),  //
                            DlPoint(0.0f, -radius));
  path_builder.Close();
  return path_builder.TakePath();
}

void DrawStrokedAndFilledCirclesWithZoom(AiksTest* test,
                                         Scalar zoom,
                                         Scalar radius,
                                         Scalar stroke_width) {
  DisplayListBuilder builder;
  builder.Scale(test->GetContentScale().x, test->GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint fill_paint;
  fill_paint.setColor(DlColor::kBlue());

  DlPaint stroke_paint;
  stroke_paint.setColor(DlColor::kGreen());
  stroke_paint.setDrawStyle(DlDrawStyle::kStroke);
  stroke_paint.setStrokeWidth(stroke_width);

  DlPath path = ManuallyConstructCirclePath(radius);

  constexpr Scalar kLeftX = 300.0f;
  constexpr Scalar kRightX = 680.0f;
  constexpr Scalar kTopY = 200.0f;
  constexpr Scalar kBottomY = 580.0f;

  // Upper left quadrant is fill + stroke
  builder.Save();
  builder.Translate(kLeftX, kTopY);
  builder.Scale(zoom, zoom);
  builder.DrawPath(path, fill_paint);
  builder.DrawPath(path, stroke_paint);
  builder.Restore();

  // Upper right quadrant is fill only
  builder.Save();
  builder.Translate(kRightX, kTopY);
  builder.Scale(zoom, zoom);
  builder.DrawPath(path, fill_paint);
  builder.Restore();

  // Lower left quadrant is stroke only
  builder.Save();
  builder.Translate(kLeftX, kBottomY);
  builder.Scale(zoom, zoom);
  builder.DrawPath(path, stroke_paint);
  builder.Restore();

  // Lower right quadrant is a filled circle the size of the radius and
  // the stroke combined for comparison to the stroked outlines.
  builder.Save();
  builder.Translate(kRightX, kBottomY);
  builder.Scale(zoom, zoom);
  builder.DrawCircle({}, radius + stroke_width * 0.5f, fill_paint);
  builder.Restore();

  ASSERT_TRUE(test->OpenPlaygroundHere(builder.Build()));
}
}  // namespace

TEST_P(AiksTest, ZoomedStrokedPathRendersCorrectly) {
  DrawStrokedAndFilledCirclesWithZoom(this, /*zoom=*/80.0f, /*radius=*/2.0f,
                                      /*stroke_width=*/0.05f);
}

TEST_P(AiksTest, StrokedPathWithLargeStrokeWidthRendersCorrectly) {
  DrawStrokedAndFilledCirclesWithZoom(this, /*zoom=*/1.0f, /*radius=*/1.0f,
                                      /*stroke_width=*/5.0f);
}

TEST_P(AiksTest, FilledEllipsesRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  const int color_count = 3;
  DlColor colors[color_count] = {
      DlColor::kBlue(),
      DlColor::kGreen(),
      DlColor::RGBA(220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f, 1.0f),
  };

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  int c_index = 0;
  int long_radius = 600;
  int short_radius = 600;
  while (long_radius > 0 && short_radius > 0) {
    paint.setColor(colors[(c_index++) % color_count]);
    builder.DrawOval(
        DlRect::MakeEllipseBounds({10, 10}, Size(long_radius, short_radius)),
        paint);
    builder.DrawOval(
        DlRect::MakeEllipseBounds({1000, 750}, Size(short_radius, long_radius)),
        paint);
    if (short_radius > 30) {
      short_radius -= 10;
      long_radius -= 5;
    } else {
      short_radius -= 2;
      long_radius -= 1;
    }
  }

  DlColor gradient_colors[7] = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0),
  };
  DlScalar stops[7] = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = CreateTextureForFixture("airplane.jpg",
                                         /*enable_mipmapping=*/true);
  auto image = DlImageImpeller::Make(texture);

  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));

  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(300, 650), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  builder.DrawOval(DlRect::MakeXYWH(200, 625, 200, 50), paint);
  builder.DrawOval(DlRect::MakeXYWH(275, 550, 50, 200), paint);

  DlMatrix local_matrix = DlMatrix::MakeTranslation({610, 15});
  paint.setColorSource(DlColorSource::MakeImage(
      image, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kNearestNeighbor, &local_matrix));
  builder.DrawOval(DlRect::MakeXYWH(610, 90, 200, 50), paint);
  builder.DrawOval(DlRect::MakeXYWH(685, 15, 50, 200), paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

namespace {
struct ArcFarmOptions {
  bool use_center = false;
  bool full_circles = false;
  bool sweeps_over_360 = false;
  Scalar vertical_scale = 1.0f;
};

void RenderArcFarm(DisplayListBuilder& builder,
                   const DlPaint& paint,
                   const ArcFarmOptions& opts) {
  builder.Save();
  builder.Translate(50, 50);
  const Rect arc_bounds = Rect::MakeLTRB(0, 0, 42, 42 * opts.vertical_scale);
  const int sweep_limit = opts.sweeps_over_360 ? 420 : 360;
  for (int start = 0; start <= 360; start += 30) {
    builder.Save();
    for (int sweep = 30; sweep <= sweep_limit; sweep += 30) {
      builder.DrawArc(arc_bounds, start, opts.full_circles ? 360 : sweep,
                      opts.use_center, paint);
      builder.Translate(50, 0);
    }
    builder.Restore();
    builder.Translate(0, 50);
  }
  builder.Restore();
}

void RenderArcFarmForOverlappingCapsTest(DisplayListBuilder& builder,
                                         const DlPaint& paint) {
  builder.Save();
  builder.Translate(40, 30);
  const Rect arc_bounds = Rect::MakeLTRB(0, 0, 40, 40);
  for (int stroke_width = 10; stroke_width <= 40; stroke_width += 3) {
    DlPaint modified_paint = DlPaint(paint);
    modified_paint.setStrokeWidth(stroke_width);
    builder.Save();
    for (int sweep = 160; sweep <= 360; sweep += 20) {
      builder.DrawArc(arc_bounds, 0, sweep, false, modified_paint);
      builder.Translate(84, 0);
    }
    builder.Restore();
    builder.Translate(0, 44 + stroke_width);
  }
  builder.Restore();
}
}  // namespace

TEST_P(AiksTest, FilledArcsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, TranslucentFilledArcsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue().modulateOpacity(0.5));

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, FilledArcsRenderCorrectlyWithCenter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = true,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, NonSquareFilledArcsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                    .vertical_scale = 0.8f,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, NonSquareFilledArcsRenderCorrectlyWithCenter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = true,
                    .full_circles = false,
                    .vertical_scale = 0.8f,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithButtEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeCap(DlStrokeCap::kButt);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithSquareEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeCap(DlStrokeCap::kSquare);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithTranslucencyAndSquareEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeCap(DlStrokeCap::kSquare);
  paint.setColor(DlColor::kBlue().modulateOpacity(0.5));

  RenderArcFarmForOverlappingCapsTest(builder, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithRoundEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeCap(DlStrokeCap::kRound);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithTranslucencyAndRoundEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeCap(DlStrokeCap::kRound);
  paint.setColor(DlColor::kBlue().modulateOpacity(0.5));

  RenderArcFarmForOverlappingCapsTest(builder, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithBevelJoinsAndCenter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeJoin(DlStrokeJoin::kBevel);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = true,
                    .full_circles = false,
                    .sweeps_over_360 = true,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithMiterJoinsAndCenter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeJoin(DlStrokeJoin::kMiter);
  // Default miter of 4.0 does a miter on all of the centers, but
  // using 3.0 will show some bevels on the widest interior angles...
  paint.setStrokeMiter(3.0f);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = true,
                    .full_circles = false,
                    .sweeps_over_360 = true,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithRoundJoinsAndCenter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeJoin(DlStrokeJoin::kRound);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = true,
                    .full_circles = false,
                    .sweeps_over_360 = true,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithSquareAndButtEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(8.0f);
  paint.setStrokeCap(DlStrokeCap::kSquare);
  paint.setColor(DlColor::kRed());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  paint.setStrokeCap(DlStrokeCap::kButt);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsRenderCorrectlyWithSquareAndButtAndRoundEnds) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(8.0f);
  paint.setStrokeCap(DlStrokeCap::kSquare);
  paint.setColor(DlColor::kRed());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  paint.setStrokeCap(DlStrokeCap::kRound);
  paint.setColor(DlColor::kGreen());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  paint.setStrokeCap(DlStrokeCap::kButt);
  paint.setColor(DlColor::kBlue());

  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, StrokedArcsCoverFullArcWithButtEnds) {
  // This test compares the rendering of a full circle arc against a partial
  // arc by drawing a one over the other in high contrast. If the partial
  // arc misses any pixels that were drawn by the full arc, there will be
  // some "pixel dirt" around the missing "erased" parts of the arcs. This
  // case arises while rendering a CircularProgressIndicator with a background
  // color where we want the rendering of the background full arc to hit the
  // same pixels around the edges as the partial arc that covers it.
  //
  // In this case we draw a full blue circle and then draw a partial arc
  // over it in the background color (white).

  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(6.0f);
  paint.setStrokeCap(DlStrokeCap::kButt);
  paint.setColor(DlColor::kBlue());

  // First draw full circles in blue to establish the pixels to be erased
  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = true,
                });

  paint.setColor(DlColor::kWhite());

  // Then draw partial arcs in white over the circles to "erase" them
  RenderArcFarm(builder, paint,
                {
                    .use_center = false,
                    .full_circles = false,
                });

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, FilledRoundRectsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  const int color_count = 3;
  DlColor colors[color_count] = {
      DlColor::kBlue(),
      DlColor::kGreen(),
      DlColor::RGBA(220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f, 1.0f),
  };

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  int c_index = 0;
  for (int i = 0; i < 4; i++) {
    for (int j = 0; j < 4; j++) {
      paint.setColor(colors[(c_index++) % color_count]);
      builder.DrawRoundRect(
          DlRoundRect::MakeRectXY(
              DlRect::MakeXYWH(i * 100 + 10, j * 100 + 20, 80, 80),  //
              i * 5 + 10, j * 5 + 10),
          paint);
    }
  }
  paint.setColor(colors[(c_index++) % color_count]);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeXYWH(10, 420, 380, 80), 40, 40),
      paint);
  paint.setColor(colors[(c_index++) % color_count]);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeXYWH(410, 20, 80, 380), 40, 40),
      paint);

  DlColor gradient_colors[7] = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0),
  };
  DlScalar stops[7] = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = CreateTextureForFixture("airplane.jpg",
                                         /*enable_mipmapping=*/true);
  auto image = DlImageImpeller::Make(texture);

  paint.setColor(DlColor::kWhite().modulateOpacity(0.1));
  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(550, 550), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  for (int i = 1; i <= 10; i++) {
    int j = 11 - i;
    builder.DrawRoundRect(
        DlRoundRect::MakeRectXY(DlRect::MakeLTRB(550 - i * 20, 550 - j * 20,  //
                                                 550 + i * 20, 550 + j * 20),
                                i * 10, j * 10),
        paint);
  }

  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));
  paint.setColorSource(DlColorSource::MakeRadial(
      DlPoint(200, 650), 75, 7, gradient_colors, stops, DlTileMode::kMirror));
  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeLTRB(100, 610, 300, 690), 40, 40),
      paint);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeLTRB(160, 550, 240, 750), 40, 40),
      paint);

  paint.setColor(DlColor::kWhite().modulateOpacity(0.1));
  DlMatrix local_matrix = DlMatrix::MakeTranslation({520, 20});
  paint.setColorSource(DlColorSource::MakeImage(
      image, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kNearestNeighbor, &local_matrix));
  for (int i = 1; i <= 10; i++) {
    int j = 11 - i;
    builder.DrawRoundRect(
        DlRoundRect::MakeRectXY(DlRect::MakeLTRB(720 - i * 20, 220 - j * 20,  //
                                                 720 + i * 20, 220 + j * 20),
                                i * 10, j * 10),
        paint);
  }

  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));
  local_matrix = DlMatrix::MakeTranslation({800, 300});
  paint.setColorSource(DlColorSource::MakeImage(
      image, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kNearestNeighbor, &local_matrix));
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeLTRB(800, 410, 1000, 490), 40, 40),
      paint);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectXY(DlRect::MakeLTRB(860, 350, 940, 550), 40, 40),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, SolidColorCirclesOvalsRRectsMaskBlurCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 1.0f));

  builder.DrawPaint(DlPaint().setColor(DlColor::kWhite()));

  paint.setColor(
      DlColor::RGBA(220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f, 1.0f));
  Scalar y = 100.0f;
  for (int i = 0; i < 5; i++) {
    Scalar x = (i + 1) * 100;
    Scalar radius = x / 10.0f;
    builder.DrawRect(DlRect::MakeXYWH(x + 25 - radius / 2, y + radius / 2,  //
                                      radius, 60.0f - radius),
                     paint);
  }

  paint.setColor(DlColor::kBlue());
  y += 100.0f;
  for (int i = 0; i < 5; i++) {
    Scalar x = (i + 1) * 100;
    Scalar radius = x / 10.0f;
    builder.DrawCircle(DlPoint(x + 25, y + 25), radius, paint);
  }

  paint.setColor(DlColor::kGreen());
  y += 100.0f;
  for (int i = 0; i < 5; i++) {
    Scalar x = (i + 1) * 100;
    Scalar radius = x / 10.0f;
    builder.DrawOval(DlRect::MakeXYWH(x + 25 - radius / 2, y + radius / 2,  //
                                      radius, 60.0f - radius),
                     paint);
  }

  paint.setColor(
      DlColor::RGBA(128.0f / 255.0f, 0.0f / 255.0f, 128.0f / 255.0f, 1.0f));
  y += 100.0f;
  for (int i = 0; i < 5; i++) {
    Scalar x = (i + 1) * 100;
    Scalar radius = x / 20.0f;
    builder.DrawRoundRect(
        DlRoundRect::MakeRectXY(DlRect::MakeXYWH(x, y, 60.0f, 60.0f),  //
                                radius, radius),
        paint);
  }

  paint.setColor(
      DlColor::RGBA(255.0f / 255.0f, 165.0f / 255.0f, 0.0f / 255.0f, 1.0f));
  y += 100.0f;
  for (int i = 0; i < 5; i++) {
    Scalar x = (i + 1) * 100;
    Scalar radius = x / 20.0f;
    builder.DrawRoundRect(
        DlRoundRect::MakeRectXY(DlRect::MakeXYWH(x, y, 60.0f, 60.0f),  //
                                radius, 5.0f),
        paint);
  }

  auto dl = builder.Build();
  ASSERT_TRUE(OpenPlaygroundHere(dl));
}

TEST_P(AiksTest, CanRenderClippedBackdropFilter) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);

  // Draw something interesting in the background.
  std::vector<DlColor> colors = {DlColor::RGBA(0.9568, 0.2627, 0.2118, 1.0),
                                 DlColor::RGBA(0.1294, 0.5882, 0.9529, 1.0)};
  std::vector<Scalar> stops = {
      0.0,
      1.0,
  };
  DlPaint paint;
  paint.setColorSource(DlColorSource::MakeLinear(
      /*start_point=*/DlPoint(0, 0),     //
      /*end_point=*/DlPoint(100, 100),   //
      /*stop_count=*/2,                  //
      /*colors=*/colors.data(),          //
      /*stops=*/stops.data(),            //
      /*tile_mode=*/DlTileMode::kRepeat  //
      ));

  builder.DrawPaint(paint);

  DlRect clip_rect = DlRect::MakeLTRB(50, 50, 400, 300);
  DlRoundRect clip_rrect = DlRoundRect::MakeRectXY(clip_rect, 100, 100);

  // Draw a clipped SaveLayer, where the clip coverage and SaveLayer size are
  // the same.
  builder.ClipRoundRect(clip_rrect, DlClipOp::kIntersect);

  DlPaint save_paint;
  auto backdrop_filter = DlImageFilter::MakeColorFilter(
      DlColorFilter::MakeBlend(DlColor::kRed(), DlBlendMode::kExclusion));
  builder.SaveLayer(clip_rect, &save_paint, backdrop_filter.get());

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanDrawPerspectiveTransformWithClips) {
  // Avoiding `GetSecondsElapsed()` to reduce risk of golden flakiness.
  int time = 0;
  auto callback = [&]() -> sk_sp<DisplayList> {
    DisplayListBuilder builder;

    builder.Save();
    {
      builder.Translate(300, 300);

      // 1. Draw/restore a clip before drawing the image, which will get drawn
      //    to the depth buffer behind the image.
      builder.Save();
      {
        DlPaint paint;
        paint.setColor(DlColor::kGreen());
        builder.DrawPaint(paint);
        builder.ClipRect(DlRect::MakeLTRB(-180, -180, 180, 180),
                         DlClipOp::kDifference);

        paint.setColor(DlColor::kBlack());
        builder.DrawPaint(paint);
      }
      builder.Restore();  // Restore rectangle difference clip.

      builder.Save();
      {
        // 2. Draw an oval clip that applies to the image, which will get drawn
        //    in front of the image on the depth buffer.
        builder.ClipOval(DlRect::MakeLTRB(-200, -200, 200, 200));

        Matrix result =
            Matrix(1.0, 0.0, 0.0, 0.0,    //
                   0.0, 1.0, 0.0, 0.0,    //
                   0.0, 0.0, 1.0, 0.003,  //
                   0.0, 0.0, 0.0, 1.0) *
            Matrix::MakeRotationY({Radians{-1.0f + (time++ / 60.0f)}});

        // 3. Draw the rotating image with a perspective transform.
        builder.Transform(result);

        auto image =
            DlImageImpeller::Make(CreateTextureForFixture("airplane.jpg"));
        auto position =
            -DlPoint(image->GetSize().width, image->GetSize().height) * 0.5;
        builder.DrawImage(image, position, {});
      }
      builder.Restore();  // Restore oval intersect clip.

      // 4. Draw a semi-translucent blue circle atop all previous draws.
      DlPaint paint;
      paint.setColor(DlColor::kBlue().modulateOpacity(0.4));
      builder.DrawCircle(DlPoint(), 230, paint);
    }
    builder.Restore();  // Restore translation.

    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, ImageColorSourceEffectTransform) {
  // Compare with https://fiddle.skia.org/c/6cdc5aefb291fda3833b806ca347a885

  DisplayListBuilder builder;
  auto texture = DlImageImpeller::Make(CreateTextureForFixture("monkey.png"));

  DlPaint paint;
  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  // Translation
  {
    DlMatrix matrix = DlMatrix::MakeTranslation({50, 50});
    DlPaint paint;
    paint.setColorSource(DlColorSource::MakeImage(
        texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
        DlImageSampling::kNearestNeighbor, &matrix));

    builder.DrawRect(DlRect::MakeLTRB(0, 0, 100, 100), paint);
  }

  // Rotation/skew
  {
    builder.Save();
    builder.Rotate(45);
    DlPaint paint;

    Matrix matrix(1, -1, 0, 0,  //
                  1, 1, 0, 0,   //
                  0, 0, 1, 0,   //
                  0, 0, 0, 1);
    paint.setColorSource(DlColorSource::MakeImage(
        texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
        DlImageSampling::kNearestNeighbor, &matrix));
    builder.DrawRect(DlRect::MakeLTRB(100, 0, 200, 100), paint);
    builder.Restore();
  }

  // Scale
  {
    builder.Save();
    builder.Translate(100, 0);
    builder.Scale(100, 100);
    DlPaint paint;

    DlMatrix matrix = DlMatrix::MakeScale({0.005, 0.005, 1});
    paint.setColorSource(DlColorSource::MakeImage(
        texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
        DlImageSampling::kNearestNeighbor, &matrix));

    builder.DrawRect(DlRect::MakeLTRB(0, 0, 1, 1), paint);
    builder.Restore();
  }

  // Perspective
  {
    builder.Save();
    builder.Translate(150, 150);
    DlPaint paint;

    DlMatrix matrix =
        DlMatrix::MakePerspective(Radians{0.5}, ISize{200, 200}, 0.05, 1);
    paint.setColorSource(DlColorSource::MakeImage(
        texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
        DlImageSampling::kNearestNeighbor, &matrix));

    builder.DrawRect(DlRect::MakeLTRB(0, 0, 200, 200), paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, SubpassWithClearColorOptimization) {
  DisplayListBuilder builder;

  // Use a non-srcOver blend mode to ensure that we don't detect this as an
  // opacity peephole optimization.
  DlPaint paint;
  paint.setColor(DlColor::kBlue().modulateOpacity(0.5));
  paint.setBlendMode(DlBlendMode::kSrc);

  DlRect bounds = DlRect::MakeLTRB(0, 0, 200, 200);
  builder.SaveLayer(bounds, &paint);

  paint.setColor(DlColor::kTransparent());
  paint.setBlendMode(DlBlendMode::kSrc);
  builder.DrawPaint(paint);
  builder.Restore();

  paint.setColor(DlColor::kBlue());
  paint.setBlendMode(DlBlendMode::kDstOver);
  builder.SaveLayer(std::nullopt, &paint);
  builder.Restore();

  // This playground should appear blank on CI since we are only drawing
  // transparent black. If the clear color optimization is broken, the texture
  // will be filled with NaNs and may produce a magenta texture on macOS or iOS.
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Render a white circle at the top left corner of the screen.
TEST_P(AiksTest, MatrixImageFilterDoesntCullWhenTranslatedFromOffscreen) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.Translate(100, 100);
  // Draw a circle in a SaveLayer at -300, but move it back on-screen with a
  // +300 translation applied by a SaveLayer image filter.
  DlPaint paint;
  DlMatrix translate = DlMatrix::MakeTranslation({300, 0});
  paint.setImageFilter(
      DlImageFilter::MakeMatrix(translate, DlImageSampling::kLinear));
  builder.SaveLayer(std::nullopt, &paint);

  DlPaint circle_paint;
  circle_paint.setColor(DlColor::kGreen());
  builder.DrawCircle(DlPoint(-300, 0), 100, circle_paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Render a white circle at the top left corner of the screen.
TEST_P(AiksTest,
       MatrixImageFilterDoesntCullWhenScaledAndTranslatedFromOffscreen) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.Translate(100, 100);
  // Draw a circle in a SaveLayer at -300, but move it back on-screen with a
  // +300 translation applied by a SaveLayer image filter.

  DlPaint paint;
  paint.setImageFilter(DlImageFilter::MakeMatrix(
      DlMatrix::MakeTranslation({300, 0}) * DlMatrix::MakeScale({2, 2, 1}),
      DlImageSampling::kNearestNeighbor));
  builder.SaveLayer(std::nullopt, &paint);

  DlPaint circle_paint;
  circle_paint.setColor(DlColor::kGreen());
  builder.DrawCircle(DlPoint(-150, 0), 50, circle_paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// This should be solid red, if you see a little red box this is broken.
TEST_P(AiksTest, ClearColorOptimizationWhenSubpassIsBiggerThanParentPass) {
  SetWindowSize({400, 400});
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeLTRB(200, 200, 300, 300), paint);

  paint.setImageFilter(DlImageFilter::MakeMatrix(DlMatrix::MakeScale({2, 2, 1}),
                                                 DlImageSampling::kLinear));
  builder.SaveLayer(std::nullopt, &paint);
  // Draw a rectangle that would fully cover the parent pass size, but not
  // the subpass that it is rendered in.
  paint.setColor(DlColor::kGreen());
  builder.DrawRect(DlRect::MakeLTRB(0, 0, 400, 400), paint);
  // Draw a bigger rectangle to force the subpass to be bigger.

  paint.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeLTRB(0, 0, 800, 800), paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, EmptySaveLayerIgnoresPaint) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::kRed());
  builder.DrawPaint(paint);
  builder.ClipRect(DlRect::MakeXYWH(100, 100, 200, 200));
  paint.setColor(DlColor::kBlue());
  builder.SaveLayer(std::nullopt, &paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, EmptySaveLayerRendersWithClear) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  auto image = DlImageImpeller::Make(CreateTextureForFixture("airplane.jpg"));
  builder.DrawImage(image, DlPoint(10, 10), {});
  builder.ClipRect(DlRect::MakeXYWH(100, 100, 200, 200));

  DlPaint paint;
  paint.setBlendMode(DlBlendMode::kClear);
  builder.SaveLayer(std::nullopt, &paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest,
       CanPerformSaveLayerWithBoundsAndLargerIntermediateIsNotAllocated) {
  DisplayListBuilder builder;

  DlPaint red;
  red.setColor(DlColor::kRed());

  DlPaint green;
  green.setColor(DlColor::kGreen());

  DlPaint blue;
  blue.setColor(DlColor::kBlue());

  DlPaint save;
  save.setColor(DlColor::kBlack().modulateOpacity(0.5));

  DlRect huge_bounds = DlRect::MakeXYWH(0, 0, 100000, 100000);
  builder.SaveLayer(huge_bounds, &save);

  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), red);
  builder.DrawRect(DlRect::MakeXYWH(10, 10, 100, 100), green);
  builder.DrawRect(DlRect::MakeXYWH(20, 20, 100, 100), blue);

  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// This makes sure the WideGamut named tests use 10-bit wide gamut pixel format.
TEST_P(AiksTest, FormatWideGamut) {
  // Must be called before any methods that use the context to ensure that
  // this test is always run with wide gamut support.
  if (!EnsureContextSupportsWideGamut()) {
    GTEST_SKIP() << "This backend doesn't yet support wide gamut.";
  }

  EXPECT_EQ(GetContext()->GetCapabilities()->GetDefaultColorFormat(),
            PixelFormat::kB10G10R10A10XR);
}

TEST_P(AiksTest, FormatSRGB) {
  PixelFormat pixel_format =
      GetContext()->GetCapabilities()->GetDefaultColorFormat();
  EXPECT_TRUE(pixel_format == PixelFormat::kR8G8B8A8UNormInt ||
              pixel_format == PixelFormat::kB8G8R8A8UNormInt)
      << "pixel format: " << PixelFormatToString(pixel_format);
}

TEST_P(AiksTest, CoordinateConversionsAreCorrect) {
  DisplayListBuilder builder;

  // Render a texture directly.
  {
    auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

    builder.Save();
    builder.Translate(100, 200);
    builder.Scale(0.5, 0.5);
    builder.DrawImage(image, DlPoint(100.0, 100.0),
                      DlImageSampling::kNearestNeighbor);
    builder.Restore();
  }

  // Render an offscreen rendered texture.
  {
    DlPaint alpha;
    alpha.setColor(DlColor::kRed().modulateOpacity(0.5));

    builder.SaveLayer(std::nullopt, &alpha);

    DlPaint paint;
    paint.setColor(DlColor::kRed());
    builder.DrawRect(DlRect::MakeXYWH(000, 000, 100, 100), paint);
    paint.setColor(DlColor::kGreen());
    builder.DrawRect(DlRect::MakeXYWH(020, 020, 100, 100), paint);
    paint.setColor(DlColor::kBlue());
    builder.DrawRect(DlRect::MakeXYWH(040, 040, 100, 100), paint);

    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanPerformFullScreenMSAA) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kRed());
  builder.DrawCircle(DlPoint(250, 250), 125, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanPerformSkew) {
  DisplayListBuilder builder;

  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.Skew(2, 5);
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), red);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanPerformSaveLayerWithBounds) {
  DisplayListBuilder builder;

  DlPaint save;
  save.setColor(DlColor::kBlack());

  DlRect save_bounds = DlRect::MakeXYWH(0, 0, 50, 50);
  builder.SaveLayer(save_bounds, &save);

  DlPaint paint;
  paint.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), paint);
  paint.setColor(DlColor::kGreen());
  builder.DrawRect(DlRect::MakeXYWH(10, 10, 100, 100), paint);
  paint.setColor(DlColor::kBlue());
  builder.DrawRect(DlRect::MakeXYWH(20, 20, 100, 100), paint);

  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, FilledRoundRectPathsRenderCorrectly) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  const int color_count = 3;
  DlColor colors[color_count] = {
      DlColor::kBlue(),
      DlColor::kGreen(),
      DlColor::ARGB(1.0, 220.0f / 255.0f, 20.0f / 255.0f, 60.0f / 255.0f),
  };

  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  auto draw_rrect_as_path = [&builder](const DlRect& rect, Scalar x, Scalar y,
                                       const DlPaint& paint) {
    builder.DrawPath(DlPath::MakeRoundRectXY(rect, x, y), paint);
  };

  int c_index = 0;
  for (int i = 0; i < 4; i++) {
    for (int j = 0; j < 4; j++) {
      paint.setColor(colors[(c_index++) % color_count]);
      draw_rrect_as_path(DlRect::MakeXYWH(i * 100 + 10, j * 100 + 20, 80, 80),
                         i * 5 + 10, j * 5 + 10, paint);
    }
  }
  paint.setColor(colors[(c_index++) % color_count]);
  draw_rrect_as_path(DlRect::MakeXYWH(10, 420, 380, 80), 40, 40, paint);
  paint.setColor(colors[(c_index++) % color_count]);
  draw_rrect_as_path(DlRect::MakeXYWH(410, 20, 80, 380), 40, 40, paint);

  std::vector<DlColor> gradient_colors = {
      DlColor::RGBA(0x1f / 255.0, 0.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0x5b / 255.0, 0.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0x87 / 255.0, 0x01 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xac / 255.0, 0x25 / 255.0, 0x53 / 255.0, 1.0),
      DlColor::RGBA(0xe1 / 255.0, 0x6b / 255.0, 0x5c / 255.0, 1.0),
      DlColor::RGBA(0xf3 / 255.0, 0x90 / 255.0, 0x60 / 255.0, 1.0),
      DlColor::RGBA(0xff / 255.0, 0xb5 / 255.0, 0x6b / 250.0, 1.0)};
  std::vector<Scalar> stops = {
      0.0,
      (1.0 / 6.0) * 1,
      (1.0 / 6.0) * 2,
      (1.0 / 6.0) * 3,
      (1.0 / 6.0) * 4,
      (1.0 / 6.0) * 5,
      1.0,
  };
  auto texture = DlImageImpeller::Make(
      CreateTextureForFixture("airplane.jpg",
                              /*enable_mipmapping=*/true));

  paint.setColor(DlColor::kWhite().modulateOpacity(0.1));
  paint.setColorSource(DlColorSource::MakeRadial(
      /*center=*/DlPoint(550, 550),
      /*radius=*/75,
      /*stop_count=*/gradient_colors.size(),
      /*colors=*/gradient_colors.data(),
      /*stops=*/stops.data(),
      /*tile_mode=*/DlTileMode::kMirror));
  for (int i = 1; i <= 10; i++) {
    int j = 11 - i;
    draw_rrect_as_path(DlRect::MakeLTRB(550 - i * 20, 550 - j * 20,  //
                                        550 + i * 20, 550 + j * 20),
                       i * 10, j * 10, paint);
  }
  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));
  paint.setColorSource(DlColorSource::MakeRadial(
      /*center=*/DlPoint(200, 650),
      /*radius=*/75,
      /*stop_count=*/gradient_colors.size(),
      /*colors=*/gradient_colors.data(),
      /*stops=*/stops.data(),
      /*tile_mode=*/DlTileMode::kMirror));
  draw_rrect_as_path(DlRect::MakeLTRB(100, 610, 300, 690), 40, 40, paint);
  draw_rrect_as_path(DlRect::MakeLTRB(160, 550, 240, 750), 40, 40, paint);

  auto matrix = DlMatrix::MakeTranslation({520, 20});
  paint.setColor(DlColor::kWhite().modulateOpacity(0.1));
  paint.setColorSource(DlColorSource::MakeImage(
      texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kMipmapLinear, &matrix));
  for (int i = 1; i <= 10; i++) {
    int j = 11 - i;
    draw_rrect_as_path(DlRect::MakeLTRB(720 - i * 20, 220 - j * 20,  //
                                        720 + i * 20, 220 + j * 20),
                       i * 10, j * 10, paint);
  }
  matrix = DlMatrix::MakeTranslation({800, 300});
  paint.setColor(DlColor::kWhite().modulateOpacity(0.5));
  paint.setColorSource(DlColorSource::MakeImage(
      texture, DlTileMode::kRepeat, DlTileMode::kRepeat,
      DlImageSampling::kMipmapLinear, &matrix));

  draw_rrect_as_path(DlRect::MakeLTRB(800, 410, 1000, 490), 40, 40, paint);
  draw_rrect_as_path(DlRect::MakeLTRB(860, 350, 940, 550), 40, 40, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CoverageOriginShouldBeAccountedForInSubpasses) {
  auto callback = [&]() -> sk_sp<DisplayList> {
    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);

    DlPaint alpha;
    alpha.setColor(DlColor::kRed().modulateOpacity(0.5));

    auto current = Point{25, 25};
    const auto offset = Point{25, 25};
    const auto size = Size(100, 100);

    static PlaygroundPoint point_a(Point(40, 40), 10, Color::White());
    static PlaygroundPoint point_b(Point(160, 160), 10, Color::White());
    auto [b0, b1] = DrawPlaygroundLine(point_a, point_b);
    DlRect bounds = DlRect::MakeLTRB(b0.x, b0.y, b1.x, b1.y);

    DlPaint stroke_paint;
    stroke_paint.setColor(DlColor::kYellow());
    stroke_paint.setStrokeWidth(5);
    stroke_paint.setDrawStyle(DlDrawStyle::kStroke);
    builder.DrawRect(bounds, stroke_paint);

    builder.SaveLayer(bounds, &alpha);

    DlPaint paint;
    paint.setColor(DlColor::kRed());
    builder.DrawRect(
        DlRect::MakeXYWH(current.x, current.y, size.width, size.height), paint);

    paint.setColor(DlColor::kGreen());
    current += offset;
    builder.DrawRect(
        DlRect::MakeXYWH(current.x, current.y, size.width, size.height), paint);

    paint.setColor(DlColor::kBlue());
    current += offset;
    builder.DrawRect(
        DlRect::MakeXYWH(current.x, current.y, size.width, size.height), paint);

    builder.Restore();

    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, SaveLayerDrawsBehindSubsequentEntities) {
  // Compare with https://fiddle.skia.org/c/9e03de8567ffb49e7e83f53b64bcf636
  DisplayListBuilder builder;
  DlPaint paint;

  paint.setColor(DlColor::kBlack());
  DlRect rect = DlRect::MakeXYWH(25, 25, 25, 25);
  builder.DrawRect(rect, paint);

  builder.Translate(10, 10);

  DlPaint save_paint;
  builder.SaveLayer(std::nullopt, &save_paint);

  paint.setColor(DlColor::kGreen());
  builder.DrawRect(rect, paint);

  builder.Restore();

  builder.Translate(10, 10);
  paint.setColor(DlColor::kRed());
  builder.DrawRect(rect, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, SiblingSaveLayerBoundsAreRespected) {
  DisplayListBuilder builder;
  DlPaint paint;
  DlRect rect = DlRect::MakeXYWH(0, 0, 1000, 1000);

  // Black, green, and red squares offset by [10, 10].
  {
    DlPaint save_paint;
    DlRect bounds = DlRect::MakeXYWH(25, 25, 25, 25);
    builder.SaveLayer(bounds, &save_paint);
    paint.setColor(DlColor::kBlack());
    builder.DrawRect(rect, paint);
    builder.Restore();
  }

  {
    DlPaint save_paint;
    DlRect bounds = DlRect::MakeXYWH(35, 35, 25, 25);
    builder.SaveLayer(bounds, &save_paint);
    paint.setColor(DlColor::kGreen());
    builder.DrawRect(rect, paint);
    builder.Restore();
  }

  {
    DlPaint save_paint;
    DlRect bounds = DlRect::MakeXYWH(45, 45, 25, 25);
    builder.SaveLayer(bounds, &save_paint);
    paint.setColor(DlColor::kRed());
    builder.DrawRect(rect, paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderClippedLayers) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kWhite());
  builder.DrawPaint(paint);

  // Draw a green circle on the screen.
  {
    // Increase the clip depth for the savelayer to contend with.
    DlPath path = DlPath::MakeCircle(DlPoint(100, 100), 50);
    builder.ClipPath(path);

    DlRect bounds = DlRect::MakeXYWH(50, 50, 100, 100);
    DlPaint save_paint;
    builder.SaveLayer(bounds, &save_paint);

    // Fill the layer with white.
    paint.setColor(DlColor::kWhite());
    builder.DrawRect(DlRect::MakeSize(DlSize(400, 400)), paint);
    // Fill the layer with green, but do so with a color blend that can't be
    // collapsed into the parent pass.
    paint.setColor(DlColor::kGreen());
    paint.setBlendMode(DlBlendMode::kHardLight);
    builder.DrawRect(DlRect::MakeSize(DlSize(400, 400)), paint);
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, SaveLayerFiltersScaleWithTransform) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.Translate(100, 100);

  auto texture = DlImageImpeller::Make(CreateTextureForFixture("boston.jpg"));
  auto draw_image_layer = [&builder, &texture](const DlPaint& paint) {
    builder.SaveLayer(std::nullopt, &paint);
    builder.DrawImage(texture, DlPoint(), DlImageSampling::kLinear);
    builder.Restore();
  };

  DlPaint effect_paint;
  effect_paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 6));
  draw_image_layer(effect_paint);

  builder.Translate(300, 300);
  builder.Scale(3, 3);
  draw_image_layer(effect_paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, FastEllipticalRRectMaskBlursRenderCorrectly) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);
  DlPaint paint;
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 1));

  DlPaint save_paint;
  save_paint.setColor(DlColor::kWhite());
  builder.DrawPaint(save_paint);

  paint.setColor(DlColor::kBlue());
  for (int i = 0; i < 5; i++) {
    Scalar y = i * 125;
    Scalar y_radius = i * 15;
    for (int j = 0; j < 5; j++) {
      Scalar x = j * 125;
      Scalar x_radius = j * 15;
      builder.DrawRoundRect(
          DlRoundRect::MakeRectXY(
              DlRect::MakeXYWH(x + 50, y + 50, 100.0f, 100.0f),  //
              x_radius, y_radius),
          paint);
    }
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, PipelineBlendSingleParameter) {
  DisplayListBuilder builder;

  // Should render a green square in the middle of a blue circle.
  DlPaint paint;
  builder.SaveLayer(std::nullopt, &paint);
  {
    builder.Translate(100, 100);
    paint.setColor(DlColor::kBlue());
    builder.DrawCircle(DlPoint(200, 200), 200, paint);
    builder.ClipRect(DlRect::MakeXYWH(100, 100, 200, 200));

    paint.setColor(DlColor::kGreen());
    paint.setBlendMode(DlBlendMode::kSrcOver);
    paint.setImageFilter(DlImageFilter::MakeColorFilter(
        DlColorFilter::MakeBlend(DlColor::kWhite(), DlBlendMode::kDst)));
    builder.DrawCircle(DlPoint(200, 200), 200, paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Creates an image matrix filter that scales large content such that it would
// exceed the max texture size. See
// https://github.com/flutter/flutter/issues/128912
TEST_P(AiksTest, MassiveScalingMatrixImageFilter) {
  switch (GetBackend()) {
    case PlaygroundBackend::kMetal:
    case PlaygroundBackend::kMetalSDF:
      break;
    case PlaygroundBackend::kOpenGLES:
    case PlaygroundBackend::kOpenGLESSDF:
    case PlaygroundBackend::kVulkan:
      GTEST_SKIP() << "Platform is running out of memory on this example "
                   << "(see https://github.com/flutter/flutter/issues/189286).";
  }

  DisplayListBuilder builder(DlRect::MakeSize(DlSize(1000, 1000)));

  auto filter = DlImageFilter::MakeMatrix(
      DlMatrix::MakeScale({0.001, 0.001, 1}), DlImageSampling::kLinear);

  DlPaint paint;
  paint.setImageFilter(filter);
  builder.SaveLayer(std::nullopt, &paint);
  {
    DlPaint paint;
    paint.setColor(DlColor::kRed());
    builder.DrawRect(DlRect::MakeLTRB(0, 0, 100000, 100000), paint);
  }
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, NoDimplesInRRectPath) {
  Scalar width = 200.f;
  Scalar height = 60.f;
  Scalar corner = 1.f;
  bool stroked = true;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("width", &width, 0, 200);
      ImGui::SliderFloat("height", &height, 0, 200);
      ImGui::SliderFloat("corner", &corner, 0, 1);
      ImGui::Checkbox("stroked", &stroked);
      ImGui::End();
    }

    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);

    DlPaint background_paint;
    background_paint.setColor(DlColor(1, 0.1, 0.1, 0.1, DlColorSpace::kSRGB));
    builder.DrawPaint(background_paint);

    std::vector<DlColor> colors = {DlColor::kRed(), DlColor::kBlue()};
    std::vector<Scalar> stops = {0.0, 1.0};

    DlPaint paint;
    auto gradient = DlColorSource::MakeLinear(DlPoint(0, 0), DlPoint(200, 200),
                                              2, colors.data(), stops.data(),
                                              DlTileMode::kClamp);
    paint.setColorSource(gradient);
    paint.setColor(DlColor::kWhite());
    if (stroked) {
      paint.setDrawStyle(DlDrawStyle::kStroke);
      paint.setStrokeWidth(20);
    } else {
      paint.setDrawStyle(DlDrawStyle::kFill);
    }

    builder.Save();
    builder.Translate(100, 100);

    Scalar corner_x = ((1 - corner) * 50) + 50;
    Scalar corner_y = corner * 50 + 50;
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(0, 0, width, height), corner_x, corner_y);
    builder.DrawRoundRect(rrect, paint);
    builder.Restore();
    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, BackdropFilterOverUnclosedClip) {
  DisplayListBuilder builder;

  builder.DrawPaint(DlPaint().setColor(DlColor::kWhite()));
  builder.Save();
  {
    builder.ClipRect(DlRect::MakeLTRB(100, 100, 800, 800));

    builder.Save();
    {
      builder.ClipRect(DlRect::MakeLTRB(600, 600, 800, 800));
      builder.DrawPaint(DlPaint().setColor(DlColor::kRed()));
      builder.DrawPaint(DlPaint().setColor(DlColor::kBlue().withAlphaF(0.5)));
      builder.ClipRect(DlRect::MakeLTRB(700, 700, 750, 800));
      builder.DrawPaint(DlPaint().setColor(DlColor::kRed().withAlphaF(0.5)));
    }
    builder.Restore();

    auto image_filter = DlImageFilter::MakeBlur(10, 10, DlTileMode::kDecal);
    builder.SaveLayer(std::nullopt, nullptr, image_filter.get());
  }
  builder.Restore();
  builder.DrawCircle(DlPoint(100, 100), 100,
                     DlPaint().setColor(DlColor::kAqua()));

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, PerspectiveRectangle) {
  int perspective = 58;
  bool use_clip = true;
  bool diff_clip = false;

  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderInt("perspective%", &perspective, 0, 100);
      ImGui::Checkbox("use clip", &use_clip);
      if (use_clip) {
        ImGui::Checkbox("diff clip", &diff_clip);
      }
      ImGui::SetWindowPos("Controls", ImVec2(500, 100));
      ImGui::End();
    }

    DisplayListBuilder builder;

    Scalar val = perspective * -0.00005f;
    builder.TransformFullPerspective(
        // clang-format off
        1.0f,  0.0f, 0.0f, 400.0f,
        0.0f,  1.0f, 0.0f, 400.0f,
        0.0f,  0.0f, 1.0f, 0.0f,
        0.0f,  val,  0.0f, 2.2f
        // clang-format on
    );

    if (use_clip) {
      Rect clip = DlRect::MakeLTRB(0, 0, 400, 800);
      DlClipOp clip_op = DlClipOp::kIntersect;
      if (diff_clip) {
        clip = clip.Expand(-20);
        clip_op = DlClipOp::kDifference;
      }
      builder.ClipRect(clip, clip_op);
    }

    DlPaint paint;
    paint.setColor(DlColor::kBlue());
    builder.DrawRect(DlRect::MakeLTRB(0, 0, 400, 800), paint);

    builder.DrawColor(DlColor::kWhite().withAlphaF(0.5f),
                      DlBlendMode::kSrcOver);

    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, CanRenderFilledRoundSuperellipses) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  // Square
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(50, 50, 100, 100), /*radius=*/20),
      paint);
  // Tall
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(200, 50, 60, 140), /*radius=*/20),
      paint);
  // Wide
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(310, 50, 140, 60), /*radius=*/20),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderAsymmetricRoundSuperellipses) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadii(
          /*rect=*/DlRect::MakeXYWH(50, 50, 440, 440), /*radii=*/
          {
              .top_left = Size(60.0f, 240.0f),
              .top_right = Size(200.0f, 40.0f),
              .bottom_left = Size(180.0f, 20.0f),
              .bottom_right = Size(40.0f, 200.0f),
          }),
      paint);

  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadii(
          /*rect=*/DlRect::MakeXYWH(550, 50, 440, 440), /*radii=*/
          {
              .top_left = Size(240.0f, 40.0f),
              .top_right = Size(40.0f, 240.0f),
              .bottom_left = Size(40.0f, 240.0f),
              .bottom_right = Size(240.0f, 40.0f),
          }),
      paint);

  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadii(
          /*rect=*/DlRect::MakeXYWH(50, 550, 400, 400), /*radii=*/
          {
              .top_left = Size(240.0f, 240.0f),
              .top_right = Size(40.0f, 40.0f),
              .bottom_left = Size(40.0f, 40.0f),
              .bottom_right = Size(40.0f, 40.0f),
          }),
      paint);

  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadii(
          /*rect=*/DlRect::MakeXYWH(550, 550, 400, 400), /*radii=*/
          {
              .top_left = Size(240.0f, 240.0f),
              .top_right = Size(40.0f, 40.0f),
              .bottom_left = Size(40.0f, 40.0f),
              .bottom_right = Size(240.0f, 240.0f),
          }),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderStrokedRoundSuperellipses) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(5.0f);

  // Square
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(50, 50, 100, 100), /*radius=*/20),
      paint);
  // Tall
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(200, 50, 60, 140), /*radius=*/20),
      paint);
  // Wide
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(310, 50, 140, 60), /*radius=*/20),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderSmallRadiusRoundSuperellipses) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  // Square
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(50, 50, 100, 100), /*radius=*/2),
      paint);
  // Tall
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(200, 50, 60, 140), /*radius=*/2),
      paint);
  // Wide
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(310, 50, 140, 60), /*radius=*/2),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderThickStrokedRoundSuperellipses) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue().withAlphaF(0.5));
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(40.0f);

  // Square
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(50, 50, 100, 100), /*radius=*/30),
      paint);
  // Tall
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(200, 50, 60, 140), /*radius=*/30),
      paint);
  // Wide
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(310, 50, 140, 60), /*radius=*/30),
      paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderRoundSuperellipseGrid) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);
  DlPaint paint;
  paint.setColor(DlColor::kBlue());

  DlScalar radii[] = {10.0f, 30.0f, 50.0f};

  for (int row = 0; row < 3; row++) {
    DlScalar y = 50.0f + row * 170.0f;
    DlScalar radius = radii[row];

    // Square
    builder.DrawRoundSuperellipse(
        DlRoundSuperellipse::MakeRectRadius(
            /*rect=*/DlRect::MakeXYWH(50, y, 100, 100), /*radius=*/radius),
        paint);
    // Tall
    builder.DrawRoundSuperellipse(
        DlRoundSuperellipse::MakeRectRadius(
            /*rect=*/DlRect::MakeXYWH(200, y, 60, 140), /*radius=*/radius),
        paint);
    // Wide
    builder.DrawRoundSuperellipse(
        DlRoundSuperellipse::MakeRectRadius(
            /*rect=*/DlRect::MakeXYWH(310, y, 140, 60), /*radius=*/radius),
        paint);
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderTransformedRoundSuperellipse) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  builder.Save();
  builder.Translate(200, 200);
  builder.Rotate(45.0f);
  builder.Scale(1.5f, 0.8f);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(
          /*rect=*/DlRect::MakeXYWH(-70, -30, 140, 60), /*radius=*/20),
      paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CompareAntiAliasAndNonAntiAlias) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kWhite());

  DlRect bounds = DlRect::MakeXYWH(75, 75, 50, 50);

  // --- Left Half: Zoom-in on the top-left corner WITH anti-aliasing (SDF) ---
  DlPaint layer_paint_left;
  layer_paint_left.setImageFilter(DlImageFilter::MakeMatrix(
      DlMatrix::MakeTranslation({200, 300}) * DlMatrix::MakeScale({8, 8, 1}) *
          DlMatrix::MakeTranslation({-100, -100}),
      DlImageSampling::kNearestNeighbor));
  builder.SaveLayer(bounds, &layer_paint_left);

  paint.setAntiAlias(true);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeXYWH(100, 100, 200, 200), 50.0f),
      paint);
  builder.Restore();

  // --- Right Half: Zoom-in on the top-left corner WITHOUT anti-aliasing ---
  DlPaint layer_paint_right;
  layer_paint_right.setImageFilter(DlImageFilter::MakeMatrix(
      DlMatrix::MakeTranslation({600, 300}) * DlMatrix::MakeScale({8, 8, 1}) *
          DlMatrix::MakeTranslation({-100, -100}),
      DlImageSampling::kNearestNeighbor));
  builder.SaveLayer(bounds, &layer_paint_right);

  paint.setAntiAlias(false);
  builder.DrawRoundRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeXYWH(100, 100, 200, 200), 50.0f),
      paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CompareDiffRoundRectAndRoundRect) {
  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);

  DlRect outer_rect = DlRect::MakeXYWH(0, 0, 100, 100);
  DlRoundingRadii outer_radii = {.top_left = DlSize(5.0f),
                                 .top_right = DlSize(10.0f),
                                 .bottom_left = DlSize(20.0f),
                                 .bottom_right = DlSize(50.0f)};
  DlRoundRect outer_rrect = DlRoundRect::MakeRectRadii(outer_rect, outer_radii);

  DlScalar inner_inset = 5.0f;
  DlRect inner_rect = outer_rect.Expand(-inner_inset);
  DlRoundingRadii inner_radii = {
      .top_left = DlSize(outer_radii.top_left.width - inner_inset),
      .top_right = DlSize(outer_radii.top_right.width - inner_inset),
      .bottom_left = DlSize(outer_radii.bottom_left.width - inner_inset),
      .bottom_right = DlSize(outer_radii.bottom_right.width - inner_inset)};
  DlRoundRect inner_rrect = DlRoundRect::MakeRectRadii(inner_rect, inner_radii);

  builder.Translate(50, 50);

  // Draw DiffRoundRect.
  builder.DrawDiffRoundRect(outer_rrect, inner_rrect,
                            DlPaint().setColor(DlColor::kSkyBlue()));

  // Draw simalated DiffRoundRect by drawing the outer RoundRect and clearing
  // the inner RoundRect.
  builder.Translate(200, 0);
  builder.DrawRoundRect(outer_rrect, DlPaint().setColor(DlColor::kSkyBlue()));
  builder.DrawRoundRect(inner_rrect,
                        DlPaint().setBlendMode(DlBlendMode::kClear));

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderLinesWithCapsAnglesAndAlphas) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);

  const float line_length = 30.0f;
  const float stroke_width = 10.0f;
  const float spacing = 50.0f;

  const std::vector<flutter::DlStrokeCap> caps = {
      flutter::DlStrokeCap::kButt,
      flutter::DlStrokeCap::kSquare,
      flutter::DlStrokeCap::kRound,
  };
  const std::vector<float> alphas = {1.0f, 0.75f, 0.5f, 0.25f};
  const std::vector<Radians> angles = {
      Degrees(0.0f),  Degrees(3.0f),  Degrees(30.0f), Degrees(45.0f),
      Degrees(60.0f), Degrees(87.0f), Degrees(90.0f),
  };

  DlPaint paint;
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(stroke_width);

  for (const DlStrokeCap cap : caps) {
    builder.Translate(spacing, 0.0f);
    paint.setStrokeCap(cap);

    for (const float alpha : alphas) {
      builder.Translate(spacing, 0.0f);
      paint.setColor(DlColor::kWhite().withAlphaF(alpha));

      builder.Save();
      for (const Radians angle : angles) {
        builder.Translate(0.0f, spacing);
        builder.DrawLine(DlPoint(0.0f, 0.0f),
                         DlPoint(cos(angle.radians) * line_length,
                                 sin(angle.radians) * line_length),
                         paint);
      }
      builder.Restore();
    }
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// `DlImageImpeller::MakeFromYUVTextures` is the only production path to the
// YUV to RGB conversion shader. It renders the conversion eagerly, so the image
// can then be drawn like any other. Expected output: two images of red, green,
// blue, and white horizontal bands, one per color space.
TEST_P(AiksTest, DrawImageFromYUVTextures) {
  if (GetBackend() != PlaygroundBackend::kMetal &&
      GetBackend() != PlaygroundBackend::kMetalSDF) {
    // See https://github.com/flutter/flutter/issues/114588.
    GTEST_SKIP() << "YUV to RGB conversion is only supported on Metal.";
  }
  AiksContext aiks_context(GetContext(), nullptr);

  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kDarkGrey(), DlBlendMode::kSrc);
  constexpr std::array<YUVColorSpace, 2> kColorSpaces = {
      YUVColorSpace::kBT601FullRange, YUVColorSpace::kBT601LimitedRange};
  for (size_t i = 0; i < kColorSpaces.size(); i++) {
    auto textures = CreateTestYUVTextures(*GetContext(), kColorSpaces[i]);
    ABSL_ASSERT_OK(textures);
    auto image = DlImageImpeller::MakeFromYUVTextures(
        &aiks_context, textures->y, textures->uv, kColorSpaces[i]);
    ASSERT_TRUE(image);
    builder.DrawImageRect(image, DlRect::MakeXYWH(50 + i * 320, 50, 256, 256),
                          DlImageSampling::kNearestNeighbor);
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Regression test for https://github.com/flutter/flutter/issues/195859.
// Renders two green circles, one above the other. Both are drawn at x=-100
// inside a SaveLayer whose image filter translates them +300 on-screen. The
// top one is drawn directly; the bottom one is drawn through DrawDisplayList
// (a nested DisplayList with an RTree, like a dart:ui Picture). If only the
// top circle is visible, the nested DisplayList was culled against the root
// render target instead of the subpass.
TEST_P(AiksTest, DrawDisplayListInTranslatedSaveLayerIsNotCulled) {
  DlPaint green;
  green.setColor(DlColor::kGreen());

  DisplayListBuilder inner_builder(/*prepare_rtree=*/true);
  inner_builder.DrawCircle(DlPoint(-100, 300), 80, green);
  auto inner_dl = inner_builder.Build();

  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setImageFilter(DlImageFilter::MakeMatrix(
      DlMatrix::MakeTranslation({300, 0}), DlImageSampling::kLinear));
  builder.SaveLayer(std::nullopt, &paint);
  // Control: drawn directly, not subject to DisplayList culling.
  builder.DrawCircle(DlPoint(-100, 100), 80, green);
  // Drawn through DrawDisplayList; was culled before the fix.
  builder.DrawDisplayList(inner_dl, 1.0f);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Regression test for https://github.com/flutter/flutter/issues/195859.
// Same as DrawDisplayListInTranslatedSaveLayerIsNotCulled, but the bottom
// circle is drawn inside a nested SaveLayer. If only the top circle is
// visible, the child SaveLayer's subpass was clamped to the root render target
// and its off-screen content was dropped before the parent filter moved it.
TEST_P(AiksTest, NestedSaveLayerInTranslatedSaveLayerIsNotCulled) {
  DlPaint green;
  green.setColor(DlColor::kGreen());

  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setImageFilter(DlImageFilter::MakeMatrix(
      DlMatrix::MakeTranslation({300, 0}), DlImageSampling::kLinear));
  builder.SaveLayer(std::nullopt, &paint);
  // Control: drawn directly into the parent layer.
  builder.DrawCircle(DlPoint(-100, 100), 80, green);
  DlPaint child_paint;
  builder.SaveLayer(std::nullopt, &child_paint);
  // Drawn inside the child SaveLayer; not visible when SaveLayer clamps.
  builder.DrawCircle(DlPoint(-100, 300), 80, green);
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

}  // namespace testing
}  // namespace impeller
