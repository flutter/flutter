// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <array>

#include "flutter/display_list/display_list.h"
#include "flutter/display_list/dl_blend_mode.h"
#include "flutter/display_list/dl_builder.h"
#include "flutter/display_list/dl_color.h"
#include "flutter/display_list/dl_paint.h"
#include "flutter/display_list/dl_sampling_options.h"
#include "flutter/display_list/dl_tile_mode.h"
#include "flutter/display_list/effects/dl_color_filter.h"
#include "flutter/display_list/effects/dl_color_source.h"
#include "flutter/display_list/effects/dl_image_filter.h"
#include "flutter/display_list/effects/dl_mask_filter.h"
#include "flutter/display_list/effects/image_filters/dl_blur_image_filter.h"
#include "flutter/display_list/geometry/dl_path_builder.h"
#include "flutter/impeller/display_list/aiks_unittests.h"

#include "gmock/gmock.h"
#include "impeller/display_list/dl_dispatcher.h"
#include "impeller/display_list/dl_image_impeller.h"
#include "impeller/entity/render_target_cache.h"
#include "impeller/playground/widgets.h"
#include "impeller/renderer/testing/mocks.h"
#include "third_party/imgui/imgui.h"

////////////////////////////////////////////////////////////////////////////////
// This is for tests of Canvas that are interested the results of rendering
// blurs.
////////////////////////////////////////////////////////////////////////////////

namespace impeller {
namespace testing {

using namespace flutter;

// The shapes of these ovals should appear equal. They are demonstrating the
// difference between the fast pass and not.
TEST_P(AiksTest, SolidColorOvalsMaskBlurTinySigma) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  std::vector<float> sigmas = {0.0, 0.01, 1.0};
  std::vector<DlColor> colors = {DlColor::kGreen(), DlColor::kYellow(),
                                 DlColor::kRed()};
  for (uint32_t i = 0; i < sigmas.size(); ++i) {
    DlPaint paint;
    paint.setColor(colors[i]);
    paint.setMaskFilter(
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigmas[i]));

    builder.Save();
    builder.Translate(100 + (i * 100), 100);
    DlRoundRect rrect =
        DlRoundRect::MakeRectXY(DlRect::MakeXYWH(0, 0, 60.0f, 160.0f), 50, 100);
    builder.DrawRoundRect(rrect, paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

sk_sp<flutter::DisplayList> DoGradientOvalStrokeMaskBlur(
    Vector2 content_Scale,
    Scalar sigma,
    DlBlurStyle style,
    Vector2 translation = Vector2(100.0f, 100.0f),
    Scalar rotation = 0.0f) {
  DisplayListBuilder builder;
  builder.Scale(content_Scale.x, content_Scale.y);

  DlPaint background_paint;
  background_paint.setColor(DlColor(1, 0.1, 0.1, 0.1, DlColorSpace::kSRGB));
  builder.DrawPaint(background_paint);

  std::vector<DlColor> colors = {DlColor::kRed(), DlColor::kBlue()};
  std::vector<Scalar> stops = {0.0, 1.0};

  DlPaint paint;
  paint.setMaskFilter(DlBlurMaskFilter::Make(style, sigma));
  auto gradient = DlColorSource::MakeLinear(
      {0, 0}, {200, 200}, 2, colors.data(), stops.data(), DlTileMode::kClamp);
  paint.setColorSource(gradient);
  paint.setColor(DlColor::kWhite());
  paint.setDrawStyle(DlDrawStyle::kStroke);
  paint.setStrokeWidth(20);

  builder.Save();
  builder.Translate(translation.x, translation.y);
  builder.Rotate(rotation);

  {
    DlPaint line_paint;
    line_paint.setColor(DlColor::kWhite());
    builder.DrawLine(DlPoint(100, 0), DlPoint(100, 60), line_paint);
    builder.DrawLine(DlPoint(0, 30), DlPoint(200, 30), line_paint);
  }

  DlRoundRect rrect =
      DlRoundRect::MakeRectXY(DlRect::MakeXYWH(0, 0, 200.0f, 60.0f), 50, 100);
  builder.DrawRoundRect(rrect, paint);
  builder.Restore();

  return builder.Build();
}

// https://github.com/flutter/flutter/issues/155930
TEST_P(AiksTest, GradientOvalStrokeMaskBlur) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kNormal)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurSigmaZero) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/0, DlBlurStyle::kNormal)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurOuter) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kOuter)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurInner) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kInner)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurSolid) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kSolid)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurTranslatedAndRotated) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kNormal,
      /*translation=*/Vector2(GetWindowSize().width - 150.0f, 100.0f),
      /*rotation=*/45.0f)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurSigmaZeroTranslatedAndRotated) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/0, DlBlurStyle::kNormal,
      /*translation=*/Vector2(GetWindowSize().width - 150.0f, 100.0f),
      /*rotation=*/45.0f)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurOuterTranslatedAndRotated) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kOuter,
      /*translation=*/Vector2(GetWindowSize().width - 150.0f, 100.0f),
      /*rotation=*/45.0f)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurInnerTranslatedAndRotated) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kInner,
      /*translation=*/Vector2(GetWindowSize().width - 150.0f, 100.0f),
      /*rotation=*/45.0f)));
}

TEST_P(AiksTest, GradientOvalStrokeMaskBlurSolidTranslatedAndRotated) {
  ASSERT_TRUE(OpenPlaygroundHere(DoGradientOvalStrokeMaskBlur(
      GetContentScale(), /*sigma=*/10, DlBlurStyle::kSolid,
      /*translation=*/Vector2(GetWindowSize().width - 150.0f, 100.0f),
      /*rotation=*/45.0f)));
}

TEST_P(AiksTest, SolidColorCircleMaskBlurTinySigma) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  std::vector<float> sigmas = {0.0, 0.01, 1.0};
  std::vector<DlColor> colors = {DlColor::kGreen(), DlColor::kYellow(),
                                 DlColor::kRed()};
  for (uint32_t i = 0; i < sigmas.size(); ++i) {
    DlPaint paint;
    paint.setColor(colors[i]);
    paint.setMaskFilter(
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigmas[i]));

    builder.Save();
    builder.Translate(100 + (i * 100), 100);
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(0, 0, 100.0f, 100.0f), 100, 100);
    builder.DrawRoundRect(rrect, paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderMaskBlurHugeSigma) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kGreen());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 99999));
  builder.DrawCircle(DlPoint(400, 400), 300, paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderForegroundBlendWithMaskBlur) {
  // This case triggers the ForegroundPorterDuffBlend path. The color filter
  // should apply to the color only, and respect the alpha mask.
  DisplayListBuilder builder;
  builder.ClipRect(DlRect::MakeXYWH(100, 150, 400, 400));

  DlPaint paint;
  paint.setColor(DlColor::kWhite());

  Sigma sigma = Radius(20);
  paint.setMaskFilter(
      DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma.sigma));
  paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kGreen(), DlBlendMode::kSrc));
  builder.DrawCircle(DlPoint(400, 400), 200, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderForegroundAdvancedBlendWithMaskBlur) {
  // This case triggers the ForegroundAdvancedBlend path. The color filter
  // should apply to the color only, and respect the alpha mask.
  DisplayListBuilder builder;
  builder.ClipRect(DlRect::MakeXYWH(100, 150, 400, 400));

  DlPaint paint;
  paint.setColor(
      DlColor::RGBA(128.0f / 255.0f, 128.0f / 255.0f, 128.0f / 255.0f, 1.0f));

  Sigma sigma = Radius(20);
  paint.setMaskFilter(
      DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma.sigma));
  paint.setColorFilter(
      DlColorFilter::MakeBlend(DlColor::kGreen(), DlBlendMode::kColor));
  builder.DrawCircle(DlPoint(400, 400), 200, paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// https://github.com/flutter/flutter/issues/197567
TEST_P(AiksTest, TranslatedMaskBlurredPathWithAdvancedBlend) {
  DisplayListBuilder builder;
  builder.DrawPaint(DlPaint(
      DlColor::RGBA(64.0f / 255.0f, 128.0f / 255.0f, 80.0f / 255.0f, 1.0f)));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(0, -64));
  path_builder.LineTo(DlPoint(64, 64));
  path_builder.LineTo(DlPoint(-64, 64));
  path_builder.Close();
  DlPath triangle = path_builder.TakePath();

  // A saturated color so that every blend mode, including multiply, produces
  // a result that is clearly distinguishable from the background.
  DlPaint paint;
  paint.setColor(DlColor::RGBA(1.0f, 0.2f, 0.6f, 1.0f));
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 16.0f));

  // The triangle is authored around the origin and positioned with a
  // translation, so its untransformed bounds do not overlap where it is drawn.
  const DlBlendMode modes[] = {DlBlendMode::kSrcOver, DlBlendMode::kLighten,
                               DlBlendMode::kMultiply, DlBlendMode::kSoftLight};
  for (size_t i = 0; i < std::size(modes); i++) {
    paint.setBlendMode(modes[i]);
    builder.Save();
    builder.Translate(150 + 200 * i, 300);
    builder.DrawPath(triangle, paint);
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBackdropBlurInteractive) {
  auto callback = [&]() -> sk_sp<DisplayList> {
    static PlaygroundPoint point_a(Point(50, 50), 30, Color::White());
    static PlaygroundPoint point_b(Point(300, 200), 30, Color::White());
    auto [a, b] = DrawPlaygroundLine(point_a, point_b);

    DisplayListBuilder builder;
    DlPaint paint;
    paint.setColor(DlColor::kCornflowerBlue());
    builder.DrawCircle(DlPoint(100, 100), 50, paint);

    paint.setColor(DlColor::kGreenYellow());
    builder.DrawCircle(DlPoint(300, 200), 100, paint);

    paint.setColor(DlColor::kDarkMagenta());
    builder.DrawCircle(DlPoint(140, 170), 75, paint);

    paint.setColor(DlColor::kOrangeRed());
    builder.DrawCircle(DlPoint(180, 120), 100, paint);

    DlRoundRect rrect =
        DlRoundRect::MakeRectXY(DlRect::MakeLTRB(a.x, a.y, b.x, b.y), 20, 20);
    builder.ClipRoundRect(rrect);

    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);

    auto backdrop_filter = DlImageFilter::MakeBlur(20, 20, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get());
    builder.Restore();

    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, CanRenderBackdropBlur) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kCornflowerBlue());
  builder.DrawCircle(DlPoint(100, 100), 50, paint);

  paint.setColor(DlColor::kGreenYellow());
  builder.DrawCircle(DlPoint(300, 200), 100, paint);

  paint.setColor(DlColor::kDarkMagenta());
  builder.DrawCircle(DlPoint(140, 170), 75, paint);

  paint.setColor(DlColor::kOrangeRed());
  builder.DrawCircle(DlPoint(180, 120), 100, paint);

  DlRoundRect rrect =
      DlRoundRect::MakeRectXY(DlRect::MakeLTRB(75, 50, 375, 275), 20, 20);
  builder.ClipRoundRect(rrect);

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrc);
  auto backdrop_filter = DlImageFilter::MakeBlur(30, 30, DlTileMode::kClamp);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get());
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBackdropBlurWithSingleBackdropId) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(50.0, 50.0),
                    DlImageSampling::kNearestNeighbor, &paint);

  DlRoundRect rrect =
      DlRoundRect::MakeRectXY(DlRect::MakeXYWH(50, 250, 100, 100), 20, 20);
  builder.Save();
  builder.ClipRoundRect(rrect);

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrc);
  auto backdrop_filter = DlImageFilter::MakeBlur(30, 30, DlTileMode::kClamp);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                    /*backdrop_id=*/1);
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderMultipleBackdropBlurWithSingleBackdropId) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  auto callback = [&]() -> sk_sp<DisplayList> {
    static bool enable_backdrop_group = true;
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::Checkbox("Enable BackdropGroup", &enable_backdrop_group);
      ImGui::End();
    }

    DisplayListBuilder builder;

    DlPaint paint;
    builder.DrawImage(image, DlPoint(50.0, 50.0),
                      DlImageSampling::kNearestNeighbor, &paint);

    std::optional<int64_t> backdrop_id =
        enable_backdrop_group ? std::optional<int64_t>(1) : std::nullopt;

    for (int i = 0; i < 6; i++) {
      DlRoundRect rrect = DlRoundRect::MakeRectXY(
          DlRect::MakeXYWH(50 + (i * 100), 250, 100, 100), 20, 20);
      builder.Save();
      builder.ClipRoundRect(rrect);

      DlPaint save_paint;
      save_paint.setBlendMode(DlBlendMode::kSrc);
      auto backdrop_filter =
          DlImageFilter::MakeBlur(30, 30, DlTileMode::kClamp);
      builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                        backdrop_id);
      builder.Restore();
      builder.Restore();
    }

    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest,
       CanRenderMultipleBackdropBlurWithSingleBackdropIdAndDistinctFilters) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(50.0, 50.0),
                    DlImageSampling::kNearestNeighbor, &paint);

  for (int i = 0; i < 6; i++) {
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(50 + (i * 100), 250, 100, 100), 20, 20);
    builder.Save();
    builder.ClipRoundRect(rrect);

    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);
    auto backdrop_filter =
        DlImageFilter::MakeBlur(30 + i, 30, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                      /*backdrop_id=*/1);
    builder.Restore();
    builder.Restore();
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBackdropBlurHugeSigma) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kGreen());
  builder.DrawCircle(DlPoint(400, 400), 300, paint);

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrc);

  auto backdrop_filter =
      DlImageFilter::MakeBlur(999999, 999999, DlTileMode::kClamp);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get());
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBoundedBlur) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(0.0, 0.0), DlImageSampling::kNearestNeighbor,
                    &paint);

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrcOver);
  builder.Save();

  // Subcase 1: The 1st branch of downsampling, where the coverage hint is
  // non-null but was ignored during snapshotting.

  builder.Scale(1.1, 1.2);
  builder.Rotate(10);
  DlRect rect1 = DlRect::MakeLTRB(70, 70, 313, 170);
  builder.ClipRect(rect1);
  auto backdrop_filter1 =
      DlBlurImageFilter::Make(20, 20, DlTileMode::kDecal, /*bounds=*/rect1);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter1.get());
  builder.Restore();
  builder.Restore();

  // Subcase 2: The 2nd branch of downsampling, where the coverage hint is null
  // or was already used during snapshotting.

  builder.Scale(1.1, 1.2);
  builder.Rotate(10);
  DlRect rect2 = DlRect::MakeLTRB(55, 190, 298, 290);
  builder.ClipRect(rect2);
  auto backdrop_filter2 =
      DlBlurImageFilter::Make(20, 20, DlTileMode::kDecal, /*bounds=*/rect2);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter2.get());
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBoundedBlurWithTranslation) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(0.0, 0.0), DlImageSampling::kNearestNeighbor,
                    &paint);

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrcOver);

  // Subcase 1: Simple translation (e.g., scrolled list item).
  builder.Save();
  builder.Translate(100, 150);
  DlRect rect1 = DlRect::MakeXYWH(0, 0, 200, 100);
  builder.ClipRect(rect1);
  auto backdrop_filter1 =
      DlBlurImageFilter::Make(20, 20, DlTileMode::kDecal, /*bounds=*/rect1);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter1.get());
  builder.Restore();
  builder.Restore();

  // Subcase 2: Translation with scale and rotation.
  builder.Save();
  builder.Translate(50, 300);
  builder.Scale(1.2, 1.2);
  builder.Rotate(5);
  DlRect rect2 = DlRect::MakeXYWH(10, 10, 180, 80);
  builder.ClipRect(rect2);
  auto backdrop_filter2 =
      DlBlurImageFilter::Make(15, 15, DlTileMode::kDecal, /*bounds=*/rect2);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter2.get());
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderBoundedBlurInTranslatedSaveLayer) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("boston.jpg"));
  DlRect image_bounds = DlRect::MakeWH(image->width(), image->height());

  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint image_paint;
  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrcOver);

  // Subcase 1: Bounded backdrop blur inside a translated SaveLayer.
  builder.Save();
  builder.Translate(100, 150);
  DlRect layer_rect1 = DlRect::MakeXYWH(0, 0, 300, 150);
  builder.ClipRect(layer_rect1);
  builder.SaveLayer(layer_rect1, nullptr);
  builder.DrawImageRect(image, image_bounds, layer_rect1,
                        DlImageSampling::kLinear, &image_paint);
  DlRect blur_rect1 = DlRect::MakeXYWH(0, 0, 300, 75);
  builder.Save();
  builder.ClipRect(blur_rect1);
  auto backdrop_filter1 = DlBlurImageFilter::Make(10, 10, DlTileMode::kClamp,
                                                  /*bounds=*/blur_rect1);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter1.get());
  builder.Restore();
  builder.Restore();
  builder.Restore();
  builder.Restore();

  // Subcase 2: Nested translated and scaled SaveLayers with bounded blur.
  builder.Save();
  builder.Translate(100, 350);
  DlRect layer_rect2 = DlRect::MakeXYWH(0, 0, 300, 150);
  builder.ClipRect(layer_rect2);
  builder.SaveLayer(layer_rect2, nullptr);
  builder.Save();
  builder.Translate(20, 10);
  builder.Scale(0.8f, 0.8f);
  builder.ClipRect(layer_rect2);
  builder.SaveLayer(layer_rect2, nullptr);
  builder.DrawImageRect(image, image_bounds, layer_rect2,
                        DlImageSampling::kLinear, &image_paint);
  DlRect blur_rect2 = DlRect::MakeXYWH(40, 30, 220, 75);
  builder.Save();
  builder.ClipRect(blur_rect2);
  auto backdrop_filter2 = DlBlurImageFilter::Make(10, 10, DlTileMode::kClamp,
                                                  /*bounds=*/blur_rect2);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter2.get());
  builder.Restore();
  builder.Restore();
  builder.Restore();
  builder.Restore();
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, CanRenderClippedBlur) {
  DisplayListBuilder builder;
  builder.ClipRect(DlRect::MakeXYWH(100, 150, 400, 400));

  DlPaint paint;
  paint.setColor(DlColor::kGreen());
  paint.setImageFilter(DlImageFilter::MakeBlur(20, 20, DlTileMode::kDecal));
  builder.DrawCircle(DlPoint(400, 400), 200, paint);
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, ComposePaintBlurOuter) {
  DisplayListBuilder builder;

  DlPaint background;
  background.setColor(DlColor(1.0, 0.1, 0.1, 0.1, DlColorSpace::kSRGB));
  builder.DrawPaint(background);

  DlPaint paint;
  paint.setColor(DlColor::kGreen());
  float matrix[] = {
      0, 1, 0, 0, 0,  //
      1, 0, 0, 0, 0,  //
      0, 0, 1, 0, 0,  //
      0, 0, 0, 1, 0   //
  };
  std::shared_ptr<DlImageFilter> color_filter =
      DlImageFilter::MakeColorFilter(DlColorFilter::MakeMatrix(matrix));
  std::shared_ptr<DlImageFilter> blur =
      DlImageFilter::MakeBlur(20, 20, DlTileMode::kDecal);
  paint.setImageFilter(DlImageFilter::MakeCompose(blur, color_filter));
  builder.DrawCircle(DlPoint(400, 400), 200, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, ComposePaintBlurInner) {
  DisplayListBuilder builder;

  DlPaint background;
  background.setColor(DlColor(1.0, 0.1, 0.1, 0.1, DlColorSpace::kSRGB));
  builder.DrawPaint(background);

  DlPaint paint;
  paint.setColor(DlColor::kGreen());
  float matrix[] = {
      0, 1, 0, 0, 0,  //
      1, 0, 0, 0, 0,  //
      0, 0, 1, 0, 0,  //
      0, 0, 0, 1, 0   //
  };
  std::shared_ptr<DlImageFilter> color_filter =
      DlImageFilter::MakeColorFilter(DlColorFilter::MakeMatrix(matrix));
  std::shared_ptr<DlImageFilter> blur =
      DlImageFilter::MakeBlur(20, 20, DlTileMode::kDecal);
  paint.setImageFilter(DlImageFilter::MakeCompose(color_filter, blur));
  builder.DrawCircle(DlPoint(400, 400), 200, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, ClippedBlurFilterRendersCorrectlyInteractive) {
  auto callback = [&]() -> sk_sp<DisplayList> {
    static PlaygroundPoint playground_point(Point(400, 400), 20,
                                            Color::Green());
    auto point = DrawPlaygroundPoint(playground_point);

    DisplayListBuilder builder;
    auto location = point - Point(400, 400);
    builder.Translate(location.x, location.y);

    DlPaint paint;
    Sigma sigma = Radius{120 * 3};
    paint.setMaskFilter(
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma.sigma));
    paint.setColor(DlColor::kRed());

    DlPath path = DlPath::MakeRect(DlRect::MakeLTRB(0, 0, 800, 800));
    path = path + DlPath::MakeCircle(DlPoint(0, 0), 0.5);
    builder.DrawPath(path, paint);
    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, ClippedBlurFilterRendersCorrectly) {
  DisplayListBuilder builder;
  builder.Translate(0, -400);
  DlPaint paint;

  Sigma sigma = Radius{120 * 3};
  paint.setMaskFilter(
      DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma.sigma));
  paint.setColor(DlColor::kRed());

  DlPath path = DlPath::MakeRect(DlRect::MakeLTRB(0, 0, 800, 800));
  path = path + DlPath::MakeCircle(DlPoint(0, 0), 0.5);
  builder.DrawPath(path, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, ClearBlendWithBlur) {
  DisplayListBuilder builder;
  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 600.0, 600.0), paint);

  DlPaint clear;
  clear.setBlendMode(DlBlendMode::kClear);
  clear.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 20));

  builder.DrawCircle(DlPoint(300.0, 300.0), 200.0, clear);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, BlurHasNoEdge) {
  Scalar sigma = 47.6;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Sigma", &sigma, 0, 50);
      ImGui::End();
    }
    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);
    builder.DrawPaint({});

    DlPaint paint;
    paint.setColor(DlColor::kGreen());
    paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma));

    builder.DrawRect(DlRect::MakeXYWH(300, 300, 200, 200), paint);
    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, MaskBlurWithZeroSigmaIsSkipped) {
  DisplayListBuilder builder;

  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 0));

  builder.DrawCircle(DlPoint(300, 300), 200, paint);
  builder.DrawRect(DlRect::MakeLTRB(100, 300, 500, 600), paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, MaskBlurOnZeroDimensionIsSkippedWideGamut) {
  // Must be called before any methods that use the context to ensure that
  // this test is always run with wide gamut support.
  if (!EnsureContextSupportsWideGamut()) {
    GTEST_SKIP() << "This backend doesn't yet support wide gamut.";
  }

  // Making sure this test is run on a wide gamut enabled backend
  EXPECT_EQ(GetContext()->GetCapabilities()->GetDefaultColorFormat(),
            PixelFormat::kB10G10R10A10XR);

  DisplayListBuilder builder;
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  DlPaint paint;
  paint.setColor(DlColor::kBlue());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 10));

  // Zero height above
  builder.DrawRect(DlRect::MakeLTRB(100, 250, 500, 250), paint);
  // Regular rect
  builder.DrawRect(DlRect::MakeLTRB(100, 300, 500, 600), paint);
  // Zero width to the right
  builder.DrawRect(DlRect::MakeLTRB(550, 300, 550, 600), paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

struct MaskBlurTestConfig {
  DlBlurStyle style = DlBlurStyle::kNormal;
  Scalar sigma = 1.0f;
  Scalar alpha = 1.0f;
  std::shared_ptr<DlImageFilter> image_filter;
  bool invert_colors = false;
  DlBlendMode blend_mode = DlBlendMode::kSrcOver;
};

static sk_sp<DisplayList> MaskBlurVariantTest(
    const AiksTest& test_context,
    const MaskBlurTestConfig& config) {
  DisplayListBuilder builder;
  builder.Scale(test_context.GetContentScale().x,
                test_context.GetContentScale().y);
  builder.Scale(0.8f, 0.8f);
  builder.Translate(50.f, 50.f);

  DlPaint draw_paint;
  draw_paint.setColor(
      DlColor::RGBA(Color::AntiqueWhite().red, Color::AntiqueWhite().green,
                    Color::AntiqueWhite().blue, Color::AntiqueWhite().alpha));
  builder.DrawPaint(draw_paint);

  DlPaint paint;
  paint.setMaskFilter(DlBlurMaskFilter::Make(config.style, config.sigma));
  paint.setInvertColors(config.invert_colors);
  paint.setImageFilter(config.image_filter);
  paint.setBlendMode(config.blend_mode);

  const Scalar x = 50;
  const Scalar radius = 20.0f;
  const Scalar y_spacing = 100.0f;
  Scalar alpha = config.alpha * 255;

  Scalar y = 50;
  paint.setColor(DlColor::kCrimson().withAlpha(alpha));
  builder.DrawRect(DlRect::MakeXYWH(x + 25 - radius / 2, y + radius / 2,  //
                                    radius, 60.0f - radius),
                   paint);

  y += y_spacing;
  paint.setColor(DlColor::kBlue().withAlpha(alpha));
  builder.DrawCircle(DlPoint{x + 25, y + 25}, radius, paint);

  y += y_spacing;
  paint.setColor(DlColor::kGreen().withAlpha(alpha));
  builder.DrawOval(DlRect::MakeXYWH(x + 25 - radius / 2, y + radius / 2,  //
                                    radius, 60.0f - radius),
                   paint);

  y += y_spacing;
  paint.setColor(DlColor::kPurple().withAlpha(alpha));
  DlRoundRect rrect = DlRoundRect::MakeRectXY(
      DlRect::MakeXYWH(x, y, 60.0f, 60.0f), radius, radius);
  builder.DrawRoundRect(rrect, paint);

  y += y_spacing;
  paint.setColor(DlColor::kOrange().withAlpha(alpha));

  rrect = DlRoundRect::MakeRectXY(DlRect::MakeXYWH(x, y, 60.0f, 60.0f),  //
                                  radius, 5.0);
  builder.DrawRoundRect(rrect, paint);

  y += y_spacing;
  paint.setColor(DlColor::kMaroon().withAlpha(alpha));

  {
    DlPathBuilder path_builder;
    path_builder.MoveTo(DlPoint(x + 0, y + 60));
    path_builder.LineTo(DlPoint(x + 30, y + 0));
    path_builder.LineTo(DlPoint(x + 60, y + 60));
    path_builder.Close();

    builder.DrawPath(path_builder.TakePath(), paint);
  }

  y += y_spacing;
  paint.setColor(DlColor::kMaroon().withAlpha(alpha));
  {
    DlPath path = DlPath::MakeArc(Rect::MakeXYWH(x + 5, y, 50, 50),  //
                                  Degrees(90), Degrees(180), false) +
                  DlPath::MakeArc(Rect::MakeXYWH(x + 25, y, 50, 50),  //
                                  Degrees(90), Degrees(180), false);
    builder.DrawPath(path, paint);
  }

  return builder.Build();
}

static const std::map<std::string, MaskBlurTestConfig> kPaintVariations = {
    // 1. Normal style, translucent, zero sigma.
    {"NormalTranslucentZeroSigma",
     {.style = DlBlurStyle::kNormal, .sigma = 0.0f, .alpha = 0.5f}},
    // 2. Normal style, translucent.
    {"NormalTranslucent",
     {.style = DlBlurStyle::kNormal, .sigma = 8.0f, .alpha = 0.5f}},
    // 3. Solid style, translucent.
    {"SolidTranslucent",
     {.style = DlBlurStyle::kSolid, .sigma = 8.0f, .alpha = 0.5f}},
    // 4. Solid style, opaque.
    {"SolidOpaque", {.style = DlBlurStyle::kSolid, .sigma = 8.0f}},
    // 5. Solid style, translucent, color & image filtered.
    {"SolidTranslucentWithFilters",
     {.style = DlBlurStyle::kSolid,
      .sigma = 8.0f,
      .alpha = 0.5f,
      .image_filter = DlImageFilter::MakeBlur(3, 3, DlTileMode::kClamp),
      .invert_colors = true}},
    // 6. Solid style, translucent, exclusion blended.
    {"SolidTranslucentExclusionBlend",
     {.style = DlBlurStyle::kSolid,
      .sigma = 8.0f,
      .alpha = 0.5f,
      .blend_mode = DlBlendMode::kExclusion}},
    // 7. Inner style, translucent.
    {"InnerTranslucent",
     {.style = DlBlurStyle::kInner, .sigma = 8.0f, .alpha = 0.5f}},
    // 8. Inner style, translucent, blurred.
    {"InnerTranslucentWithBlurImageFilter",
     {.style = DlBlurStyle::kInner,
      .sigma = 8.0f,
      .alpha = 0.5f,
      .image_filter = DlImageFilter::MakeBlur(3, 3, DlTileMode::kClamp)}},
    // 9. Outer style, translucent.
    {"OuterTranslucent",
     {.style = DlBlurStyle::kOuter, .sigma = 8.0f, .alpha = 0.5f}},
    // 10. Outer style, opaque, image filtered.
    {"OuterOpaqueWithBlurImageFilter",
     {.style = DlBlurStyle::kOuter,
      .sigma = 8.0f,
      .image_filter = DlImageFilter::MakeBlur(3, 3, DlTileMode::kClamp)}}};

#define MASK_BLUR_VARIANT_TEST(config)                              \
  TEST_P(AiksTest, MaskBlurVariantTest##config) {                   \
    ASSERT_TRUE(OpenPlaygroundHere(                                 \
        MaskBlurVariantTest(*this, kPaintVariations.at(#config)))); \
  }

MASK_BLUR_VARIANT_TEST(NormalTranslucentZeroSigma)
MASK_BLUR_VARIANT_TEST(NormalTranslucent)
MASK_BLUR_VARIANT_TEST(SolidTranslucent)
MASK_BLUR_VARIANT_TEST(SolidOpaque)
MASK_BLUR_VARIANT_TEST(SolidTranslucentWithFilters)
MASK_BLUR_VARIANT_TEST(SolidTranslucentExclusionBlend)
MASK_BLUR_VARIANT_TEST(InnerTranslucent)
MASK_BLUR_VARIANT_TEST(InnerTranslucentWithBlurImageFilter)
MASK_BLUR_VARIANT_TEST(OuterTranslucent)
MASK_BLUR_VARIANT_TEST(OuterOpaqueWithBlurImageFilter)

#undef MASK_BLUR_VARIANT_TEST

// A filled round superellipse with uniform corner radii, a solid color, and a
// mask blur is drawn by Canvas::AttemptDrawBlurredRSuperellipse with the
// dedicated RSuperellipseBlur SDF shader rather than a Gaussian blur.
TEST_P(AiksTest, SolidColorRoundSuperellipseMaskBlur) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.DrawColor(DlColor::kWhite(), DlBlendMode::kSrc);

  constexpr std::array<Scalar, 4> kSigmas = {2, 8, 16, 32};
  for (size_t i = 0; i < kSigmas.size(); i++) {
    DlPaint paint;
    paint.setColor(DlColor::kCornflowerBlue());
    paint.setMaskFilter(
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, kSigmas[i]));
    builder.DrawRoundSuperellipse(
        DlRoundSuperellipse::MakeRectRadius(
            DlRect::MakeXYWH(60 + i * 230, 80, 170, 220), /*radius=*/48),
        paint);
  }

  // kSolid takes the two-draw path (blurred shape, then the crisp shape).
  DlPaint solid;
  solid.setColor(DlColor::kOrangeRed());
  solid.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kSolid, 12));
  builder.DrawRoundSuperellipse(
      DlRoundSuperellipse::MakeRectRadius(DlRect::MakeXYWH(60, 420, 400, 180),
                                          /*radius=*/60),
      solid);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurStyleInner) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1));
  builder.DrawPaint(paint);

  paint.setColor(DlColor::kGreen());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kInner, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();

  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurStyleOuter) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
  builder.DrawPaint(paint);

  paint.setColor(DlColor::kGreen());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kOuter, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();

  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurStyleSolid) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
  builder.DrawPaint(paint);

  paint.setColor(DlColor::kGreen());
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kSolid, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();

  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, MaskBlurTexture) {
  Scalar sigma = 30;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Sigma", &sigma, 0, 500);
      ImGui::End();
    }

    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);

    DlPaint paint;
    paint.setColor(DlColor::kGreen());
    paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma));

    builder.DrawImage(
        DlImageImpeller::Make(CreateTextureForFixture("boston.jpg")),
        DlPoint(200, 200), DlImageSampling::kNearestNeighbor, &paint);

    DlPaint red;
    red.setColor(DlColor::kRed());
    builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);

    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, MaskBlurDoesntStretchContents) {
  Scalar sigma = 70;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Sigma", &sigma, 0, 500);
      ImGui::End();
    }

    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);

    DlPaint paint;
    paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
    builder.DrawPaint(paint);

    std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");

    builder.Transform(Matrix::MakeTranslation({100, 100}) *
                      Matrix::MakeScale({0.5, 0.5, 1.0f}));

    paint.setColorSource(DlColorSource::MakeImage(
        DlImageImpeller::Make(boston), DlTileMode::kRepeat, DlTileMode::kRepeat,
        DlImageSampling::kMipmapLinear));
    paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, sigma));

    builder.DrawRect(DlRect::MakeXYWH(0, 0, boston->GetSize().width,
                                      boston->GetSize().height),
                     paint);

    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, GaussianBlurAtPeripheryVertical) {
  DisplayListBuilder builder;

  DlPaint paint;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  paint.setColor(DlColor::kLimeGreen());
  DlRoundRect rrect = DlRoundRect::MakeRectXY(
      DlRect::MakeLTRB(0, 0, GetWindowSize().width, 100), 10, 10);
  builder.DrawRoundRect(rrect, paint);

  paint.setColor(DlColor::kMagenta());
  rrect = DlRoundRect::MakeRectXY(
      DlRect::MakeLTRB(0, 110, GetWindowSize().width, 210), 10, 10);
  builder.DrawRoundRect(rrect, paint);
  builder.ClipRect(DlRect::MakeLTRB(100, 0, 200, GetWindowSize().height));

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrc);

  auto backdrop_filter = DlImageFilter::MakeBlur(20, 20, DlTileMode::kClamp);

  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get());
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurAtPeripheryHorizontal) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);
  std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");
  builder.DrawImageRect(
      DlImageImpeller::Make(boston),
      DlRect::MakeXYWH(0, 0, boston->GetSize().width, boston->GetSize().height),
      DlRect::MakeLTRB(0, 0, GetWindowSize().width, 100),
      DlImageSampling::kNearestNeighbor);

  DlPaint paint;
  paint.setColor(DlColor::kMagenta());

  DlRoundRect rrect = DlRoundRect::MakeRectXY(
      DlRect::MakeLTRB(0, 110, GetWindowSize().width, 210), 10, 10);
  builder.DrawRoundRect(rrect, paint);
  builder.ClipRect(DlRect::MakeLTRB(0, 50, GetWindowSize().width, 150));

  DlPaint save_paint;
  save_paint.setBlendMode(DlBlendMode::kSrc);

  auto backdrop_filter = DlImageFilter::MakeBlur(20, 20, DlTileMode::kClamp);
  builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get());

  builder.Restore();
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurAnimatedBackdrop) {
  // This test is for checking out how stable rendering is when content is
  // translated underneath a blur.  Animating under a blur can cause
  // *shimmering* to happen as a result of pixel alignment.
  // See also: https://github.com/flutter/flutter/issues/140193
  auto boston =
      CreateTextureForFixture("boston.jpg", /*enable_mipmapping=*/true);
  ASSERT_TRUE(boston);
  int64_t count = 0;
  Scalar sigma = 20.0;
  Scalar freq = 0.1;
  Scalar amp = 50.0;
  auto callback = [&]() -> sk_sp<DisplayList> {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Sigma", &sigma, 0, 200);
      ImGui::SliderFloat("Frequency", &freq, 0.01, 2.0);
      ImGui::SliderFloat("Amplitude", &amp, 1, 100);
      ImGui::End();
    }

    DisplayListBuilder builder;
    builder.Scale(GetContentScale().x, GetContentScale().y);
    Scalar y = amp * sin(freq * 2.0 * M_PI * count / 60);
    builder.DrawImage(DlImageImpeller::Make(boston),
                      DlPoint(1024 / 2 - boston->GetSize().width / 2,
                              (768 / 2 - boston->GetSize().height / 2) + y),
                      DlImageSampling::kMipmapLinear);
    static PlaygroundPoint point_a(Point(100, 100), 20, Color::Red());
    static PlaygroundPoint point_b(Point(900, 700), 20, Color::Red());
    auto [handle_a, handle_b] = DrawPlaygroundLine(point_a, point_b);

    builder.ClipRect(
        DlRect::MakeLTRB(handle_a.x, handle_a.y, handle_b.x, handle_b.y));
    builder.ClipRect(DlRect::MakeLTRB(100, 100, 900, 700));

    DlPaint paint;
    paint.setBlendMode(DlBlendMode::kSrc);

    auto backdrop_filter =
        DlImageFilter::MakeBlur(sigma, sigma, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &paint, backdrop_filter.get());
    count += 1;
    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, GaussianBlurStyleInnerGradient) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
  builder.DrawPaint(paint);

  std::vector<DlColor> colors = {DlColor::RGBA(0.9568, 0.2627, 0.2118, 1.0),
                                 DlColor::RGBA(0.7568, 0.2627, 0.2118, 1.0)};
  std::vector<Scalar> stops = {0.0, 1.0};

  paint = DlPaint{};
  paint.setColorSource(DlColorSource::MakeLinear(
      /*start_point=*/{0, 0},
      /*end_point=*/{200, 200},
      /*stop_count=*/colors.size(),
      /*colors=*/colors.data(),
      /*stops=*/stops.data(),
      /*tile_mode=*/DlTileMode::kMirror));
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kInner, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();
  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurStyleSolidGradient) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
  builder.DrawPaint(paint);

  std::vector<DlColor> colors = {DlColor::RGBA(0.9568, 0.2627, 0.2118, 1.0),
                                 DlColor::RGBA(0.7568, 0.2627, 0.2118, 1.0)};
  std::vector<Scalar> stops = {0.0, 1.0};

  paint = DlPaint{};
  paint.setColorSource(DlColorSource::MakeLinear(
      /*start_point=*/{0, 0},
      /*end_point=*/{200, 200},
      /*stop_count=*/colors.size(),
      /*colors=*/colors.data(),
      /*stops=*/stops.data(),
      /*tile_mode=*/DlTileMode::kMirror));
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kSolid, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();
  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurStyleOuterGradient) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  DlPaint paint;
  paint.setColor(DlColor::RGBA(0.1, 0.1, 0.1, 1.0));
  builder.DrawPaint(paint);

  std::vector<DlColor> colors = {DlColor::RGBA(0.9568, 0.2627, 0.2118, 1.0),
                                 DlColor::RGBA(0.7568, 0.2627, 0.2118, 1.0)};
  std::vector<Scalar> stops = {0.0, 1.0};

  paint = DlPaint{};
  paint.setColorSource(DlColorSource::MakeLinear(
      /*start_point=*/{0, 0},
      /*end_point=*/{200, 200},
      /*stop_count=*/colors.size(),
      /*colors=*/colors.data(),
      /*stops=*/stops.data(),
      /*tile_mode=*/DlTileMode::kMirror));
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kOuter, 30));

  DlPathBuilder path_builder;
  path_builder.MoveTo(DlPoint(200, 200));
  path_builder.LineTo(DlPoint(300, 400));
  path_builder.LineTo(DlPoint(100, 400));
  path_builder.Close();
  builder.DrawPath(path_builder.TakePath(), paint);

  // Draw another thing to make sure the clip area is reset.
  DlPaint red;
  red.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeXYWH(0, 0, 200, 200), red);
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurScaledAndClipped) {
  DisplayListBuilder builder;
  std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");
  Rect bounds =
      Rect::MakeXYWH(0, 0, boston->GetSize().width, boston->GetSize().height);
  Vector2 image_center = Vector2(bounds.GetSize() / 2);

  DlPaint paint;
  paint.setImageFilter(DlImageFilter::MakeBlur(20, 20, DlTileMode::kDecal));

  Vector2 clip_size = {150, 75};
  Vector2 center = Vector2(1024, 768) / 2;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  auto rect = Rect::MakeEllipseBounds(center, clip_size);
  builder.ClipRect(DlRect::MakeLTRB(rect.GetLeft(), rect.GetTop(),
                                    rect.GetRight(), rect.GetBottom()));
  builder.Translate(center.x, center.y);
  builder.Scale(0.6, 0.6);

  DlRect sk_bounds = DlRect::MakeLTRB(bounds.GetLeft(), bounds.GetTop(),
                                      bounds.GetRight(), bounds.GetBottom());
  Rect dest = bounds.Shift(-image_center);
  DlRect sk_dst = DlRect::MakeLTRB(dest.GetLeft(), dest.GetTop(),
                                   dest.GetRight(), dest.GetBottom());
  builder.DrawImageRect(DlImageImpeller::Make(boston), /*src=*/sk_bounds,
                        /*dst=*/sk_dst, DlImageSampling::kNearestNeighbor,
                        &paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurRotatedAndClippedInteractive) {
  std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");

  auto callback = [&]() -> sk_sp<DisplayList> {
    const char* tile_mode_names[] = {"Clamp", "Repeat", "Mirror", "Decal"};
    const DlTileMode tile_modes[] = {DlTileMode::kClamp, DlTileMode::kRepeat,
                                     DlTileMode::kMirror, DlTileMode::kDecal};

    static float rotation = 0;
    static float scale = 0.6;
    static int selected_tile_mode = 3;

    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Rotation (degrees)", &rotation, -180, 180);
      ImGui::SliderFloat("Scale", &scale, 0, 2.0);
      ImGui::Combo("Tile mode", &selected_tile_mode, tile_mode_names,
                   sizeof(tile_mode_names) / sizeof(char*));
      ImGui::End();
    }

    DisplayListBuilder builder;
    Rect bounds =
        Rect::MakeXYWH(0, 0, boston->GetSize().width, boston->GetSize().height);
    Vector2 image_center = Vector2(bounds.GetSize() / 2);
    DlPaint paint;
    paint.setImageFilter(
        DlImageFilter::MakeBlur(20, 20, tile_modes[selected_tile_mode]));

    static PlaygroundPoint point_a(Point(362, 309), 20, Color::Red());
    static PlaygroundPoint point_b(Point(662, 459), 20, Color::Red());
    auto [handle_a, handle_b] = DrawPlaygroundLine(point_a, point_b);
    Vector2 center = Vector2(1024, 768) / 2;

    builder.Scale(GetContentScale().x, GetContentScale().y);
    builder.ClipRect(
        DlRect::MakeLTRB(handle_a.x, handle_a.y, handle_b.x, handle_b.y));
    builder.Translate(center.x, center.y);
    builder.Scale(scale, scale);
    builder.Rotate(rotation);

    DlRect sk_bounds = DlRect::MakeLTRB(bounds.GetLeft(), bounds.GetTop(),
                                        bounds.GetRight(), bounds.GetBottom());
    Rect dest = bounds.Shift(-image_center);
    DlRect sk_dst = DlRect::MakeLTRB(dest.GetLeft(), dest.GetTop(),
                                     dest.GetRight(), dest.GetBottom());
    builder.DrawImageRect(DlImageImpeller::Make(boston), /*src=*/sk_bounds,
                          /*dst=*/sk_dst, DlImageSampling::kNearestNeighbor,
                          &paint);
    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, GaussianBlurOneDimension) {
  DisplayListBuilder builder;

  builder.Scale(GetContentScale().x, GetContentScale().y);
  builder.Scale(0.5, 0.5);

  std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");
  builder.DrawImage(DlImageImpeller::Make(boston), DlPoint(100, 100), {});

  DlPaint paint;
  paint.setBlendMode(DlBlendMode::kSrc);

  auto backdrop_filter = DlImageFilter::MakeBlur(50, 0, DlTileMode::kClamp);
  builder.SaveLayer(std::nullopt, &paint, backdrop_filter.get());
  builder.Restore();
  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Smoketest to catch issues with the coverage hint.
// Draws a rotated blurred image within a rectangle clip. The center of the clip
// rectangle is the center of the rotated image. The entire area of the clip
// rectangle should be filled with opaque colors output by the blur.
TEST_P(AiksTest, GaussianBlurRotatedAndClipped) {
  DisplayListBuilder builder;

  std::shared_ptr<Texture> boston = CreateTextureForFixture("boston.jpg");
  Rect bounds =
      Rect::MakeXYWH(0, 0, boston->GetSize().width, boston->GetSize().height);

  DlPaint paint;
  paint.setImageFilter(DlImageFilter::MakeBlur(20, 20, DlTileMode::kDecal));

  Vector2 image_center = Vector2(bounds.GetSize() / 2);
  Vector2 clip_size = {150, 75};
  Vector2 center = Vector2(1024, 768) / 2;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  auto clip_bounds = Rect::MakeEllipseBounds(center, clip_size);
  builder.ClipRect(DlRect::MakeLTRB(clip_bounds.GetLeft(), clip_bounds.GetTop(),
                                    clip_bounds.GetRight(),
                                    clip_bounds.GetBottom()));
  builder.Translate(center.x, center.y);
  builder.Scale(0.6, 0.6);
  builder.Rotate(25);

  auto dst_rect = bounds.Shift(-image_center);
  builder.DrawImageRect(
      DlImageImpeller::Make(boston), /*src=*/
      DlRect::MakeLTRB(bounds.GetLeft(), bounds.GetTop(), bounds.GetRight(),
                       bounds.GetBottom()),
      /*dst=*/
      DlRect::MakeLTRB(dst_rect.GetLeft(), dst_rect.GetTop(),
                       dst_rect.GetRight(), dst_rect.GetBottom()),
      DlImageSampling::kMipmapLinear, &paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, GaussianBlurRotatedNonUniform) {
  auto callback = [&]() -> sk_sp<DisplayList> {
    const char* tile_mode_names[] = {"Clamp", "Repeat", "Mirror", "Decal"};
    const DlTileMode tile_modes[] = {DlTileMode::kClamp, DlTileMode::kRepeat,
                                     DlTileMode::kMirror, DlTileMode::kDecal};

    static float rotation = 45;
    static float scale = 0.6;
    static int selected_tile_mode = 3;

    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Controls", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
      ImGui::SliderFloat("Rotation (degrees)", &rotation, -180, 180);
      ImGui::SliderFloat("Scale", &scale, 0, 2.0);
      ImGui::Combo("Tile mode", &selected_tile_mode, tile_mode_names,
                   sizeof(tile_mode_names) / sizeof(char*));
      ImGui::End();
    }

    DisplayListBuilder builder;

    DlPaint paint;
    paint.setColor(DlColor::kGreen());
    paint.setImageFilter(
        DlImageFilter::MakeBlur(50, 0, tile_modes[selected_tile_mode]));

    Vector2 center = Vector2(1024, 768) / 2;
    builder.Scale(GetContentScale().x, GetContentScale().y);
    builder.Translate(center.x, center.y);
    builder.Scale(scale, scale);
    builder.Rotate(rotation);

    DlRoundRect rrect =
        DlRoundRect::MakeRectXY(DlRect::MakeCircleBounds({0, 0}, 100), 10, 10);
    builder.DrawRoundRect(rrect, paint);
    return builder.Build();
  };

  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, BlurredRectangleWithShader) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  auto paint_lines = [&builder](Scalar dx, Scalar dy, DlPaint paint) {
    auto draw_line = [&builder, &paint](DlPoint a, DlPoint b) {
      DlPath line = DlPath::MakeLine(a, b);
      builder.DrawPath(line, paint);
    };
    paint.setStrokeWidth(5);
    paint.setDrawStyle(DlDrawStyle::kStroke);
    draw_line(DlPoint(dx + 100, dy + 100), DlPoint(dx + 200, dy + 200));
    draw_line(DlPoint(dx + 100, dy + 200), DlPoint(dx + 200, dy + 100));
    draw_line(DlPoint(dx + 150, dy + 100), DlPoint(dx + 200, dy + 150));
    draw_line(DlPoint(dx + 100, dy + 150), DlPoint(dx + 150, dy + 200));
  };

  AiksContext renderer(GetContext(), nullptr);
  DisplayListBuilder recorder_builder;
  for (int x = 0; x < 5; ++x) {
    for (int y = 0; y < 5; ++y) {
      DlRect rect = DlRect::MakeXYWH(x * 20, y * 20, 20, 20);
      DlPaint paint;
      paint.setColor(((x + y) & 1) == 0 ? DlColor::kYellow()
                                        : DlColor::kBlue());

      recorder_builder.DrawRect(rect, paint);
    }
  }
  auto texture =
      DisplayListToTexture(recorder_builder.Build(), {100, 100}, renderer);

  auto image_source = DlColorSource::MakeImage(
      DlImageImpeller::Make(texture), DlTileMode::kRepeat, DlTileMode::kRepeat);
  auto blur_filter = DlImageFilter::MakeBlur(5, 5, DlTileMode::kDecal);

  DlPaint paint;
  paint.setColor(DlColor::kDarkGreen());
  builder.DrawRect(DlRect::MakeLTRB(0, 0, 300, 600), paint);

  paint.setColorSource(image_source);
  builder.DrawRect(DlRect::MakeLTRB(100, 100, 200, 200), paint);

  paint.setColorSource(nullptr);
  paint.setColor(DlColor::kRed());
  builder.DrawRect(DlRect::MakeLTRB(300, 0, 600, 600), paint);

  paint.setColorSource(image_source);
  paint.setImageFilter(blur_filter);
  builder.DrawRect(DlRect::MakeLTRB(400, 100, 500, 200), paint);

  paint.setImageFilter(nullptr);
  paint_lines(0, 300, paint);

  paint.setImageFilter(blur_filter);
  paint_lines(300, 300, paint);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// This addresses a bug where tiny blurs could result in mip maps that beyond
// the limits for the textures used for blurring.
// See also: b/323402168
TEST_P(AiksTest, GaussianBlurSolidColorTinyMipMap) {
  AiksContext renderer(GetContext(), nullptr);

  for (int32_t i = 1; i < 5; ++i) {
    DisplayListBuilder builder;
    Scalar fi = i;
    DlPathBuilder path_builder;
    path_builder.MoveTo(DlPoint(100, 100));
    path_builder.LineTo(DlPoint(100 + fi, 100 + fi));

    DlPaint paint;
    paint.setColor(DlColor::kChartreuse());
    auto blur_filter = DlImageFilter::MakeBlur(0.1, 0.1, DlTileMode::kClamp);
    paint.setImageFilter(blur_filter);

    builder.DrawPath(path_builder.TakePath(), paint);

    auto image = DisplayListToTexture(builder.Build(), {1024, 768}, renderer);
    EXPECT_TRUE(image) << " length " << i;
  }
}

// This addresses a bug where tiny blurs could result in mip maps that beyond
// the limits for the textures used for blurring.
// See also: b/323402168
TEST_P(AiksTest, GaussianBlurBackdropTinyMipMap) {
  AiksContext renderer(GetContext(), nullptr);
  for (int32_t i = 1; i < 5; ++i) {
    DisplayListBuilder builder;

    ISize clip_size = ISize(i, i);
    builder.Save();
    builder.ClipRect(
        DlRect::MakeXYWH(400, 400, clip_size.width, clip_size.height));

    DlPaint paint;
    paint.setColor(DlColor::kGreen());
    auto blur_filter = DlImageFilter::MakeBlur(0.1, 0.1, DlTileMode::kDecal);
    paint.setImageFilter(blur_filter);

    builder.DrawCircle(DlPoint(400, 400), 200, paint);
    builder.Restore();

    auto image = DisplayListToTexture(builder.Build(), {1024, 768}, renderer);
    EXPECT_TRUE(image) << " length " << i;
  }
}

TEST_P(AiksTest,
       CanRenderMultipleBackdropBlurWithSingleBackdropIdDifferentLayers) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(50.0, 50.0),
                    DlImageSampling::kNearestNeighbor, &paint);

  for (int i = 0; i < 6; i++) {
    if (i != 0) {
      DlPaint paint;
      paint.setColor(DlColor::kWhite().withAlphaF(0.95));
      builder.SaveLayer(std::nullopt, &paint);
    }
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(50 + (i * 100), 250, 100, 100), 20, 20);
    builder.Save();
    builder.ClipRoundRect(rrect);

    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);
    auto backdrop_filter = DlImageFilter::MakeBlur(30, 30, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                      /*backdrop_id=*/1);
    builder.Restore();
    builder.Restore();
    if (i != 0) {
      builder.Restore();
    }
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Backdrop filters that share a backdrop but not the result, because they are
// different, in save layers that don't begin where the backdrop does. The
// blurred parts have to line up with the image around them.
TEST_P(AiksTest, BackdropFiltersWithSingleBackdropIdDifferentLayersAndSigmas) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;
  DlPaint paint;
  builder.DrawImage(image, DlPoint(50.0, 50.0),
                    DlImageSampling::kNearestNeighbor, &paint);

  for (int i = 0; i < 6; i++) {
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(50 + (i * 100), 250, 100, 100), 20, 20);
    if (i != 0) {
      DlPaint layer_paint;
      layer_paint.setColor(DlColor::kWhite().withAlphaF(0.95));
      builder.SaveLayer(rrect.GetBounds(), &layer_paint);
    }
    builder.Save();
    builder.ClipRoundRect(rrect);
    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);
    auto backdrop_filter =
        DlImageFilter::MakeBlur(2 + i, 2 + i, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                      /*backdrop_id=*/1);
    builder.Restore();
    builder.Restore();
    if (i != 0) {
      builder.Restore();
    }
  }

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Backdrop filters that share a result, in a save layer that doesn't begin at
// the origin. The blurred squares have to be inside of the outlines.
TEST_P(AiksTest, BackdropGroupInSaveLayerWithOffset) {
  DisplayListBuilder builder;
  builder.DrawPaint(DlPaint().setColor(DlColor::kWhite()));
  builder.Save();
  builder.ClipRect(DlRect::MakeLTRB(100, 100, 600, 400));
  DlPaint layer_paint;
  layer_paint.setColor(DlColor::kWhite().withAlphaF(0.95));
  builder.SaveLayer(DlRect::MakeLTRB(100, 100, 600, 400), &layer_paint);
  builder.DrawPaint(DlPaint().setColor(DlColor::kLightGrey()));

  DlPaint outline;
  outline.setColor(DlColor::kGreen());
  outline.setDrawStyle(DlDrawStyle::kStroke);
  outline.setStrokeWidth(2);
  for (int i = 0; i < 2; i++) {
    builder.DrawRect(DlRect::MakeXYWH(200 + 200 * i, 200, 100, 100),
                     DlPaint().setColor(DlColor::kBlue()));
  }
  for (int i = 0; i < 2; i++) {
    builder.Save();
    builder.ClipRect(DlRect::MakeXYWH(150 + 200 * i, 150, 190, 200));
    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);
    auto blur = DlImageFilter::MakeBlur(10, 10, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, blur.get(),
                      /*backdrop_id=*/1);
    builder.Restore();
    builder.Restore();
    builder.DrawRect(DlRect::MakeXYWH(200 + 200 * i, 200, 100, 100), outline);
  }
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(AiksTest, BackdropGroupUsesCoverageUnionSnapshot) {
  auto image = DlImageImpeller::Make(CreateTextureForFixture("kalimba.jpg"));

  DisplayListBuilder builder;

  DlPaint paint;
  builder.DrawImage(image, DlPoint(0.0, 0.0), DlImageSampling::kNearestNeighbor,
                    &paint);

  // Two grouped backdrop blurs covering (50, 50, 150, 150) and (200, 200, 300,
  // 300)
  for (int i = 0; i < 2; i++) {
    DlRoundRect rrect = DlRoundRect::MakeRectXY(
        DlRect::MakeXYWH(50 + (i * 150), 50 + (i * 150), 100, 100), 20, 20);
    builder.Save();
    builder.ClipRoundRect(rrect);

    DlPaint save_paint;
    save_paint.setBlendMode(DlBlendMode::kSrc);
    auto backdrop_filter = DlImageFilter::MakeBlur(20, 20, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, &save_paint, backdrop_filter.get(),
                      /*backdrop_id=*/1);
    builder.Restore();
    builder.Restore();
  }

  AiksContext renderer(GetContext(), nullptr);
  auto output = DisplayListToTexture(builder.Build(), {1000, 1000}, renderer);
  EXPECT_TRUE(output);

  // Inspect the RenderTargetCache to verify the intermediate blur render
  // targets were sized according to the coverage union (<= 300x300) rather than
  // creating extra full canvas sized textures (1000x1000).
  auto cache = std::static_pointer_cast<RenderTargetCache>(
      renderer.GetContentContext().GetRenderTargetCache());
  bool found_union_sized_blur_target = false;
  size_t full_sized_targets = 0;
  for (auto it = cache->GetRenderTargetDataBegin();
       it != cache->GetRenderTargetDataEnd(); ++it) {
    ISize size = it->render_target.GetRenderTargetSize();
    if (size.width >= 1000 && size.height >= 1000) {
      full_sized_targets++;
    } else if (size.width <= 300 && size.height <= 300 && size.width > 0) {
      found_union_sized_blur_target = true;
    }
  }
  EXPECT_TRUE(found_union_sized_blur_target);
  // Only the root pass / flipped backdrop textures are full sized (at most 2),
  // blur subpass textures are cropped to the union bounds.
  EXPECT_LE(full_sized_targets, 2u);
}

TEST_P(AiksTest, BlurGradientWithOpacity) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  std::vector<DlColor> colors = {DlColor(0xFFFF0000), DlColor(0xFF00FF00)};
  std::vector<Scalar> stops = {0.0, 1.0};

  auto gradient = DlColorSource::MakeLinear(
      {0, 0}, {400, 400}, 2, colors.data(), stops.data(), DlTileMode::kClamp);

  DlPaint save_paint;
  save_paint.setOpacity(0.5);
  builder.SaveLayer(std::nullopt, &save_paint);

  DlPaint paint;
  paint.setColorSource(gradient);
  paint.setMaskFilter(DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 1));
  builder.DrawRect(DlRect::MakeXYWH(100, 100, 200, 200), paint);

  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// The artifacts this test attempts to reproduce don't reproduce on playgrounds.
// The test is animated as an attempt to catch any ghosting that may happen
// when DontCare is used instead of Clear.
// https://github.com/flutter/flutter/issues/171772
TEST_P(AiksTest, CanRenderNestedBackdropBlur) {
  int64_t count = 0;
  auto callback = [&]() -> sk_sp<DisplayList> {
    DisplayListBuilder builder;

    Scalar freq = 1.0;
    Scalar amp = 50.0;
    Scalar offset = amp * sin(freq * 2.0 * M_PI * count / 60.0);

    // Draw some background content to be blurred.
    DlPaint paint;
    paint.setColor(DlColor::kCornflowerBlue());
    builder.DrawCircle(DlPoint(100 + offset, 100), 50, paint);
    paint.setColor(DlColor::kGreenYellow());
    builder.DrawCircle(DlPoint(300, 200 + offset), 100, paint);
    paint.setColor(DlColor::kDarkMagenta());
    builder.DrawCircle(DlPoint(140, 170), 75, paint);
    paint.setColor(DlColor::kOrangeRed());
    builder.DrawCircle(DlPoint(180 + offset, 120 + offset), 100, paint);

    // This is the first backdrop blur, simulating the navigation transition.
    auto backdrop_filter1 = DlImageFilter::MakeBlur(15, 15, DlTileMode::kClamp);
    builder.SaveLayer(std::nullopt, nullptr, backdrop_filter1.get());

    // Draw the semi-transparent container from the second screen.
    DlPaint transparent_paint;
    transparent_paint.setColor(DlColor::kWhite().withAlpha(0.1 * 255));
    builder.DrawPaint(transparent_paint);

    {
      // This is the second, nested backdrop blur.
      auto backdrop_filter2 =
          DlImageFilter::MakeBlur(10, 10, DlTileMode::kClamp);
      builder.Save();
      builder.ClipRect(DlRect::MakeXYWH(150, 150, 300, 300));
      builder.SaveLayer(std::nullopt, nullptr, backdrop_filter2.get());
      builder.Restore();  // Restore from SaveLayer
      builder.Restore();  // Restore from ClipRect
    }

    builder.Restore();  // Restore from the first SaveLayer

    count++;
    return builder.Build();
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

TEST_P(AiksTest, GaussianBlurFlipped) {
  DisplayListBuilder builder;
  builder.Scale(GetContentScale().x, GetContentScale().y);

  builder.DrawRect(DlRect::MakeXYWH(0, 0, 350, 350),
                   DlPaint().setColor(DlColor::kWhite()));

  builder.Save();
  builder.Scale(-1, 1);
  DlPaint paint;
  paint.setImageFilter(DlBlurImageFilter::Make(10, 10, DlTileMode::kDecal));
  builder.SaveLayer(DlRect::MakeLTRB(-150, 100, 150, 200), &paint);
  builder.DrawRect(DlRect::MakeLTRB(-150, 0, 150, 300),
                   DlPaint().setColor(DlColor::kRed()));
  builder.Restore();
  builder.Restore();

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

}  // namespace testing
}  // namespace impeller
