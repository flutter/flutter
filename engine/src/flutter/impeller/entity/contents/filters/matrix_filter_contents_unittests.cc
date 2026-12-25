// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "impeller/entity/contents/filters/matrix_filter_contents.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/geometry/geometry_asserts.h"

namespace impeller {
namespace testing {

class MatrixFilterContentsTest : public EntityPlayground {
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

INSTANTIATE_PLAYGROUND_SUITE(MatrixFilterContentsTest);

TEST(MatrixFilterContentsTest, CoverageEmpty) {
  MatrixFilterContents contents;
  FilterInput::Vector inputs = {};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());
  ASSERT_FALSE(coverage.has_value());
}

TEST(MatrixFilterContentsTest, CoverageSimple) {
  MatrixFilterContents contents;
  FilterInput::Vector inputs = {
      FilterInput::Make(Rect::MakeLTRB(10, 10, 110, 110))};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());

  ASSERT_EQ(coverage, Rect::MakeLTRB(10, 10, 110, 110));
}

TEST(MatrixFilterContentsTest, Coverage2x) {
  MatrixFilterContents contents;
  contents.SetMatrix(Matrix::MakeScale({2.0, 2.0, 1.0}));
  FilterInput::Vector inputs = {
      FilterInput::Make(Rect::MakeXYWH(10, 10, 100, 100))};
  Entity entity;
  std::optional<Rect> coverage =
      contents.GetFilterCoverage(inputs, entity, /*effect_transform=*/Matrix());

  ASSERT_EQ(coverage, Rect::MakeXYWH(20, 20, 200, 200));
}

TEST(MatrixFilterContentsTest, Coverage2xEffect) {
  MatrixFilterContents contents;
  FilterInput::Vector inputs = {
      FilterInput::Make(Rect::MakeXYWH(10, 10, 100, 100))};
  Entity entity;
  std::optional<Rect> coverage = contents.GetFilterCoverage(
      inputs, entity, /*effect_transform=*/Matrix::MakeScale({2.0, 2.0, 1.0}));

  ASSERT_EQ(coverage, Rect::MakeXYWH(10, 10, 100, 100));
}

namespace {
void expectRenderCoverageEqual(const std::optional<Entity>& result,
                               const std::optional<Rect> contents_coverage,
                               const Rect& expected) {
  EXPECT_TRUE(result.has_value());
  if (result.has_value()) {
    EXPECT_EQ(result.value().GetBlendMode(), BlendMode::kSrcOver);
    std::optional<Rect> result_coverage = result.value().GetCoverage();
    EXPECT_TRUE(result_coverage.has_value());
    EXPECT_TRUE(contents_coverage.has_value());
    if (result_coverage.has_value() && contents_coverage.has_value()) {
      EXPECT_TRUE(RectNear(contents_coverage.value(), expected));
      EXPECT_TRUE(RectNear(result_coverage.value(), expected));
    }
  }
}
}  // namespace

TEST_P(MatrixFilterContentsTest, RenderCoverageMatchesGetCoverageIdentity) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(100, 200, 100, 100));
}

TEST_P(MatrixFilterContentsTest, RenderCoverageMatchesGetCoverageTranslate) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeTranslation({50, 100, 0}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(150, 300, 100, 100));
}

TEST_P(MatrixFilterContentsTest,
       RenderCoverageMatchesGetCoverageBackdropTranslate) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeTranslation({50, 100, 0}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetLocalToPassTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetRenderingMode(Entity::RenderingMode::kBackdrop);

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(200, 400, 100, 100));
}

TEST_P(MatrixFilterContentsTest, RenderCoverageMatchesGetCoverageScale) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeScale({3, 3, 1}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(100, 200, 300, 300));
}

TEST_P(MatrixFilterContentsTest,
       RenderCoverageMatchesGetCoverageBackdropScale) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeScale({3, 3, 1}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetLocalToPassTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetRenderingMode(Entity::RenderingMode::kBackdrop);

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(100, 200, 300, 300));
}

TEST_P(MatrixFilterContentsTest, RenderCoverageMatchesGetCoverageSubpassScale) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeScale({3, 3, 1}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetRenderingMode(Entity::RenderingMode::kSubpass);

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(300, 600, 300, 300));
}

// The matrix of a backdrop filter is defined in the local space of the canvas,
// so it scales around the origin of that space, wherever the layer that the
// backdrop is drawn into begins.
TEST_P(MatrixFilterContentsTest,
       RenderCoverageMatchesGetCoverageBackdropScaleTranslatedCanvas) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(texture)});
  contents.SetMatrix(Matrix::MakeScale({3, 3, 1}));
  contents.SetEffectTransform(Matrix::MakeScale({2, 2, 1}));
  contents.SetLocalToPassTransform(Matrix::MakeTranslation({20, 30, 0}) *
                                   Matrix::MakeScale({2, 2, 1}));
  contents.SetRenderingMode(Entity::RenderingMode::kBackdrop);

  // The layer begins at (50, 60) in the parent pass.
  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({-50, -60, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  // Scaled around (20, 30), the texture covers (-40, -60) to (260, 240) of the
  // parent pass.
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(-90, -120, 300, 300));
}

// The input of a composed filter is another filter, so the transform of its
// snapshot holds more than the position of the parent pass texture. The outer
// matrix has to be applied after the inner one: the inner translation is scaled
// by the outer matrix, (0 + 10) * 3 = 30.
TEST_P(MatrixFilterContentsTest,
       RenderCoverageMatchesGetCoverageBackdropComposed) {
  std::shared_ptr<Texture> texture = MakeTexture(ISize(100, 100));
  std::shared_ptr<FilterContents> inner = FilterContents::MakeMatrixFilter(
      FilterInput::Make(texture), Matrix::MakeTranslation({10, 10, 0}), {});
  MatrixFilterContents contents;
  contents.SetInputs({FilterInput::Make(inner)});
  contents.SetMatrix(Matrix::MakeScale({3, 3, 1}));
  contents.SetRenderingMode(Entity::RenderingMode::kBackdrop);

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({100, 200, 0}));

  ContentContext& renderer = GetContentContext();
  std::optional<Entity> result =
      contents.GetEntity(renderer, entity, /*coverage_hint=*/{});
  expectRenderCoverageEqual(result, contents.GetCoverage(entity),
                            Rect::MakeXYWH(130, 230, 300, 300));
}

}  // namespace testing
}  // namespace impeller
