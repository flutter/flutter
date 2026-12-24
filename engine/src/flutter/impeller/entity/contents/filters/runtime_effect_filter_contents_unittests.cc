// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <cstring>
#include <functional>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/testing/testing.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/filters/color_filter_contents.h"
#include "impeller/entity/contents/filters/filter_contents.h"
#include "impeller/entity/contents/filters/inputs/filter_input.h"
#include "impeller/entity/contents/solid_color_contents.h"
#include "impeller/entity/contents/texture_contents.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/entity/geometry/geometry.h"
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

  std::optional<Rect> GetCoverageWithoutPadding(
      const Entity& entity) const override {
    return input_->GetCoverageWithoutPadding(entity);
  }

  std::optional<Rect> GetCoverageToRasterize(
      const ContentContext& renderer,
      const Entity& entity) const override {
    return input_->GetCoverageToRasterize(renderer, entity);
  }

  void SetRenderingMode(Entity::RenderingMode rendering_mode) override {
    input_->SetRenderingMode(rendering_mode);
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
  /// The filters are used for a backdrop.
  static constexpr Entity::RenderingMode kRenderingMode =
      Entity::RenderingMode::kSubpassAppendSnapshotTransform;

  std::shared_ptr<Texture> MakeTexture(ISize size) {
    std::shared_ptr<CommandBuffer> command_buffer =
        GetContext()->CreateCommandBuffer();
    absl::StatusOr<RenderTarget> target = GetContentContext().MakeSubpass(
        "Input", size, command_buffer,
        [](const ContentContext&, RenderPass&) { return true; });
    EXPECT_TRUE(target.ok());
    EXPECT_TRUE(GetContext()->EnqueueCommandBuffer(std::move(command_buffer)));
    return target->GetRenderTargetTexture();
  }

  FilterInput::Ref MakeTextureInput(ISize size) {
    return FilterInput::Make(MakeTexture(size));
  }

  /// A save layer that is drawn with an opacity.
  FilterInput::Ref MakeLayerInput(ISize size, Scalar opacity) {
    std::shared_ptr<TextureContents> contents =
        TextureContents::MakeRect(Rect::MakeSize(size));
    contents->SetTexture(MakeTexture(size));
    contents->SetSourceRect(Rect::MakeSize(size));
    contents->SetOpacity(opacity);
    contents->SetDeferApplyingOpacity(true);
    return FilterInput::Make(std::static_pointer_cast<Contents>(contents));
  }

  /// Swaps red and green.
  FilterInput::Ref MakeColorFilteredInput(const FilterInput::Ref& input) {
    constexpr ColorMatrix kSwap = {
        0, 1, 0, 0, 0,  //
        1, 0, 0, 0, 0,  //
        0, 0, 1, 0, 0,  //
        0, 0, 0, 1, 0,  //
    };
    std::shared_ptr<FilterContents> filter =
        ColorFilterContents::MakeColorMatrix(input, kSwap);
    return FilterInput::Make(filter);
  }

  FilterInput::Ref MakeMovedInput(const FilterInput::Ref& input,
                                  const Vector2& offset) {
    return FilterInput::Make(FilterContents::MakeMatrixFilter(
        input, Matrix::MakeTranslation(offset), {}));
  }

  FilterInput::Ref MakeBlurredInput(const FilterInput::Ref& input,
                                    Sigma sigma) {
    return FilterInput::Make(FilterContents::MakeGaussianBlur(
        input, sigma, sigma, Entity::TileMode::kMirror));
  }

  FilterInput::Ref MakeBlurredInput(ISize size, Sigma sigma) {
    return MakeBlurredInput(MakeTextureInput(size), sigma);
  }

  /// Filters `input` with a shader of which only `clip` is shown. Returns how
  /// much of the input was asked for, and the size that the shader sees.
  std::pair<std::optional<Rect>, Size> Filter(const FilterInput::Ref& input,
                                              const Vector2& offset,
                                              const Rect& clip,
                                              bool has_coverage_hint = true) {
    auto recorder = std::make_shared<RecordingFilterInput>(input);
    auto uniforms = std::make_shared<std::vector<uint8_t>>(sizeof(Size));
    std::shared_ptr<FilterContents> contents =
        FilterContents::MakeRuntimeEffect(
            recorder, /*runtime_stage=*/nullptr, uniforms,
            /*texture_inputs=*/{RuntimeEffectContents::TextureInput{}});
    contents->SetRenderingMode(kRenderingMode);
    if (has_coverage_hint) {
      contents->SetCoverageHint(clip);
    }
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

// The filters of a `BackdropGroup` are rendered at once, into a snapshot. Its
// limit isn't the coverage hint of the contents.
TEST_P(RuntimeEffectFilterContentsTest, OnlyAsksForTheLimitOfASnapshot) {
  const Rect limit = Rect::MakeLTRB(300, 400, 500, 500);
  auto [asked_for, size] =
      Filter(MakeBlurredInput(ISize(1000, 1000), Sigma(10)), {}, limit,
             /*has_coverage_hint=*/false);
  EXPECT_EQ(asked_for, limit);
}

// This limit is at a fraction of a pixel, for example while the group scrolls.
// The pixels at the edges have to be drawn completely.
TEST_P(RuntimeEffectFilterContentsTest, AsksForWholePixelsOfABlur) {
  auto [asked_for, size] =
      Filter(MakeBlurredInput(ISize(1000, 1000), Sigma(10)), {},
             Rect::MakeLTRB(300.25, 400.75, 500.25, 500.5),
             /*has_coverage_hint=*/false);
  EXPECT_EQ(asked_for, Rect::MakeLTRB(300, 400, 501, 501));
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

// With an opacity, the blur is drawn into another texture, which doesn't say
// anymore that it has a padding. If the part around the clip happens to begin
// at the entity, it must not be mistaken for the whole blur.
TEST_P(RuntimeEffectFilterContentsTest, SizeDoesNotDependOnTheOpacity) {
  constexpr Sigma kSigma(3);
  std::optional<Snapshot> whole_blur =
      MakeBlurredInput(ISize(1000, 700), kSigma)
          ->GetSnapshot("Blur", GetContentContext(), Entity());
  ASSERT_TRUE(whole_blur.has_value());
  std::optional<Rect> whole_coverage = whole_blur->GetCoverage();
  ASSERT_TRUE(whole_coverage.has_value());
  const Size whole_size(ISize::Ceil(
      Size(whole_coverage->GetRight(), whole_coverage->GetBottom())));

  for (int start = 0; start <= 20; start++) {
    auto [limit, size] =
        Filter(MakeBlurredInput(MakeLayerInput(ISize(1000, 700), 0.5f), kSigma),
               {}, Rect::MakeXYWH(start, start, 200, 100));
    EXPECT_EQ(size, whole_size) << start;
  }
}

// These get a border when they are drawn into a texture for the blur.
TEST_P(RuntimeEffectFilterContentsTest, SizeIncludesTheBorderOfTheInput) {
  std::unique_ptr<Geometry> geometry =
      Geometry::MakeRect(Rect::MakeXYWH(50, 60, 100, 100.5f));
  auto make_draw_call = [&] {
    auto contents = std::make_shared<SolidColorContents>(geometry.get());
    contents->SetColor(Color::Red());
    return FilterInput::Make(std::static_pointer_cast<Contents>(contents));
  };
  auto make_color_filter = [&] {
    return MakeColorFilteredInput(MakeTextureInput(ISize(201, 103)));
  };

  for (const std::function<FilterInput::Ref()>& make_input :
       std::vector<std::function<FilterInput::Ref()>>{make_draw_call,
                                                      make_color_filter}) {
    for (Scalar sigma : {3.0f, 10.0f, 30.0f}) {
      std::optional<Snapshot> whole_blur =
          MakeBlurredInput(make_input(), Sigma(sigma))
              ->GetSnapshot("Blur", GetContentContext(), Entity());
      ASSERT_TRUE(whole_blur.has_value());
      std::optional<Rect> whole_coverage = whole_blur->GetCoverage();
      ASSERT_TRUE(whole_coverage.has_value());

      auto [limit, size] = Filter(MakeBlurredInput(make_input(), Sigma(sigma)),
                                  {}, Rect::MakeXYWH(70, 70, 20, 10));

      EXPECT_EQ(size, Size(ISize::Ceil(Size(whole_coverage->GetRight(),
                                            whole_coverage->GetBottom()))))
          << sigma;
    }
  }
}

// Another filter draws the blur into its own texture, with the padding of the
// blur. The shader must not see that padding.
TEST_P(RuntimeEffectFilterContentsTest, RemovesThePaddingUnderOtherFilters) {
  FilterInput::Ref blur = MakeBlurredInput(ISize(1000, 700), Sigma(10));
  std::optional<Snapshot> whole_result =
      MakeColorFilteredInput(blur)->GetSnapshot("Result", GetContentContext(),
                                                Entity());
  ASSERT_TRUE(whole_result.has_value());
  std::optional<Rect> whole_coverage = whole_result->GetCoverage();
  ASSERT_TRUE(whole_coverage.has_value());
  EXPECT_LT(whole_coverage->GetLeft(), -10);

  // The offset is where the clip of a backdrop filter begins.
  const Vector2 offset(-300, -400);
  auto [limit, size] =
      Filter(MakeColorFilteredInput(blur), offset, Rect::MakeWH(200, 100));
  // The color filter doesn't draw the padding.
  ASSERT_TRUE(limit.has_value());
  EXPECT_EQ(limit->GetOrigin(), Point(offset));
  EXPECT_EQ(size, Size(ISize::Ceil(Size(whole_coverage->GetRight(),
                                        whole_coverage->GetBottom()))));
}

// What a matrix filter moves before the entity isn't padding.
TEST_P(RuntimeEffectFilterContentsTest, KeepsWhatAMatrixMoves) {
  FilterInput::Ref moved =
      MakeMovedInput(MakeBlurredInput(ISize(100, 100), Sigma(5)), {-60, -40});
  auto [limit, size] =
      Filter(MakeColorFilteredInput(moved), {150, 150}, Rect::MakeWH(400, 400));
  ASSERT_TRUE(limit.has_value());
  EXPECT_EQ(limit->GetOrigin(), Point(90, 110));
}

// Directly over a blur, a matrix filter returns the same texture as the blur.
// So it must not matter if that is scaled down, which depends on the sigma.
TEST_P(RuntimeEffectFilterContentsTest, SizeUnderAMatrixIncludesTheOffset) {
  for (Scalar sigma : {2.0f, 10.0f}) {
    auto make_input = [&] {
      FilterInput::Ref input = MakeMovedInput(
          MakeBlurredInput(ISize(100, 100), Sigma(sigma)), {30, 20});
      input->SetRenderingMode(kRenderingMode);
      return input;
    };
    std::optional<Snapshot> snapshot =
        make_input()->GetSnapshot("Moved", GetContentContext(), Entity());
    ASSERT_TRUE(snapshot.has_value());
    std::optional<Rect> coverage = snapshot->GetCoverage();
    ASSERT_TRUE(coverage.has_value());

    auto [limit, size] = Filter(make_input(), {}, Rect::MakeWH(400, 400));
    EXPECT_EQ(
        size,
        Size(ISize::Ceil(Size(coverage->GetRight(), coverage->GetBottom()))))
        << sigma;
  }
}

}  // namespace testing
}  // namespace impeller
