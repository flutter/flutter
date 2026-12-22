// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <cstring>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/testing/testing.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/filters/filter_contents.h"
#include "impeller/entity/contents/filters/inputs/filter_input.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/geometry/geometry_asserts.h"

namespace impeller {
namespace testing {

namespace {

/// A filter input that passes everything on to another one, and keeps how much
/// of it was asked for.
class RecordingFilterInput final : public FilterInput {
 public:
  explicit RecordingFilterInput(FilterInput::Ref input)
      : input_(std::move(input)) {}

  std::optional<Snapshot> GetSnapshot(std::string_view label,
                                      const ContentContext& renderer,
                                      const Entity& entity,
                                      std::optional<Rect> coverage_limit,
                                      int32_t mip_count) const override {
    coverage_limit_ = coverage_limit;
    return input_->GetSnapshot(label, renderer, entity, coverage_limit,
                               mip_count);
  }

  std::optional<Rect> GetCoverage(const Entity& entity) const override {
    return input_->GetCoverage(entity);
  }

  std::optional<Rect> GetCoverageToRasterize(
      const Entity& entity) const override {
    return input_->GetCoverageToRasterize(entity);
  }

  const std::optional<Rect>& GetCoverageLimit() const {
    return coverage_limit_;
  }

 private:
  FilterInput::Ref input_;
  mutable std::optional<Rect> coverage_limit_;
};

}  // namespace

class RuntimeEffectFilterContentsTest : public EntityPlayground {
 public:
  FilterInput::Ref MakeTextureInput(ISize size) {
    std::shared_ptr<CommandBuffer> command_buffer =
        GetContext()->CreateCommandBuffer();
    absl::StatusOr<RenderTarget> target = GetContentContext().MakeSubpass(
        "Input", size, command_buffer,
        [](const ContentContext&, RenderPass&) { return true; });
    EXPECT_TRUE(target.ok());
    EXPECT_TRUE(GetContext()->EnqueueCommandBuffer(std::move(command_buffer)));
    return FilterInput::Make(target->GetRenderTargetTexture());
  }

  FilterInput::Ref MakeBlurredInput(ISize size, Sigma sigma) {
    return FilterInput::Make(FilterContents::MakeGaussianBlur(
        MakeTextureInput(size), sigma, sigma, Entity::TileMode::kMirror));
  }

  /// Filters `input` with a shader of which only `clip` is shown. Returns how
  /// much of the input was asked for, and the size that the shader sees.
  std::pair<std::optional<Rect>, Size> Filter(const FilterInput::Ref& input,
                                              const Vector2& offset,
                                              const Rect& clip) {
    auto recorder = std::make_shared<RecordingFilterInput>(input);
    auto uniforms = std::make_shared<std::vector<uint8_t>>(sizeof(Size));
    std::shared_ptr<FilterContents> contents =
        FilterContents::MakeRuntimeEffect(
            recorder, /*runtime_stage=*/nullptr, uniforms,
            /*texture_inputs=*/{RuntimeEffectContents::TextureInput{}});
    contents->SetCoverageHint(clip);
    Entity entity;
    entity.SetTransform(Matrix::MakeTranslation(offset));

    EXPECT_TRUE(
        contents->GetEntity(GetContentContext(), entity, clip).has_value());

    Size size;
    std::memcpy(&size, uniforms->data(), sizeof(Size));
    return {recorder->GetCoverageLimit(), size};
  }
};

INSTANTIATE_PLAYGROUND_SUITE(RuntimeEffectFilterContentsTest);

// The blur is rasterized again, and only the part in the clip is kept.
TEST_P(RuntimeEffectFilterContentsTest, OnlyAsksForTheClipOfABlur) {
  for (const Rect& clip :
       {Rect::MakeLTRB(300, 400, 500, 500), Rect::MakeLTRB(0, 0, 1000, 100)}) {
    auto [limit, size] =
        Filter(MakeBlurredInput(ISize(1000, 1000), Sigma(10)), {}, clip);
    EXPECT_EQ(limit, clip);
  }
}

// The shader reads these as they are, so it may find something beyond the clip.
TEST_P(RuntimeEffectFilterContentsTest, AsksForAllOfOtherInputs) {
  const Rect clip = Rect::MakeLTRB(300, 400, 500, 500);

  auto [texture_limit, texture_size] =
      Filter(MakeTextureInput(ISize(1000, 1000)), {}, clip);
  EXPECT_EQ(texture_limit, std::nullopt);

  // Without a sigma, the texture itself is the result.
  auto [blur_limit, blur_size] =
      Filter(MakeBlurredInput(ISize(1000, 1000), Sigma(0)), {}, clip);
  EXPECT_EQ(blur_limit, std::nullopt);
}

// A shader calculates positions from the size of its input. So this size must
// not depend on the clip, or on how much of a blur was rendered.
TEST_P(RuntimeEffectFilterContentsTest, SizeDoesNotDependOnTheClip) {
  // The origin of a backdrop filter is the origin of its clip.
  const Vector2 offset(-300, -400);

  for (Scalar sigma : {0.5f, 3.0f, 5.0f, 12.0f, 30.0f, 100.0f}) {
    FilterInput::Ref blur = MakeBlurredInput(ISize(1001, 703), Sigma(sigma));
    std::optional<Snapshot> whole_blur =
        MakeBlurredInput(ISize(1001, 703), Sigma(sigma))
            ->GetSnapshot("Blur", GetContentContext(), Entity());
    ASSERT_TRUE(whole_blur.has_value());
    std::optional<Rect> whole_coverage = whole_blur->GetCoverage();
    ASSERT_TRUE(whole_coverage.has_value());

    auto [limit, size] = Filter(blur, offset, Rect::MakeWH(200, 100));

    EXPECT_EQ(limit, Rect::MakeWH(200, 100)) << sigma;
    EXPECT_EQ(size, Size(ISize::Ceil(Size(whole_coverage->GetRight(),
                                          whole_coverage->GetBottom()))))
        << sigma;
  }
}

}  // namespace testing
}  // namespace impeller
