// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/display_list/dl_golden_unittests.h"

#include "flutter/display_list/dl_builder.h"
#include "flutter/display_list/effects/dl_color_filter.h"
#include "flutter/display_list/effects/dl_image_filter.h"
#include "flutter/display_list/effects/dl_mask_filter.h"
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

// The blur of a backdrop must look like a part of the blurred screen wherever
// its clip is, no matter if the clip touches the edges of the screen or not.
TEST_P(DlGoldenTest, BackdropBlurDoesNotDependOnClip) {
  impeller::Point content_scale = GetContentScale();
  sk_sp<DlImage> image = CreateDlImageForFixture("boston.jpg");
  const DlRect screen = DlRect::MakeLTRB(0, 0, 1024, 768);

  // Blurs the backdrop in `blurred`, and only shows what is in `shown`.
  auto make_screenshot = [&](const DlRect& blurred, const DlRect& shown,
                             const DlSize& sigma) {
    DisplayListBuilder builder;
    builder.Scale(content_scale.x, content_scale.y);
    builder.DrawImageRect(image, screen, DlImageSampling::kLinear);
    // Vertical edges, to notice when the backdrop gets displaced.
    for (int i = 0; i < 11; i++) {
      builder.DrawRect(DlRect::MakeXYWH(i * 100, 0, 30, screen.GetHeight()),
                       DlPaint(DlColor::kWhite()));
    }

    builder.Save();
    builder.ClipRect(blurred);
    auto blur =
        DlImageFilter::MakeBlur(sigma.width, sigma.height, DlTileMode::kMirror);
    builder.SaveLayer(std::nullopt, /*paint=*/nullptr, blur.get());
    builder.Restore();
    builder.Restore();

    builder.ClipRect(shown, DlClipOp::kDifference);
    builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);
    return MakeScreenshot(builder.Build());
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
          make_screenshot(screen, clip, sigma);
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

// A blur over a color filter must look like the blur of a backdrop that already
// has these colors, wherever its clip is.
TEST_P(DlGoldenTest, BackdropBlurOverColorFilterLooksLikeBlur) {
  impeller::Point content_scale = GetContentScale();
  sk_sp<DlImage> image = CreateDlImageForFixture("boston.jpg");
  const DlRect screen = DlRect::MakeLTRB(0, 0, 1024, 768);
  const float swap_red_and_blue[20] = {
      0, 0, 1, 0, 0,  //
      0, 1, 0, 0, 0,  //
      1, 0, 0, 0, 0,  //
      0, 0, 0, 1, 0,  //
  };
  std::shared_ptr<const DlColorFilter> swap =
      DlColorFilter::MakeMatrix(swap_red_and_blue);

  auto make_screenshot = [&](const DlRect& clip,
                             const std::shared_ptr<DlImageFilter>& blur,
                             bool is_swapped_by_backdrop_filter) {
    DlPaint paint;
    std::shared_ptr<DlImageFilter> backdrop_filter = blur;
    if (is_swapped_by_backdrop_filter) {
      backdrop_filter = DlImageFilter::MakeCompose(
          /*outer=*/blur, /*inner=*/DlImageFilter::MakeColorFilter(swap));
    } else {
      paint.setColorFilter(swap);
    }

    DisplayListBuilder builder;
    builder.Scale(content_scale.x, content_scale.y);
    builder.DrawImageRect(image, screen, DlImageSampling::kLinear, &paint);
    // Sharp edges, to notice when the backdrop shines through.
    for (int i = 0; i < 11; i++) {
      builder.DrawRect(DlRect::MakeXYWH(i * 100, 0, 30, screen.GetHeight()),
                       DlPaint(DlColor::kWhite()));
    }

    builder.Save();
    builder.ClipRect(clip);
    builder.SaveLayer(std::nullopt, /*paint=*/nullptr, backdrop_filter.get());
    builder.Restore();
    builder.Restore();

    builder.ClipRect(clip, DlClipOp::kDifference);
    builder.DrawColor(DlColor::kBlack(), DlBlendMode::kSrc);
    return MakeScreenshot(builder.Build());
  };

  for (DlTileMode tile_mode :
       {DlTileMode::kClamp, DlTileMode::kRepeat, DlTileMode::kMirror}) {
    for (DlScalar sigma : {5.0f, 30.0f}) {
      for (const DlRect& clip : {
               // In the middle, one pixel further, and at the edges.
               DlRect::MakeLTRB(400, 250, 700, 400),
               DlRect::MakeLTRB(400.5, 250.5, 700.5, 400.5),
               DlRect::MakeLTRB(0, 0, 1024, 100),
               DlRect::MakeLTRB(8, 500, 1016, 760),
           }) {
        auto blur = DlImageFilter::MakeBlur(sigma, sigma, tile_mode);
        std::unique_ptr<impeller::testing::Screenshot> expected =
            make_screenshot(clip, blur,
                            /*is_swapped_by_backdrop_filter=*/false);
        std::unique_ptr<impeller::testing::Screenshot> actual =
            make_screenshot(clip, blur, /*is_swapped_by_backdrop_filter=*/true);
        if (!expected || !actual) {
          GTEST_SKIP() << "making screenshots not supported.";
        }
        // It's below 0.1 on Metal and OpenGL ES. SwiftShader rounds the texture
        // coordinates, which changes some pixels by one or two levels.
        EXPECT_LT(RMSE(expected.get(), actual.get()), 0.5)
            << "tile mode: " << static_cast<int>(tile_mode)
            << " sigma: " << sigma << " clip: " << clip;
      }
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
