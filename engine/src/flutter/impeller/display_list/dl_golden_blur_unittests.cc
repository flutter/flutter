// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/display_list/dl_golden_unittests.h"

#include "flutter/display_list/dl_builder.h"
#include "flutter/display_list/effects/dl_image_filter.h"
#include "flutter/display_list/effects/dl_mask_filter.h"
#include "flutter/display_list/effects/dl_runtime_effect.h"
#include "flutter/impeller/display_list/dl_runtime_effect_impeller.h"
#include "flutter/impeller/display_list/testing/render_text_in_canvas.h"
#include "flutter/impeller/display_list/testing/rmse.h"
#include "flutter/impeller/geometry/round_rect.h"
#include "flutter/impeller/testing/screenshot.h"
#include "flutter/testing/testing.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using impeller::Font;

TEST_P(DlGoldenTest, TextBlurMaskFilterRespectCTM) {
  impeller::Point content_scale = GetContentScale();
  auto draw = [&](DlCanvas* canvas,
                  const std::vector<std::unique_ptr<DlImage>>& images) {
    canvas->DrawColor(DlColor(0xff111111));
    canvas->Scale(content_scale.x, content_scale.y);
    canvas->Scale(2, 2);
    TextRenderOptions options;
    options.mask_filter =
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, /*sigma=*/10,
                               /*respect_ctm=*/true);
    ASSERT_TRUE(RenderTextInCanvasSkia(canvas, "hello world",
                                       "Roboto-Regular.ttf",  //
                                       DlPoint(101, 101), options)
                    .ok());
    options.mask_filter = nullptr;
    options.color = DlColor::kRed();
    ASSERT_TRUE(RenderTextInCanvasSkia(canvas, "hello world",
                                       "Roboto-Regular.ttf",  //
                                       DlPoint(100, 100), options)
                    .ok());
  };

  DisplayListBuilder builder;
  draw(&builder, /*images=*/{});

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

TEST_P(DlGoldenTest, TextBlurMaskFilterDisrespectCTM) {
  impeller::Point content_scale = GetContentScale();
  auto draw = [&](DlCanvas* canvas,
                  const std::vector<std::unique_ptr<DlImage>>& images) {
    canvas->DrawColor(DlColor(0xff111111));
    canvas->Scale(content_scale.x, content_scale.y);
    canvas->Scale(2, 2);
    TextRenderOptions options;
    options.mask_filter =
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, /*sigma=*/10,
                               /*respect_ctm=*/false);
    ASSERT_TRUE(RenderTextInCanvasSkia(canvas, "hello world",
                                       "Roboto-Regular.ttf",  //
                                       DlPoint(101, 101), options)
                    .ok());
    options.mask_filter = nullptr;
    options.color = DlColor::kRed();
    ASSERT_TRUE(RenderTextInCanvasSkia(canvas, "hello world",
                                       "Roboto-Regular.ttf",  //
                                       DlPoint(100, 100), options)
                    .ok());
  };

  DisplayListBuilder builder;
  draw(&builder, /*images=*/{});

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// This is a test to make sure that we don't regress "shimmering" in the
// gaussian blur. Shimmering is abrupt changes in signal when making tiny
// changes to the blur parameters.
//
// See also:
//   - https://github.com/flutter/flutter/issues/152195
TEST_P(DlGoldenTest, ShimmerTest) {
  impeller::Point content_scale = GetContentScale();
  auto draw = [&](DlCanvas* canvas, const std::vector<sk_sp<DlImage>>& images,
                  float sigma) {
    canvas->DrawColor(DlColor(0xff111111));
    canvas->Scale(content_scale.x, content_scale.y);

    DlPaint paint;
    canvas->DrawImage(images[0], DlPoint(10.135, 10.36334),
                      DlImageSampling::kLinear, &paint);

    DlRect save_layer_bounds = DlRect::MakeLTRB(0, 0, 1024, 768);
    auto blur = DlImageFilter::MakeBlur(sigma, sigma, DlTileMode::kDecal);
    canvas->ClipRect(DlRect::MakeLTRB(11.125, 10.3737, 911.25, 755.3333));
    canvas->SaveLayer(save_layer_bounds, /*paint=*/nullptr, blur.get());
    canvas->Restore();
  };

  std::vector<sk_sp<DlImage>> images;
  images.emplace_back(CreateDlImageForFixture("boston.jpg"));

  auto make_screenshot = [&](float sigma) {
    DisplayListBuilder builder;
    draw(&builder, images, sigma);

    std::unique_ptr<impeller::testing::Screenshot> screenshot =
        MakeScreenshot(builder.Build());
    return screenshot;
  };

  float start_sigma = 10.0f;
  std::unique_ptr<impeller::testing::Screenshot> left =
      make_screenshot(start_sigma);
  if (!left) {
    GTEST_SKIP() << "making screenshots not supported.";
  }

  double average_rmse = 0.0;
  const int32_t sample_count = 200;
  for (int i = 1; i <= sample_count; ++i) {
    float sigma = start_sigma + (i / 2.f);
    std::unique_ptr<impeller::testing::Screenshot> right =
        make_screenshot(sigma);
    double rmse = RMSE(left.get(), right.get());
    average_rmse += rmse;

    // To debug this output the frames can be written out to disk then
    // transformed to a video with ffmpeg.
    //
    // ## save images command
    // std::stringstream ss;
    // ss << "_" << std::setw(3) << std::setfill('0') << (i - 1);
    // SaveScreenshot(std::move(left), ss.str());
    //
    // ## ffmpeg command
    // ```
    // ffmpeg -framerate 30 -pattern_type glob -i '*.png' \
    //   -c:v libx264 -pix_fmt yuv420p out.mp4
    // ```
    left = std::move(right);
  }

  average_rmse = average_rmse / sample_count;

  // This is a somewhat arbitrary threshold. It could be increased if we wanted.
  // In the problematic cases previously we should values like 28. Before
  // increasing this you should manually inspect the behavior in
  // `AiksTest.GaussianBlurAnimatedBackdrop`. Average RMSE is a able to catch
  // shimmer but it isn't perfect.
  EXPECT_TRUE(average_rmse < 1.0) << "average_rmse: " << average_rmse;
  // An average rmse of 0 would mean that the blur isn't blurring.
  EXPECT_TRUE(average_rmse >= 0.0) << "average_rmse: " << average_rmse;
}

namespace {

constexpr DlRect kScreen = DlRect::MakeLTRB(0, 0, 1024, 768);

/// Filters the backdrop in `filtered`, and only shows what is in `shown`.
sk_sp<DisplayList> DrawFilteredBackdrop(const sk_sp<DlImage>& image,
                                        const impeller::Point& content_scale,
                                        const DlImageFilter* filter,
                                        const DlRect& filtered,
                                        const DlRect& shown) {
  DisplayListBuilder builder;
  builder.Scale(content_scale.x, content_scale.y);
  builder.DrawImageRect(image, kScreen, DlImageSampling::kLinear);
  // Vertical edges, to notice when the backdrop gets displaced.
  for (int i = 0; i < 11; i++) {
    builder.DrawRect(DlRect::MakeXYWH(i * 100, 0, 30, kScreen.GetHeight()),
                     DlPaint(DlColor::kWhite()));
  }

  builder.Save();
  builder.ClipRect(filtered);
  builder.SaveLayer(std::nullopt, /*paint=*/nullptr, filter);
  builder.Restore();
  builder.Restore();

  builder.ClipRect(shown, DlClipOp::kDifference);
  builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);
  return builder.Build();
}

}  // namespace

// The blur of a backdrop must look like a part of the blurred screen wherever
// its clip is, no matter if the clip touches the edges of the screen or not.
TEST_P(DlGoldenTest, BackdropBlurDoesNotDependOnClip) {
  sk_sp<DlImage> image = CreateDlImageForFixture("boston.jpg");
  auto make_screenshot = [&](const DlRect& blurred, const DlRect& shown,
                             const DlSize& sigma) {
    auto blur =
        DlImageFilter::MakeBlur(sigma.width, sigma.height, DlTileMode::kMirror);
    return MakeScreenshot(DrawFilteredBackdrop(image, GetContentScale(),
                                               blur.get(), blurred, shown));
  };

  for (const DlSize& sigma :
       {DlSize(5, 5), DlSize(12, 12), DlSize(30, 30), DlSize(30, 0)}) {
    for (const DlRect& clip : {
             // In the middle.
             DlRect::MakeLTRB(203, 155, 803, 605),
             // At the edges.
             DlRect::MakeLTRB(0, 0, 1024, 200),
             DlRect::MakeLTRB(5, 3, 800, 600),
             DlRect::MakeLTRB(600, 400, 1024, 768),
             // The padding of the largest blur ends just before the edges.
             DlRect::MakeLTRB(199, 149, 977, 721),
         }) {
      std::unique_ptr<impeller::testing::Screenshot> expected =
          make_screenshot(kScreen, clip, sigma);
      std::unique_ptr<impeller::testing::Screenshot> actual =
          make_screenshot(clip, clip, sigma);
      if (!expected || !actual) {
        GTEST_SKIP() << "making screenshots not supported.";
      }
      // It's below 0.1 on Metal and OpenGL ES, mostly 0. SwiftShader rounds the
      // texture coordinates, which changes some pixels by one or two levels.
      EXPECT_LT(RMSE(expected.get(), actual.get()), 0.5)
          << "sigma: " << sigma << " clip: " << clip;
    }
  }
}

// Under a shader, only the part of the blur that is in the clip gets rendered,
// too. The shader still has to find it at the same place.
TEST_P(DlGoldenTest, BackdropBlurUnderShaderDoesNotDependOnClip) {
  absl::StatusOr<impeller::RuntimeStage::Map> stages =
      OpenAssetAsRuntimeStage("runtime_stage_filter_circle.frag.iplr");
  ASSERT_TRUE(stages.ok());
  sk_sp<DlRuntimeEffect> effect =
      DlRuntimeEffectImpeller::Make(stages.value()[GetRuntimeStageBackend()]);
  sk_sp<DlImage> image = CreateDlImageForFixture("boston.jpg");

  // The shader draws a circle in the middle of `shown`, and what is under it
  // everywhere else.
  auto make_screenshot = [&](const DlRect& filtered, const DlRect& shown,
                             const std::shared_ptr<DlImageFilter>& input) {
    struct FragUniforms {
      impeller::Vector2 size;
      impeller::Vector2 origin;
    } frag_uniforms = {.origin = shown.GetCenter() * GetContentScale()};
    auto uniform_data =
        std::make_shared<std::vector<uint8_t>>(sizeof(FragUniforms));
    memcpy(uniform_data->data(), &frag_uniforms, sizeof(FragUniforms));
    auto filter = DlImageFilter::MakeCompose(
        /*outer=*/DlImageFilter::MakeRuntimeEffect(effect, {nullptr},
                                                   uniform_data),
        /*inner=*/input);
    return MakeScreenshot(DrawFilteredBackdrop(image, GetContentScale(),
                                               filter.get(), filtered, shown));
  };

  struct Input {
    std::string_view description;
    std::shared_ptr<DlImageFilter> filter;
    double max_rmse;
  };
  std::vector<Input> inputs;
  // Swaps red and green.
  const float swap_matrix[20] = {
      0, 1, 0, 0, 0,  //
      1, 0, 0, 0, 0,  //
      0, 0, 1, 0, 0,  //
      0, 0, 0, 1, 0,  //
  };
  auto swap =
      DlImageFilter::MakeColorFilter(DlColorFilter::MakeMatrix(swap_matrix));
  for (DlScalar sigma : {5.0f, 30.0f}) {
    auto blur = DlImageFilter::MakeBlur(sigma, sigma, DlTileMode::kMirror);
    inputs.push_back({"blur", blur, 0.5});
    // With another filter, the whole blur is rendered. So nothing may change.
    inputs.push_back({"blur over a color filter",
                      DlImageFilter::MakeCompose(blur, swap), 0.05});
    inputs.push_back({"color filter over a blur",
                      DlImageFilter::MakeCompose(swap, blur), 0.05});
  }

  for (const Input& input : inputs) {
    for (const DlRect& clip : {
             DlRect::MakeLTRB(403, 255, 603, 405),
             DlRect::MakeLTRB(0, 0, 1024, 200),
             DlRect::MakeLTRB(600, 400, 1024, 768),
         }) {
      std::unique_ptr<impeller::testing::Screenshot> expected =
          make_screenshot(kScreen, clip, input.filter);
      std::unique_ptr<impeller::testing::Screenshot> actual =
          make_screenshot(clip, clip, input.filter);
      if (!expected || !actual) {
        GTEST_SKIP() << "making screenshots not supported.";
      }
      EXPECT_LT(RMSE(expected.get(), actual.get()), input.max_rmse)
          << input.description << " clip: " << clip;
    }
  }
}

TEST_P(DlGoldenTest, StrokedRRectFastBlur) {
  impeller::Point content_scale = GetContentScale();
  DlRect rect = DlRect::MakeXYWH(50, 50, 100, 100);
  DlRoundRect rrect = DlRoundRect::MakeRectRadius(rect, 10.0f);
  DlPaint fill = DlPaint().setColor(DlColor::kBlue());
  DlPaint stroke =
      DlPaint(fill).setDrawStyle(DlDrawStyle::kStroke).setStrokeWidth(10.0f);
  DlPaint blur = DlPaint(fill).setMaskFilter(
      DlBlurMaskFilter::Make(DlBlurStyle::kNormal, 5.0, true));
  DlPaint blur_stroke =
      DlPaint(blur).setDrawStyle(DlDrawStyle::kStroke).setStrokeWidth(10.0f);

  DisplayListBuilder builder;
  builder.DrawColor(DlColor(0xff111111), DlBlendMode::kSrc);
  builder.Scale(content_scale.x, content_scale.y);
  builder.DrawRoundRect(rrect, fill);
  builder.DrawRoundRect(rrect.Shift(150, 0), stroke);
  builder.DrawRoundRect(rrect.Shift(0, 150), blur);
  builder.DrawRoundRect(rrect.Shift(150, 150), blur_stroke);

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

// Top left and bottom right circles are expected to be comparable (not exactly
// equal).
// See also: https://github.com/flutter/flutter/issues/152778
TEST_P(DlGoldenTest, LargeDownscaleRrect) {
  impeller::Point content_scale = GetContentScale();
  auto draw = [&](DlCanvas* canvas, const std::vector<sk_sp<DlImage>>& images) {
    canvas->Scale(content_scale.x, content_scale.y);
    canvas->DrawColor(DlColor(0xff111111));
    {
      canvas->Save();
      canvas->Scale(0.25, 0.25);
      DlPaint paint;
      paint.setColor(DlColor::kYellow());
      paint.setMaskFilter(
          DlBlurMaskFilter::Make(DlBlurStyle::kNormal, /*sigma=*/1000));
      canvas->DrawCircle(DlPoint(0, 0), 1200, paint);
      canvas->Restore();
    }

    DlPaint paint;
    paint.setColor(DlColor::kYellow());
    paint.setMaskFilter(
        DlBlurMaskFilter::Make(DlBlurStyle::kNormal, /*sigma=*/250));
    canvas->DrawCircle(DlPoint(1024, 768), 300, paint);
  };

  DisplayListBuilder builder;
  draw(&builder, /*images=*/{});

  ASSERT_TRUE(OpenPlaygroundHere(builder.Build()));
}

}  // namespace testing
}  // namespace flutter
