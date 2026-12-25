// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <cmath>
#include <memory>
#include <optional>
#include <vector>

#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/test/recording_render_pass.h"
#include "impeller/entity/contents/uber_sdf_batch.h"
#include "impeller/entity/contents/uber_sdf_contents.h"
#include "impeller/entity/contents/uber_sdf_parameters.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/entity/geometry/uber_sdf_geometry.h"
#include "impeller/geometry/round_superellipse.h"
#include "impeller/playground/playground_test.h"
#include "impeller/typographer/backends/skia/typographer_context_skia.h"
#include "third_party/googletest/googletest/include/gtest/gtest.h"

namespace impeller {
namespace testing {

using EntityTest = EntityPlayground;

namespace {

std::unique_ptr<UberSDFContents> MakeSDFContents(
    const UberSDFParameters& params) {
  return UberSDFContents::Make(params,
                               std::make_unique<UberSDFGeometry>(params));
}

Entity MakeEntity(BlendMode blend_mode = BlendMode::kSrcOver) {
  Entity entity;
  entity.SetBlendMode(blend_mode);
  return entity;
}

}  // namespace

class UberSDFInstanceBatchTest : public EntityTest {
 public:
  void SetUp() override {
    EnsureContextUsesSDFInstancing();
    EntityTest::SetUp();
    if (!UberSDFInstanceBatch::IsSupported(*GetContext())) {
      GTEST_SKIP() << "Instanced UberSDF rendering is unsupported.";
    }
    content_context_ = std::make_unique<ContentContext>(
        GetContext(), TypographerContextSkia::Make());
    auto render_target =
        content_context_->GetRenderTargetCache()->CreateOffscreenMSAA(
            *GetContext(), {100, 100}, /*mip_count=*/1);
    command_buffer_ = GetContext()->CreateCommandBuffer();
    pass_ = std::make_shared<RecordingRenderPass>(
        command_buffer_->CreateRenderPass(render_target), GetContext(),
        render_target);
  }

 protected:
  std::unique_ptr<ContentContext> content_context_;
  std::shared_ptr<CommandBuffer> command_buffer_;
  std::shared_ptr<RecordingRenderPass> pass_;
};

TEST_P(UberSDFInstanceBatchTest, CombinesConsecutiveDrawsIntoOneInstancedDraw) {
  auto circle = MakeSDFContents(
      UberSDFParameters::MakeCircle(Color::Red(), {20, 20}, 10, std::nullopt));
  auto rect = MakeSDFContents(UberSDFParameters::MakeRect(
      Color::Blue(), Rect::MakeXYWH(40, 10, 20, 30), std::nullopt));
  auto rrect = MakeSDFContents(UberSDFParameters::MakeRoundedRect(
      Color::Green(), Rect::MakeXYWH(10, 50, 40, 30),
      RoundingRadii::MakeRadius(5), StrokeParameters{.width = 3}));

  UberSDFInstanceBatch batch;
  EXPECT_TRUE(batch.IsEmpty());
  batch.Append(*content_context_, MakeEntity(), *circle, *pass_);
  batch.Append(*content_context_, MakeEntity(), *rect, *pass_);
  batch.Append(*content_context_, MakeEntity(), *rrect, *pass_);
  EXPECT_EQ(batch.GetPendingCount(), 3u);
  EXPECT_TRUE(pass_->GetCommands().empty());

  ASSERT_TRUE(batch.Flush(*content_context_, *pass_));
  EXPECT_TRUE(batch.IsEmpty());

  const std::vector<Command>& commands = pass_->GetCommands();
  ASSERT_EQ(commands.size(), 1u);
  EXPECT_EQ(commands[0].instance_count, 3u);
  EXPECT_EQ(commands[0].element_count, 4u);
  EXPECT_EQ(commands[0].vertex_buffers.length, 2u);

  ContentContextOptions options = OptionsFromPass(*pass_);
  options.blend_mode = BlendMode::kSrcOver;
  options.primitive_type = PrimitiveType::kTriangleStrip;
  EXPECT_EQ(commands[0].pipeline,
            content_context_->GetUberSDFInstancedPipeline(options));
}

TEST_P(UberSDFInstanceBatchTest, BlendModeChangeStartsNewDraw) {
  auto circle = MakeSDFContents(
      UberSDFParameters::MakeCircle(Color::Red(), {20, 20}, 10, std::nullopt));

  UberSDFInstanceBatch batch;
  batch.Append(*content_context_, MakeEntity(BlendMode::kSrcOver), *circle,
               *pass_);
  batch.Append(*content_context_, MakeEntity(BlendMode::kSrcOver), *circle,
               *pass_);
  // A different blend mode needs a different pipeline, so the pending
  // instances are drawn first.
  batch.Append(*content_context_, MakeEntity(BlendMode::kDstOver), *circle,
               *pass_);
  ASSERT_EQ(pass_->GetCommands().size(), 1u);
  EXPECT_EQ(pass_->GetCommands()[0].instance_count, 2u);
  EXPECT_EQ(batch.GetPendingCount(), 1u);

  ASSERT_TRUE(batch.Flush(*content_context_, *pass_));
  ASSERT_EQ(pass_->GetCommands().size(), 2u);
  EXPECT_EQ(pass_->GetCommands()[1].instance_count, 1u);
}

TEST_P(UberSDFInstanceBatchTest, ShapesWithEmptyBoundsAreDropped) {
  // An inverted rect large enough that its bounds stay inverted after padding
  // for the stroke and antialiasing.
  auto inverted = MakeSDFContents(
      UberSDFParameters::MakeRect(Color::Red(), Rect::MakeLTRB(80, 80, 10, 10),
                                  StrokeParameters{.width = 2}));

  UberSDFInstanceBatch batch;
  batch.Append(*content_context_, MakeEntity(), *inverted, *pass_);
  EXPECT_TRUE(batch.IsEmpty());
  EXPECT_TRUE(batch.Flush(*content_context_, *pass_));
  EXPECT_TRUE(pass_->GetCommands().empty());
}

TEST_P(UberSDFInstanceBatchTest, FlushingAnEmptyBatchDrawsNothing) {
  UberSDFInstanceBatch batch;
  EXPECT_TRUE(batch.Flush(*content_context_, *pass_));
  EXPECT_TRUE(pass_->GetCommands().empty());
}

TEST_P(UberSDFInstanceBatchTest, WriteInstanceMatchesShapeParameters) {
  UberSDFParameters params = UberSDFParameters::MakeRoundedRect(
      Color(0.25, 0.5, 0.75, 0.8), Rect::MakeLTRB(10, 20, 50, 60),
      RoundingRadii::MakeRadius(6),
      StrokeParameters{.width = 4, .join = Join::kRound});
  auto contents = MakeSDFContents(params);
  contents->SetInheritedOpacity(0.5);
  ASSERT_TRUE(contents->CanRenderInstanced());

  Entity entity;
  entity.SetTransform(Matrix::MakeScale({2, 2, 1}));
  entity.SetClipDepth(7);

  UberSDFInstanceData instance = {};
  contents->WriteInstance(entity, *pass_, instance);

  EXPECT_EQ(instance.mvp, entity.GetShaderTransform(*pass_));
  EXPECT_EQ(instance.bounds, UberSDFGeometry::ComputeExpandedBounds(
                                 params, entity.GetTransform()));
  // Color alpha includes the inherited opacity.
  EXPECT_FLOAT_EQ(instance.color.red, 0.25f);
  EXPECT_FLOAT_EQ(instance.color.alpha, 0.8f * 0.5f);
  EXPECT_EQ(instance.size, params.size);
  EXPECT_FLOAT_EQ(instance.pixel_size.x, 0.5f);  // 1 / scale.
  EXPECT_EQ(instance.center, params.center);
  EXPECT_FLOAT_EQ(instance.type, 3.0f);  // Rounded rect.
  EXPECT_FLOAT_EQ(instance.stroked, 1.0f);
  EXPECT_FLOAT_EQ(instance.stroke_width, 4.0f);
  EXPECT_FLOAT_EQ(instance.stroke_join, 2.0f);  // Round join.
}

TEST_P(UberSDFInstanceBatchTest, WriteInstanceEncodesRoundSuperellipseAngles) {
  std::optional<UberSDFParameters> params =
      UberSDFParameters::MakeRoundedSuperellipse(
          Color::Red(),
          RoundSuperellipse::MakeRectRadius(Rect::MakeXYWH(0, 0, 60, 40), 12),
          std::nullopt);
  ASSERT_TRUE(params.has_value());
  auto contents = MakeSDFContents(params.value());

  UberSDFInstanceData instance = {};
  contents->WriteInstance(Entity(), *pass_, instance);

  // Rounded superellipses only use radii.xy; zw carry the cosines of the
  // angular spans (see SetupCommonFragInfo).
  EXPECT_FLOAT_EQ(instance.radii.x, params->radii.x);
  EXPECT_FLOAT_EQ(instance.radii.y, params->radii.y);
  EXPECT_FLOAT_EQ(instance.radii.z, std::cos(params->angle_span.x));
  EXPECT_FLOAT_EQ(instance.radii.w, std::cos(params->angle_span.y));
  EXPECT_EQ(instance.superellipse_degree, params->superellipse_degree);
  EXPECT_EQ(instance.circle_center_top, params->circle_center_top);
  EXPECT_EQ(instance.circle_center_right, params->circle_center_right);
  EXPECT_FLOAT_EQ(instance.type, 4.0f);  // Rounded superellipse.
}

TEST_P(UberSDFInstanceBatchTest, SplitsDrawsAtMaxInstanceCount) {
  auto circle = MakeSDFContents(
      UberSDFParameters::MakeCircle(Color::Red(), {20, 20}, 10, std::nullopt));
  constexpr size_t kMax = UberSDFInstanceBatch::kMaxInstancesPerDraw;

  UberSDFInstanceBatch batch;
  for (size_t i = 0; i < kMax + 1; i++) {
    batch.Append(*content_context_, MakeEntity(), *circle, *pass_);
  }
  // Appending past the cap drew the first full batch.
  ASSERT_EQ(pass_->GetCommands().size(), 1u);
  EXPECT_EQ(pass_->GetCommands()[0].instance_count, kMax);
  EXPECT_EQ(batch.GetPendingCount(), 1u);

  ASSERT_TRUE(batch.Flush(*content_context_, *pass_));
  ASSERT_EQ(pass_->GetCommands().size(), 2u);
  EXPECT_EQ(pass_->GetCommands()[1].instance_count, 1u);
}

TEST_P(UberSDFInstanceBatchTest, SolidColorsAreBatchable) {
  auto circle = MakeSDFContents(
      UberSDFParameters::MakeCircle(Color::Red(), {20, 20}, 10, std::nullopt));
  EXPECT_TRUE(circle->CanRenderInstanced());
  EXPECT_EQ(circle->AsBatchableUberSDF(), circle.get());
}

TEST_P(UberSDFInstanceBatchTest, GradientsAreNotInstanced) {
  UberSDFParameters params =
      UberSDFParameters::MakeCircle(Color::White(), {20, 20}, 10, std::nullopt);
  params.gradient = UberSDFParameters::GradientParameters{};
  auto contents = MakeSDFContents(params);
  EXPECT_FALSE(contents->CanRenderInstanced());
  EXPECT_EQ(contents->AsBatchableUberSDF(), nullptr);
}

INSTANTIATE_PLAYGROUND_SUITE(UberSDFInstanceBatchTest);

TEST_P(EntityTest, UberSDFInstanceBatchIsUnsupportedWhenDisabled) {
  // `Flags::use_sdf_instancing` is off by default.
  ASSERT_FALSE(GetContext()->GetFlags().use_sdf_instancing);
  EXPECT_FALSE(UberSDFInstanceBatch::IsSupported(*GetContext()));
  ContentContext content_context(GetContext(), TypographerContextSkia::Make());
  EXPECT_FALSE(content_context.HasUberSDFInstancedPipeline());
}

}  // namespace testing
}  // namespace impeller
