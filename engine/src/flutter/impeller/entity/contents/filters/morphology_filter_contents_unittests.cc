// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/filters/filter_contents.h"
#include "impeller/entity/contents/solid_color_contents.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/entity/geometry/cover_geometry.h"
#include "impeller/geometry/geometry_asserts.h"

namespace impeller {
namespace testing {

class MorphologyFilterContentsTest : public EntityPlayground {
 public:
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

INSTANTIATE_PLAYGROUND_SUITE(MorphologyFilterContentsTest);

TEST(MorphologyFilterContentsTest, DilateSourceCoverage) {
  auto contents = FilterContents::MakeMorphology(
      FilterInput::Make(Rect()), Radius{10}, Radius{20},
      FilterContents::MorphType::kDilate);

  EXPECT_EQ(contents->GetSourceCoverage({}, Rect::MakeLTRB(20, 30, 120, 130)),
            Rect::MakeLTRB(10, 10, 130, 150));
}

TEST(MorphologyFilterContentsTest, DilateSourceCoverageWithEffectTransform) {
  auto contents = FilterContents::MakeMorphology(
      FilterInput::Make(Rect()), Radius{10}, Radius{20},
      FilterContents::MorphType::kDilate);
  Matrix transform =
      Matrix::MakeTranslation({100, -200, 0}) * Matrix::MakeScale({-2, 3, 1});
  contents->SetEffectTransform(transform);

  EXPECT_EQ(
      contents->GetSourceCoverage(transform, Rect::MakeLTRB(20, 30, 120, 130)),
      Rect::MakeLTRB(0, -30, 140, 190));
}

TEST(MorphologyFilterContentsTest, ErodeSourceCoverage) {
  auto contents = FilterContents::MakeMorphology(
      FilterInput::Make(Rect()), Radius{10}, Radius{20},
      FilterContents::MorphType::kErode);

  EXPECT_EQ(contents->GetSourceCoverage({}, Rect::MakeLTRB(20, 30, 120, 130)),
            Rect::MakeLTRB(10, 10, 130, 150));
}

TEST_P(MorphologyFilterContentsTest, RenderCoverageMatchesGetCoverage) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  ASSERT_NE(texture, nullptr);
  auto contents = FilterContents::MakeDirectionalMorphology(
      FilterInput::Make(texture), Radius{2.0}, Vector2(1, 0),
      FilterContents::MorphType::kDilate);

  Entity entity;
  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});

  ASSERT_TRUE(result.has_value());
  if (result.has_value()) {
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    std::optional<Rect> contents_coverage = contents->GetCoverage(entity);
    Rect expected = Rect::MakeLTRB(-2, 0, 102, 100);
    ASSERT_TRUE(result_coverage.has_value());
    ASSERT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(result_coverage.value(), expected));
      EXPECT_TRUE(RectNear(contents_coverage.value(), expected));
    }
  }
}

TEST_P(MorphologyFilterContentsTest,
       RenderDilateWithFractionalCoverageIsSymmetric) {
  // Non-integer scale and radius produce a fractional pixel expansion
  // 1.5 * 2.625 = 3.9375, exercising the render target ceiling logic.
  Scalar radius = 1.5;
  Scalar scale = 2.625;

  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  ASSERT_NE(texture, nullptr);
  auto contents = FilterContents::MakeDirectionalMorphology(
      FilterInput::Make(texture), Radius{radius}, Vector2(1, 0),
      FilterContents::MorphType::kDilate);
  contents->SetEffectTransform(Matrix::MakeScale(Vector2(scale, scale)));

  Entity entity;
  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});

  ASSERT_TRUE(result.has_value());
  if (result.has_value()) {
    std::optional<Rect> result_coverage = result->GetCoverage();
    ASSERT_TRUE(result_coverage.has_value());
    if (result_coverage.has_value()) {
      Scalar expected_expansion = radius * scale;
      EXPECT_TRUE(result_coverage->Contains(Rect::MakeLTRB(
          -expected_expansion, 0, 100 + expected_expansion, 100)));
      Scalar left_expansion = 0 - result_coverage->GetLeft();
      Scalar right_expansion = result_coverage->GetRight() - 100;
      EXPECT_NEAR(left_expansion, right_expansion, 0.5);
    }
  }
}

TEST_P(MorphologyFilterContentsTest,
       RenderDilateYWithFractionalCoverageIsSymmetric) {
  // Non-integer scale and radius produce a fractional pixel expansion
  // 1.5 * 2.625 = 3.9375, exercising the render target ceiling logic.
  Scalar radius = 1.5;
  Scalar scale = 2.625;

  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  ASSERT_NE(texture, nullptr);
  auto contents = FilterContents::MakeDirectionalMorphology(
      FilterInput::Make(texture), Radius{radius}, Vector2(0, 1),
      FilterContents::MorphType::kDilate);
  contents->SetEffectTransform(Matrix::MakeScale(Vector2(scale, scale)));

  Entity entity;
  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents->GetEntity(renderer, entity, /*coverage_hint=*/{});

  ASSERT_TRUE(result.has_value());
  if (result.has_value()) {
    std::optional<Rect> result_coverage = result->GetCoverage();
    ASSERT_TRUE(result_coverage.has_value());
    if (result_coverage.has_value()) {
      Scalar expected_expansion = radius * scale;
      EXPECT_TRUE(result_coverage->Contains(Rect::MakeLTRB(
          0, -expected_expansion, 100, 100 + expected_expansion)));
      Scalar top_expansion = 0 - result_coverage->GetTop();
      Scalar bottom_expansion = result_coverage->GetBottom() - 100;
      EXPECT_NEAR(top_expansion, bottom_expansion, 0.5);
    }
  }
}

TEST(MorphologyFilterContentsTest, MaximumCoveragePreserved) {
  auto dilate = FilterContents::MakeMorphology(
      FilterInput::Make(Rect::MakeMaximum()), Radius{5}, Radius{5},
      FilterContents::MorphType::kDilate);
  auto erode = FilterContents::MakeMorphology(
      FilterInput::Make(Rect::MakeMaximum()), Radius{5}, Radius{5},
      FilterContents::MorphType::kErode);

  Entity entity;
  EXPECT_EQ(dilate->GetCoverage(entity), Rect::MakeMaximum());
  EXPECT_EQ(erode->GetCoverage(entity), Rect::MakeMaximum());
}

TEST_P(MorphologyFilterContentsTest, RenderCoverGeometryWithCoverageHint) {
  CoverGeometry geom;
  auto solid_contents = std::make_shared<SolidColorContents>(&geom);
  solid_contents->SetColor(Color::Red());

  const Rect coverage_hint = Rect::MakeXYWH(0, 0, 200, 200);
  ContentContext& renderer = GetContentContext();

  for (auto morph_type : {FilterContents::MorphType::kDilate,
                          FilterContents::MorphType::kErode}) {
    auto filter = FilterContents::MakeMorphology(
        FilterInput::Make(solid_contents), Radius{5}, Radius{5}, morph_type);
    Entity entity;

    std::optional<Entity> result =
        filter->GetEntity(renderer, entity, coverage_hint);

    ASSERT_TRUE(result.has_value());
    std::optional<Rect> result_coverage = result->GetCoverage();
    ASSERT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(RectNear(result_coverage.value(), coverage_hint));
  }
}

namespace {
class MockFilterInput : public FilterInput {
 public:
  MOCK_METHOD(std::optional<Snapshot>,
              GetSnapshot,
              (std::string_view label,
               const ContentContext& renderer,
               const Entity& entity,
               std::optional<Rect> coverage_limit,
               int32_t mip_count),
              (const, override));
  MOCK_METHOD(std::optional<Rect>,
              GetCoverage,
              (const Entity& entity),
              (const, override));
};
}  // namespace

TEST_P(MorphologyFilterContentsTest,
       FractionalRadiusExpandsInputCoverageLimitByCeil) {
  auto mock_input = std::make_shared<::testing::NiceMock<MockFilterInput>>();
  ON_CALL(*mock_input, GetCoverage(::testing::_))
      .WillByDefault(::testing::Return(Rect::MakeMaximum()));

  const Rect coverage_hint = Rect::MakeXYWH(0, 0, 200, 200);
  const Rect expected_input_limit = coverage_hint.Expand(Point(2, 0));
  EXPECT_CALL(
      *mock_input,
      GetSnapshot(::testing::_, ::testing::_, ::testing::_,
                  std::optional<Rect>(expected_input_limit), ::testing::_))
      .WillOnce(::testing::Return(std::nullopt));

  auto filter = FilterContents::MakeDirectionalMorphology(
      mock_input, Radius{1.5f}, Vector2(1, 0),
      FilterContents::MorphType::kErode);
  Entity entity;

  filter->GetEntity(GetContentContext(), entity, coverage_hint);
}

}  // namespace testing
}  // namespace impeller
