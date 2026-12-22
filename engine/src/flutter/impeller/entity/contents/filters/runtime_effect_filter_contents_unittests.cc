// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <limits>
#include <memory>
#include <optional>

#include "flutter/testing/testing.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/filters/filter_contents.h"
#include "impeller/entity/contents/filters/inputs/filter_input.h"
#include "impeller/entity/entity_playground.h"

namespace impeller {
namespace testing {

namespace {

constexpr Scalar kUnknown = std::numeric_limits<Scalar>::infinity();

/// A filter input that keeps what it is asked for, and doesn't render anything.
class RecordingFilterInput final : public FilterInput {
 public:
  explicit RecordingFilterInput(Rect coverage) : coverage_(coverage) {}

  std::optional<Snapshot> GetSnapshot(
      std::string_view label,
      const ContentContext& renderer,
      const Entity& entity,
      std::optional<Rect> coverage_limit,
      int32_t mip_count,
      std::optional<Rect> read_area) const override {
    requests_++;
    coverage_limit_ = coverage_limit;
    read_area_ = read_area;
    if (entity.GetContents()) {
      coverage_hint_ = entity.GetContents()->GetCoverageHint();
    }
    return std::nullopt;
  }

  std::optional<Rect> GetCoverage(const Entity& entity) const override {
    return coverage_;
  }

  int GetRequests() const { return requests_; }

  const std::optional<Rect>& GetCoverageLimit() const {
    return coverage_limit_;
  }

  const std::optional<Rect>& GetReadArea() const { return read_area_; }

  /// The coverage hint of the entity, which some filters limit themselves to.
  const std::optional<Rect>& GetCoverageHint() const { return coverage_hint_; }

 private:
  Rect coverage_;
  mutable int requests_ = 0;
  mutable std::optional<Rect> coverage_limit_;
  mutable std::optional<Rect> read_area_;
  mutable std::optional<Rect> coverage_hint_;
};

}  // namespace

class RuntimeEffectFilterContentsTest : public EntityPlayground {
 public:
  /// What a shader with this radius reads of a 1000 x 1000 input, when only
  /// `coverage_hint` is needed of its output.
  std::optional<Rect> GetReadArea(Scalar radius_x,
                                  Scalar radius_y,
                                  std::optional<Rect> coverage_hint) {
    auto input =
        std::make_shared<RecordingFilterInput>(Rect::MakeWH(1000, 1000));
    std::shared_ptr<FilterContents> contents =
        FilterContents::MakeRuntimeEffect(input, /*runtime_stage=*/nullptr,
                                          /*uniforms=*/nullptr,
                                          /*texture_inputs=*/{},  //
                                          radius_x, radius_y);
    contents->GetEntity(GetContentContext(), Entity(), coverage_hint);

    EXPECT_EQ(input->GetRequests(), 1);
    // The texture has to stay as large as it is, or the shader would find
    // itself at another position.
    EXPECT_EQ(input->GetCoverageLimit(), std::nullopt);
    EXPECT_EQ(input->GetCoverageHint(), input->GetReadArea());
    return input->GetReadArea();
  }
};

INSTANTIATE_PLAYGROUND_SUITE(RuntimeEffectFilterContentsTest);

TEST_P(RuntimeEffectFilterContentsTest, ReadsAsFarAsTheRadius) {
  const Rect needed = Rect::MakeLTRB(100, 200, 300, 400);

  EXPECT_EQ(GetReadArea(0, 0, needed), needed);
  EXPECT_EQ(GetReadArea(10, 20, needed), Rect::MakeLTRB(90, 180, 310, 420));
  // Not beyond the input.
  EXPECT_EQ(GetReadArea(150, 700, needed), Rect::MakeLTRB(0, 0, 450, 1000));
}

TEST_P(RuntimeEffectFilterContentsTest, ReadsAnythingWithoutARadius) {
  const Rect needed = Rect::MakeLTRB(100, 200, 300, 400);

  EXPECT_EQ(GetReadArea(kUnknown, kUnknown, needed), std::nullopt);
  EXPECT_EQ(GetReadArea(10, kUnknown, needed),
            Rect::MakeLTRB(90, 0, 310, 1000));
}

TEST_P(RuntimeEffectFilterContentsTest, ReadsAnythingWhenAllOfItIsNeeded) {
  EXPECT_EQ(GetReadArea(10, 20, std::nullopt), std::nullopt);
}

TEST_P(RuntimeEffectFilterContentsTest, NegativeRadiusIsZero) {
  const Rect needed = Rect::MakeLTRB(100, 200, 300, 400);

  EXPECT_EQ(GetReadArea(-10, -20, needed), needed);
}

// A blur can be cropped to what the shader reads, while its result stays at the
// same place.
TEST_P(RuntimeEffectFilterContentsTest, BlurOnlyRendersWhatIsRead) {
  std::shared_ptr<CommandBuffer> command_buffer =
      GetContext()->CreateCommandBuffer();
  absl::StatusOr<RenderTarget> target = GetContentContext().MakeSubpass(
      "Input", ISize(1000, 1000), command_buffer,
      [](const ContentContext&, RenderPass&) { return true; });
  ASSERT_TRUE(target.ok());
  ASSERT_TRUE(GetContext()->EnqueueCommandBuffer(std::move(command_buffer)));

  auto get_blurred_area = [&](std::optional<Rect> read_area) {
    std::shared_ptr<FilterContents> blur = FilterContents::MakeGaussianBlur(
        FilterInput::Make(target->GetRenderTargetTexture()), Sigma(10),
        Sigma(10), Entity::TileMode::kMirror);
    std::optional<Snapshot> snapshot = FilterInput::Make(blur)->GetSnapshot(
        "Blur", GetContentContext(), Entity(),
        /*coverage_limit=*/std::nullopt, /*mip_count=*/1, read_area);
    return snapshot.has_value() ? snapshot->GetCoverage() : std::nullopt;
  };

  std::optional<Rect> whole = get_blurred_area(std::nullopt);
  ASSERT_TRUE(whole.has_value());
  EXPECT_TRUE(whole->Contains(Rect::MakeWH(1000, 1000)));

  const Rect read_area = Rect::MakeLTRB(300, 400, 500, 500);
  std::optional<Rect> cropped = get_blurred_area(read_area);
  ASSERT_TRUE(cropped.has_value());
  EXPECT_TRUE(cropped->Contains(read_area));
  EXPECT_TRUE(read_area.Expand(50).Contains(cropped.value()));
}

}  // namespace testing
}  // namespace impeller
