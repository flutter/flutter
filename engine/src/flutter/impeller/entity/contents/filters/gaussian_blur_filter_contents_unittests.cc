// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/filters/color_filter_contents.h"
#include "impeller/entity/contents/filters/gaussian_blur_filter_contents.h"
#include "impeller/entity/contents/filters/inputs/filter_input.h"
#include "impeller/entity/contents/texture_contents.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/geometry/color.h"
#include "impeller/geometry/geometry_asserts.h"
#include "impeller/renderer/testing/mocks.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

#if FML_OS_MACOSX
#define IMPELLER_RAND arc4random
#else
#define IMPELLER_RAND rand
#endif

namespace impeller {
namespace testing {

namespace {

// Use newtonian method to give the closest answer to target where
// f(x) is less than the target. We do this because the value is `ceil`'d to
// grab fractional pixels.
absl::StatusOr<float> LowerBoundNewtonianMethod(
    const std::function<float(float)>& func,
    float target,
    float guess,
    float tolerance) {
  const double delta = 1e-6;
  double x = guess;
  double fx;
  static const int kMaxIterations = 1000;
  int count = 0;

  do {
    fx = func(x) - target;
    double derivative = (func(x + delta) - func(x)) / delta;
    x = x - fx / derivative;
    if (++count > kMaxIterations) {
      return absl::Status(absl::StatusCode::kDeadlineExceeded,
                          "Did not converge on answer.");
    }
  } while (std::abs(fx) > tolerance ||
           fx < 0.0);  // fx < 0.0 makes this lower bound.

  return x;
}

Scalar GetCoefficient(const Vector4& vec) {
  return vec.z;
}

Vector2 GetUVOffset(const Vector4& vec) {
  return vec.xy();
}

absl::StatusOr<Scalar> CalculateSigmaForBlurRadius(
    Scalar radius,
    const Matrix& effect_transform) {
  auto f = [effect_transform](Scalar x) -> Scalar {
    Vector2 scaled_sigma = (effect_transform.Basis() *
                            Vector2(GaussianBlurFilterContents::ScaleSigma(x),
                                    GaussianBlurFilterContents::ScaleSigma(x)))
                               .Abs();
    Vector2 blur_radius = Vector2(
        GaussianBlurFilterContents::CalculateBlurRadius(scaled_sigma.x),
        GaussianBlurFilterContents::CalculateBlurRadius(scaled_sigma.y));
    return std::max(blur_radius.x, blur_radius.y);
  };
  // The newtonian method is used here since inverting the function is
  // non-trivial because of conditional logic and would be fragile to changes.
  return LowerBoundNewtonianMethod(f, radius, 2.f, 0.001f);
}

/// A filter input that only keeps how much of it was asked for.
class RecordingFilterInput final : public FilterInput {
 public:
  RecordingFilterInput(const Rect& coverage, bool is_backdrop)
      : coverage_(coverage), is_backdrop_(is_backdrop) {}

  std::optional<Snapshot> GetSnapshot(std::string_view label,
                                      const ContentContext& renderer,
                                      const Entity& entity,
                                      std::optional<Rect> coverage_limit,
                                      int32_t mip_count) const override {
    coverage_limit_ = coverage_limit;
    return std::nullopt;
  }

  std::optional<Rect> GetCoverage(const Entity& entity) const override {
    return coverage_.TransformBounds(entity.GetTransform());
  }

  bool IsBackdrop() const override { return is_backdrop_; }

  const std::optional<Rect>& GetCoverageLimit() const {
    return coverage_limit_;
  }

 private:
  Rect coverage_;
  bool is_backdrop_;
  mutable std::optional<Rect> coverage_limit_;
};

}  // namespace

class GaussianBlurFilterContentsTest : public EntityPlayground {
 public:
  /// Create a texture that has been cleared to transparent black.
  std::shared_ptr<Texture> MakeTexture(ISize size) {
    std::shared_ptr<CommandBuffer> command_buffer =
        GetContentContext().GetContext()->CreateCommandBuffer();
    if (!command_buffer) {
      return nullptr;
    }

    auto render_target = GetContentContext().MakeSubpass(
        "Clear Subpass", size, command_buffer,
        [](const ContentContext&, RenderPass&) { return true; });

    if (!GetContentContext()
             .GetContext()
             ->GetCommandQueue()
             ->Submit(/*buffers=*/{command_buffer})
             .ok()) {
      return nullptr;
    }

    if (render_target.ok()) {
      return render_target.value().GetRenderTargetTexture();
    }
    return nullptr;
  }
};
INSTANTIATE_PLAYGROUND_SUITE(GaussianBlurFilterContentsTest);

TEST(GaussianBlurFilterContentsTest, Create) {
  GaussianBlurFilterContents contents(
      /*sigma_x=*/0.0, /*sigma_y=*/0.0, Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  EXPECT_EQ(contents.GetSigmaX(), 0.0);
  EXPECT_EQ(contents.GetSigmaY(), 0.0);
}

TEST(GaussianBlurFilterContentsTest, CoverageEmpty) {
  GaussianBlurFilterContents contents(
      /*sigma_x=*/0.0, /*sigma_y=*/0.0, Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  FilterInput::Vector inputs = {};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());
  ASSERT_FALSE(coverage.has_value());
}

TEST(GaussianBlurFilterContentsTest, CoverageSimple) {
  GaussianBlurFilterContents contents(
      /*sigma_x=*/0.0, /*sigma_y=*/0.0, Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  FilterInput::Vector inputs = {
      FilterInput::Make(Rect::MakeLTRB(10, 10, 110, 110))};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());

  ASSERT_EQ(coverage, Rect::MakeLTRB(10, 10, 110, 110));
}

TEST(GaussianBlurFilterContentsTest, CoverageWithSigma) {
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  GaussianBlurFilterContents contents(
      /*sigma_x=*/sigma_radius_1.value(),
      /*sigma_y=*/sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  FilterInput::Vector inputs = {
      FilterInput::Make(Rect::MakeLTRB(100, 100, 200, 200))};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());

  EXPECT_TRUE(coverage.has_value());
  if (coverage.has_value()) {
    EXPECT_RECT_NEAR(coverage.value(), Rect::MakeLTRB(99, 99, 201, 201));
  }
}

TEST_P(GaussianBlurFilterContentsTest, CoverageWithTexture) {
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  GaussianBlurFilterContents contents(
      /*sigma_X=*/sigma_radius_1.value(),
      /*sigma_y=*/sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  FilterInput::Vector inputs = {FilterInput::Make(texture)};
  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 100, 0}));
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());

  EXPECT_TRUE(coverage.has_value());
  if (coverage.has_value()) {
    EXPECT_RECT_NEAR(coverage.value(), Rect::MakeLTRB(99, 99, 201, 201));
  }
}

TEST_P(GaussianBlurFilterContentsTest, CoverageWithEffectTransform) {
  Matrix effect_transform = Matrix::MakeScale({2.0, 2.0, 1.0});
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, effect_transform);
  ASSERT_TRUE(sigma_radius_1.ok());
  GaussianBlurFilterContents contents(
      /*sigma_x=*/sigma_radius_1.value(),
      /*sigma_y=*/sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  FilterInput::Vector inputs = {FilterInput::Make(texture)};
  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 100, 0}));
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, effect_transform);
  EXPECT_TRUE(coverage.has_value());
  if (coverage.has_value()) {
    EXPECT_RECT_NEAR(coverage.value(),
                     Rect::MakeLTRB(100 - 1, 100 - 1, 200 + 1, 200 + 1));
  }
}

TEST(GaussianBlurFilterContentsTest, FilterSourceCoverage) {
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  std::optional<Rect> coverage = contents->GetFilterSourceCoverage(
      /*effect_transform=*/Matrix::MakeScale({2.0, 2.0, 1.0}),
      /*output_limit=*/Rect::MakeLTRB(100, 100, 200, 200));
  EXPECT_TRUE(coverage.has_value());
  if (coverage.has_value()) {
    EXPECT_RECT_NEAR(coverage.value(),
                     Rect::MakeLTRB(100 - 2, 100 - 2, 200 + 2, 200 + 2));
  }
}

TEST(GaussianBlurFilterContentsTest, FilterSourceCoverageNegativeScale) {
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);

  // Negative scale should still result in an expanded coverage rect.
  std::optional<Rect> coverage = contents->GetFilterSourceCoverage(
      /*effect_transform=*/Matrix::MakeScale({-2.0, 2.0, 1.0}),
      /*output_limit=*/Rect::MakeLTRB(100, 100, 200, 200));
  ASSERT_TRUE(coverage.has_value());
  if (coverage.has_value()) {
    EXPECT_RECT_NEAR(coverage.value(),
                     Rect::MakeLTRB(100 - 2, 100 - 2, 200 + 2, 200 + 2));
  }
}

TEST(GaussianBlurFilterContentsTest, CalculateSigmaValues) {
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(1.0f), 1);
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(2.0f), 1);
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(3.0f), 1);
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(4.0f), 1);
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(16.0f), 0.25);
  // Hang on to 1/8 as long as possible.
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(95.0f), 0.125);
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(96.0f), 0.0625);
  // Downsample clamped to 1/16th.
  EXPECT_EQ(GaussianBlurFilterContents::CalculateScale(1024.0f), 0.0625);
}

TEST_P(GaussianBlurFilterContentsTest, RenderCoverageMatchesGetCoverage) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture)});
  ContentContext& renderer = GetContentContext();

  Entity entity;
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(contents_coverage.value(),
                           Rect::MakeLTRB(-1, -1, 101, 101)));
      EXPECT_TRUE(
          RectNear(result_coverage.value(), Rect::MakeLTRB(-1, -1, 101, 101)));
    }
  }
}

TEST_P(GaussianBlurFilterContentsTest,
       RenderCoverageMatchesGetCoverageTranslate) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  ASSERT_TRUE(sigma_radius_1.ok());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture)});
  ContentContext& renderer = GetContentContext();

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});

  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(contents_coverage.value(),
                           Rect::MakeLTRB(99, 199, 201, 301)));
      EXPECT_TRUE(
          RectNear(result_coverage.value(), Rect::MakeLTRB(99, 199, 201, 301)));
    }
  }
}

TEST_P(GaussianBlurFilterContentsTest,
       RenderCoverageMatchesGetCoverageRotated) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 300));
  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture)});
  ContentContext& renderer = GetContentContext();

  Entity entity;
  // Rotate around the top left corner, then push it over to (100, 100).
  entity.SetTransform(Matrix::MakeTranslation({400, 100, 0}) *
                      Matrix::MakeRotationZ(Degrees(90.0)));
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(contents_coverage.value(),
                           Rect::MakeLTRB(99, 99, 401, 501)));
      EXPECT_TRUE(
          RectNear(result_coverage.value(), Rect::MakeLTRB(99, 99, 401, 501)));
    }
  }
}

// The blur of an app bar must not blur the rest of the screen as well.
TEST_P(GaussianBlurFilterContentsTest, RendersOnlyWhatIsNeededAtTheEdge) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 800));

  // This blur averages blocks of 8x8 pixels and reads 6 of them in every
  // direction. Scaling the result up reads one more.
  const std::vector<std::pair<Rect, Rect>> hints_and_rendered = {
      {Rect::MakeLTRB(0, 0, 400, 100), Rect::MakeLTRB(-56, -56, 456, 160)},
      {Rect::MakeLTRB(0, 700, 400, 800), Rect::MakeLTRB(-56, 640, 456, 856)},
      {Rect::MakeLTRB(3, 5, 100, 100), Rect::MakeLTRB(-56, -56, 160, 160)},
  };
  for (const auto& [hint, rendered] : hints_and_rendered) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/30.0, Entity::TileMode::kMirror,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({FilterInput::Make(texture)});

    std::optional<Entity> result =
        contents.GetEntity(GetContentContext(), Entity(), hint);

    ASSERT_TRUE(result.has_value());
    std::optional<Rect> coverage = result->GetCoverage();
    ASSERT_TRUE(coverage.has_value());
    EXPECT_RECT_NEAR(coverage.value(), rendered);
  }
}

// A backdrop filter is rendered relative to its own origin. The blocks that get
// averaged still have to start at the origin of the backdrop, otherwise the
// blur would shimmer when the filter moves.
TEST_P(GaussianBlurFilterContentsTest, AveragesTheSameBlocksWhereverItIs) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 800));

  for (Scalar offset : {0.0f, 100.0f, 101.0f, 107.0f, 300.0f}) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/30.0, Entity::TileMode::kMirror,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({FilterInput::Make(texture)});
    Entity entity;
    entity.SetTransform(Matrix::MakeTranslation({-offset, -offset}));

    std::optional<Entity> result =
        contents.GetEntity(GetContentContext(), entity,
                           /*coverage_hint=*/Rect::MakeLTRB(0, 0, 100, 100));

    ASSERT_TRUE(result.has_value());
    std::optional<Rect> coverage = result->GetCoverage();
    ASSERT_TRUE(coverage.has_value());
    EXPECT_EQ(std::fmod(coverage->GetLeft() + offset, 8.0f), 0.0f) << offset;
    EXPECT_EQ(std::fmod(coverage->GetTop() + offset, 8.0f), 0.0f) << offset;
    EXPECT_LE(coverage->GetHeight(), 100 + 2 * 56 + 2 * 8) << offset;
  }
}

// Without a blur along an axis there is no padding, so nothing may be added at
// the edges. But the blur still averages blocks of pixels along that axis.
TEST_P(GaussianBlurFilterContentsTest, DirectionalBlurEndsAtTheEdge) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 795));

  const std::vector<std::pair<Rect, Rect>> hints_and_rendered = {
      {Rect::MakeLTRB(100, 160, 300, 300), Rect::MakeLTRB(40, 152, 360, 312)},
      {Rect::MakeLTRB(0, 0, 400, 100), Rect::MakeLTRB(-56, 0, 456, 112)},
      // The last block would only be a part of one, so this uses all of it.
      {Rect::MakeLTRB(0, 700, 400, 795), Rect::MakeLTRB(-48, 0, 448, 795)},
  };
  for (const auto& [hint, rendered] : hints_and_rendered) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/0.0, Entity::TileMode::kDecal,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({FilterInput::Make(texture)});

    std::optional<Entity> result =
        contents.GetEntity(GetContentContext(), Entity(), hint);

    ASSERT_TRUE(result.has_value());
    std::optional<Rect> coverage = result->GetCoverage();
    ASSERT_TRUE(coverage.has_value());
    EXPECT_RECT_NEAR(coverage.value(), rendered);
  }
}

// The size has to be exact, wherever the backdrop starts. Otherwise the blocks
// that get averaged would be something else than 8x8 pixels.
TEST_P(GaussianBlurFilterContentsTest, KeepsItsSizeAtFractionalOffsets) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(1170, 100));

  for (Scalar offset : {0.1f, 1166.4f, 2000.7f}) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/30.0, Entity::TileMode::kMirror,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({FilterInput::Make(texture)});
    Entity entity;
    entity.SetTransform(Matrix::MakeTranslation({offset, 0}));

    std::optional<Entity> result = contents.GetEntity(
        GetContentContext(), entity,
        /*coverage_hint=*/Rect::MakeXYWH(offset, 0, 1170, 100));

    ASSERT_TRUE(result.has_value());
    std::optional<Rect> coverage = result->GetCoverage();
    ASSERT_TRUE(coverage.has_value());
    EXPECT_NEAR(coverage->GetWidth(), 1288, 0.01f) << offset;
    EXPECT_NEAR(coverage->GetHeight(), 216, 0.01f) << offset;
  }
}

// The whole snapshot of a scaled image is blurred in the pixels of its texture.
// The blur would become stronger if only a part of it was used at the edge.
TEST_P(GaussianBlurFilterContentsTest, UsesAllOfAScaledInputAtTheEdge) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 800));
  auto get_rendered = [&](const Rect& hint) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/30.0, Entity::TileMode::kMirror,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({FilterInput::Make(texture)});
    Entity entity;
    entity.SetTransform(Matrix::MakeScale({2, 2, 1}));
    std::optional<Entity> result =
        contents.GetEntity(GetContentContext(), entity, hint);
    return result.has_value() ? result->GetCoverage() : std::nullopt;
  };

  std::optional<Rect> at_the_edge = get_rendered(Rect::MakeWH(800, 200));
  ASSERT_TRUE(at_the_edge.has_value());
  EXPECT_TRUE(at_the_edge->Contains(Rect::MakeWH(800, 1600)));

  std::optional<Rect> in_the_middle =
      get_rendered(Rect::MakeLTRB(300, 700, 500, 900));
  ASSERT_TRUE(in_the_middle.has_value());
  EXPECT_LT(in_the_middle->GetHeight(), 600);
}

// With another filter under it, a blur has to render the same part of the
// backdrop as without one. The blocks that it averages would start somewhere
// else otherwise, and it would shimmer when it moves.
TEST_P(GaussianBlurFilterContentsTest, RendersTheSameRegionOverAnotherFilter) {
  constexpr ColorMatrix kSwapRedAndGreen = {
      0, 1, 0, 0, 0,  //
      1, 0, 0, 0, 0,  //
      0, 0, 1, 0, 0,  //
      0, 0, 0, 1, 0,  //
  };
  std::shared_ptr<Texture> texture = MakeTexture(ISize(400, 800));

  auto get_rendered = [&](const FilterInput::Ref& input, const Point& position,
                          const Rect& hint) {
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, /*sigma_y=*/30.0, Entity::TileMode::kMirror,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({input});
    Entity entity;
    entity.SetTransform(Matrix::MakeTranslation(-position));
    std::optional<Entity> result =
        contents.GetEntity(GetContentContext(), entity, hint);
    return result.has_value() ? result->GetCoverage() : std::nullopt;
  };

  const std::vector<std::pair<Point, Size>> filters = {
      // In the middle.
      {Point(100, 300), Size(200, 100)},
      {Point(101, 303), Size(200, 100)},
      // At the edges.
      {Point(0, 0), Size(400, 100)},
      {Point(3, 700), Size(397, 100)},
      {Point(0, 0), Size(400, 800)},
  };
  for (const auto& [position, size] : filters) {
    std::optional<Rect> expected = get_rendered(FilterInput::Make(texture),
                                                position, Rect::MakeSize(size));
    std::shared_ptr<FilterContents> color_filter =
        ColorFilterContents::MakeColorMatrix(FilterInput::Make(texture),
                                             kSwapRedAndGreen);
    std::optional<Rect> actual = get_rendered(FilterInput::Make(color_filter),
                                              position, Rect::MakeSize(size));

    ASSERT_TRUE(expected.has_value());
    ASSERT_TRUE(actual.has_value());
    EXPECT_RECT_NEAR(actual.value(), expected.value());
  }
}

// If the input is another filter, it only has to render what the blur asks for.
TEST_P(GaussianBlurFilterContentsTest, LimitsItsInput) {
  auto get_limit = [&](const Rect& input_coverage, const Rect& hint,
                       Entity::TileMode tile_mode, bool is_backdrop = true,
                       Scalar sigma_y = 30.0) {
    auto input =
        std::make_shared<RecordingFilterInput>(input_coverage, is_backdrop);
    GaussianBlurFilterContents contents(
        /*sigma_x=*/30.0, sigma_y, tile_mode,
        /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
        /*mask_geometry=*/nullptr);
    contents.SetInputs({input});
    contents.GetEntity(GetContentContext(), Entity(), hint);
    return input->GetCoverageLimit().value_or(Rect());
  };
  const Rect screen = Rect::MakeWH(400, 795);
  const Rect in_the_middle = Rect::MakeLTRB(200, 300, 300, 400);
  const Rect at_the_bottom = Rect::MakeLTRB(0, 700, 400, 795);

  // This blur averages blocks of 8x8 pixels and reads 6 of them in every
  // direction. Scaling the result up reads one more.
  for (Entity::TileMode tile_mode :
       {Entity::TileMode::kClamp, Entity::TileMode::kRepeat,
        Entity::TileMode::kMirror, Entity::TileMode::kDecal}) {
    EXPECT_RECT_NEAR(get_limit(screen, in_the_middle, tile_mode),
                     Rect::MakeLTRB(144, 240, 360, 456));
  }

  // Some filters, for example a color matrix, add a transparent border around
  // their result. It must not get into the blur, unless that is what is past
  // the edge anyway.
  EXPECT_RECT_NEAR(get_limit(screen, at_the_bottom, Entity::TileMode::kClamp),
                   Rect::MakeLTRB(0, 640, 400, 795));
  EXPECT_RECT_NEAR(get_limit(screen, at_the_bottom, Entity::TileMode::kMirror),
                   Rect::MakeLTRB(0, 640, 400, 795));
  EXPECT_RECT_NEAR(get_limit(screen, at_the_bottom, Entity::TileMode::kDecal),
                   Rect::MakeLTRB(-56, 640, 456, 856));
  // The top of the input is past the bottom.
  EXPECT_RECT_NEAR(get_limit(screen, at_the_bottom, Entity::TileMode::kRepeat),
                   screen);

  // Without a blur in this direction, only one more block is read.
  EXPECT_RECT_NEAR(get_limit(screen, at_the_bottom, Entity::TileMode::kClamp,
                             /*is_backdrop=*/true, /*sigma_y=*/0),
                   Rect::MakeLTRB(0, 688, 400, 795));

  // A matrix filter can make the backdrop smaller than the screen. Layers and
  // draw calls keep their border, so their edges stay soft. That must not
  // depend on whether they are exactly as large as the screen.
  for (const Rect& input :
       {screen, Rect::MakeLTRB(1, 0, 400, 795), Rect::MakeLTRB(4, 4, 396, 791),
        Rect::MakeLTRB(100, 100, 200, 200)}) {
    EXPECT_TRUE(input.Contains(get_limit(
        input, screen, Entity::TileMode::kClamp, /*is_backdrop=*/true)));
    EXPECT_TRUE(get_limit(input, screen, Entity::TileMode::kClamp,
                          /*is_backdrop=*/false)
                    .Contains(input.Expand(1)));
  }

  // A huge path begins too far away to count the blocks from there, so this is
  // only the hint with the padding.
  EXPECT_RECT_NEAR(get_limit(Rect::MakeLTRB(-1e8, -1e8, 1e8, 1e8), screen,
                             Entity::TileMode::kDecal),
                   Rect::MakeLTRB(-46, -46, 446, 841));
}

TEST_P(GaussianBlurFilterContentsTest, CalculateUVsSimple) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  auto filter_input = FilterInput::Make(texture);
  Entity entity;
  Quad uvs = GaussianBlurFilterContents::CalculateUVs(
      filter_input, entity, Rect::MakeSize(ISize(100, 100)), ISize(100, 100));
  std::optional<Rect> uvs_bounds = Rect::MakePointBounds(uvs);
  EXPECT_TRUE(uvs_bounds.has_value());
  if (uvs_bounds.has_value()) {
    EXPECT_TRUE(RectNear(uvs_bounds.value(), Rect::MakeXYWH(0, 0, 1, 1)));
  }
}

TEST_P(GaussianBlurFilterContentsTest, TextureContentsWithDestinationRect) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  auto texture_contents = std::make_shared<TextureContents>();
  texture_contents->SetSourceRect(Rect::MakeSize(texture->GetSize()));
  texture_contents->SetTexture(texture);
  texture_contents->SetDestinationRect(Rect::MakeXYWH(
      50, 40, texture->GetSize().width, texture->GetSize().height));

  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture_contents)});
  ContentContext& renderer = GetContentContext();

  Entity entity;
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(result_coverage.value(), contents_coverage.value()));
      EXPECT_TRUE(RectNear(result_coverage.value(),
                           Rect::MakeLTRB(49.f, 39.f, 151.f, 141.f)));
    }
  }
}

TEST_P(GaussianBlurFilterContentsTest,
       TextureContentsWithDestinationRectScaled) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  auto texture_contents = std::make_shared<TextureContents>();
  texture_contents->SetSourceRect(Rect::MakeSize(texture->GetSize()));
  texture_contents->SetTexture(texture);
  texture_contents->SetDestinationRect(Rect::MakeXYWH(
      50, 40, texture->GetSize().width, texture->GetSize().height));

  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, Matrix());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture_contents)});
  ContentContext& renderer = GetContentContext();

  Entity entity;
  entity.SetTransform(Matrix::MakeScale({2.0, 2.0, 1.0}));
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(result_coverage.value(), contents_coverage.value()));
      // Scaling a blurred entity doesn't seem to scale the blur radius linearly
      // when comparing results with rrect_blur. That's why this is not
      // Rect::MakeXYWH(98.f, 78.f, 204.0f, 204.f).
      EXPECT_TRUE(RectNear(contents_coverage.value(),
                           Rect::MakeXYWH(94.f, 74.f, 212.0f, 212.f)));
    }
  }
}

TEST_P(GaussianBlurFilterContentsTest, TextureContentsWithEffectTransform) {
  Matrix effect_transform = Matrix::MakeScale({2.0, 2.0, 1.0});
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  auto texture_contents = std::make_shared<TextureContents>();
  texture_contents->SetSourceRect(Rect::MakeSize(texture->GetSize()));
  texture_contents->SetTexture(texture);
  texture_contents->SetDestinationRect(Rect::MakeXYWH(
      50, 40, texture->GetSize().width, texture->GetSize().height));

  absl::StatusOr<Scalar> sigma_radius_1 =
      CalculateSigmaForBlurRadius(1.0, effect_transform);
  ASSERT_TRUE(sigma_radius_1.ok());
  auto contents = std::make_unique<GaussianBlurFilterContents>(
      sigma_radius_1.value(), sigma_radius_1.value(), Entity::TileMode::kDecal,
      /*bounds=*/std::nullopt, FilterContents::BlurStyle::kNormal,
      /*mask_geometry=*/nullptr);
  contents->SetInputs({FilterInput::Make(texture_contents)});
  contents->SetEffectTransform(effect_transform);
  ContentContext& renderer = GetContentContext();

  Entity entity;
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(result_coverage.value(), contents_coverage.value()));
      EXPECT_TRUE(RectNear(contents_coverage.value(),
                           Rect::MakeXYWH(49.f, 39.f, 102.f, 102.f)));
    }
  }
}

TEST(GaussianBlurFilterContentsTest, CalculateSigmaForBlurRadius) {
  Scalar sigma = 1.0;
  Scalar radius = GaussianBlurFilterContents::CalculateBlurRadius(
      GaussianBlurFilterContents::ScaleSigma(sigma));
  absl::StatusOr<Scalar> derived_sigma =
      CalculateSigmaForBlurRadius(radius, Matrix());
  ASSERT_TRUE(derived_sigma.ok());
  EXPECT_NEAR(sigma, derived_sigma.value(), 0.01f);
}

TEST(GaussianBlurFilterContentsTest, Coefficients) {
  BlurParameters parameters = {.blur_uv_offset = Point(1, 0),
                               .blur_sigma = 1,
                               .blur_radius = 5,
                               .step_size = 1};
  KernelSamples samples = GenerateBlurInfo(parameters);
  EXPECT_EQ(samples.sample_count, 11);

  // Coefficients should add up to 1.
  Scalar tally = 0;
  for (int i = 0; i < samples.sample_count; ++i) {
    tally += samples.samples[i].coefficient;
  }
  EXPECT_FLOAT_EQ(tally, 1.0f);

  // Verify the shape of the curve.
  for (int i = 0; i < 4; ++i) {
    EXPECT_FLOAT_EQ(samples.samples[i].coefficient,
                    samples.samples[10 - i].coefficient);
    EXPECT_TRUE(samples.samples[i + 1].coefficient >
                samples.samples[i].coefficient);
  }
}

TEST(GaussianBlurFilterContentsTest, LerpHackKernelSamplesSimple) {
  KernelSamples kernel_samples = {
      .sample_count = 5,
      .samples =
          {
              {
                  .uv_offset = Vector2(-2, 0),
                  .coefficient = 0.1f,
              },
              {
                  .uv_offset = Vector2(-1, 0),
                  .coefficient = 0.2f,
              },
              {
                  .uv_offset = Vector2(0, 0),
                  .coefficient = 0.4f,
              },
              {
                  .uv_offset = Vector2(1, 0),
                  .coefficient = 0.2f,
              },
              {
                  .uv_offset = Vector2(2, 0),
                  .coefficient = 0.1f,
              },
          },
  };

  LerpHackResult blur_info = LerpHackKernelSamples(kernel_samples);
  EXPECT_EQ(blur_info.sample_count, 3);

  KernelSample* samples = kernel_samples.samples;

  //////////////////////////////////////////////////////////////////////////////
  // Check output kernel.

  EXPECT_POINT_NEAR(GetUVOffset(blur_info.kernel_samples.sample_data[0]),
                    Point(-1.3333333, 0));
  EXPECT_FLOAT_EQ(GetCoefficient(blur_info.kernel_samples.sample_data[0]), 0.3);

  EXPECT_POINT_NEAR(GetUVOffset(blur_info.kernel_samples.sample_data[1]),
                    Point(0, 0));
  EXPECT_FLOAT_EQ(GetCoefficient(blur_info.kernel_samples.sample_data[1]), 0.4);

  EXPECT_POINT_NEAR(GetUVOffset(blur_info.kernel_samples.sample_data[2]),
                    Point(1.333333, 0));
  EXPECT_FLOAT_EQ(GetCoefficient(blur_info.kernel_samples.sample_data[2]), 0.3);

  //////////////////////////////////////////////////////////////////////////////
  // Check output of fast kernel versus original kernel.

  Scalar data[5] = {0.25, 0.5, 0.5, 1.0, 0.2};
  Scalar original_output =
      samples[0].coefficient * data[0] + samples[1].coefficient * data[1] +
      samples[2].coefficient * data[2] + samples[3].coefficient * data[3] +
      samples[4].coefficient * data[4];

  auto lerp = [](const Point& point, Scalar left, Scalar right) {
    Scalar int_part;
    Scalar fract = fabsf(modf(point.x, &int_part));
    if (point.x < 0) {
      return left * fract + right * (1.0 - fract);
    } else {
      return left * (1.0 - fract) + right * fract;
    }
  };
  Scalar fast_output =
      /*1st*/ lerp(GetUVOffset(blur_info.kernel_samples.sample_data[0]),
                   data[0], data[1]) *
          GetCoefficient(blur_info.kernel_samples.sample_data[0]) +
      /*2nd*/ data[2] *
          GetCoefficient(blur_info.kernel_samples.sample_data[1]) +
      /*3rd*/
      lerp(GetUVOffset(blur_info.kernel_samples.sample_data[2]), data[3],
           data[4]) *
          GetCoefficient(blur_info.kernel_samples.sample_data[2]);

  EXPECT_NEAR(original_output, fast_output, 0.01);
}

TEST(GaussianBlurFilterContentsTest, LerpHackKernelSamplesComplex) {
  Scalar sigma = 10.0f;
  int32_t blur_radius = static_cast<int32_t>(
      std::ceil(GaussianBlurFilterContents::CalculateBlurRadius(sigma)));
  BlurParameters parameters = {.blur_uv_offset = Point(1, 0),
                               .blur_sigma = sigma,
                               .blur_radius = blur_radius,
                               .step_size = 1};
  KernelSamples kernel_samples = GenerateBlurInfo(parameters);
  EXPECT_EQ(kernel_samples.sample_count, 33);
  LerpHackResult fast_kernel_samples = LerpHackKernelSamples(kernel_samples);
  EXPECT_EQ(fast_kernel_samples.sample_count, 17);
  float data[33];
  srand(0);
  for (int i = 0; i < 33; i++) {
    data[i] = 255.0 * static_cast<double>(IMPELLER_RAND()) / RAND_MAX;
  }

  auto sampler = [data](Point point) -> Scalar {
    FML_CHECK(point.y == 0.0f);
    FML_CHECK(point.x >= -16);
    FML_CHECK(point.x <= 16);
    Scalar fint_part;
    Scalar fract = fabsf(modf(point.x, &fint_part));
    if (fract == 0) {
      int32_t int_part = static_cast<int32_t>(fint_part) + 16;
      return data[int_part];
    } else {
      int32_t left = static_cast<int32_t>(floor(point.x)) + 16;
      int32_t right = static_cast<int32_t>(ceil(point.x)) + 16;
      if (point.x < 0) {
        return fract * data[left] + (1.0 - fract) * data[right];
      } else {
        return (1.0 - fract) * data[left] + fract * data[right];
      }
    }
  };

  Scalar output = 0.0;
  for (int i = 0; i < kernel_samples.sample_count; ++i) {
    auto sample = kernel_samples.samples[i];
    output += sample.coefficient * sampler(sample.uv_offset);
  }

  Scalar fast_output = 0.0;
  for (int i = 0; i < fast_kernel_samples.sample_count; i++) {
    fast_output +=
        GetCoefficient(fast_kernel_samples.kernel_samples.sample_data[i]) *
        sampler(GetUVOffset(fast_kernel_samples.kernel_samples.sample_data[i]));
  }

  EXPECT_NEAR(output, fast_output, 0.1);
}

TEST(GaussianBlurFilterContentsTest, ChopHugeBlurs) {
  Scalar sigma = 30.5f;
  int32_t blur_radius = static_cast<int32_t>(
      std::ceil(GaussianBlurFilterContents::CalculateBlurRadius(sigma)));
  BlurParameters parameters = {.blur_uv_offset = Point(1, 0),
                               .blur_sigma = sigma,
                               .blur_radius = blur_radius,
                               .step_size = 1};
  KernelSamples kernel_samples = GenerateBlurInfo(parameters);
  LerpHackResult frag_kernel_samples = LerpHackKernelSamples(kernel_samples);
  EXPECT_TRUE(frag_kernel_samples.sample_count <= kGaussianBlurMaxKernelSize);
}

}  // namespace testing
}  // namespace impeller
