// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/filters/runtime_effect_filter_contents.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <optional>

#include "impeller/base/validation.h"
#include "impeller/entity/contents/anonymous_contents.h"
#include "impeller/entity/contents/runtime_effect_contents.h"
#include "impeller/entity/contents/texture_contents.h"
#include "impeller/geometry/point.h"
#include "impeller/geometry/size.h"

namespace impeller {

namespace {

/// Returns an entity like `entity` for an input of which only `read_area` is
/// needed.
///
/// Some filters limit what they render to the coverage hint of the entity's
/// contents. These are the contents of the outermost filter, so without this,
/// what the shader reads beyond the hint would be missing.
Entity MakeInputEntity(const Entity& entity, const Rect& read_area) {
  std::shared_ptr<Contents> contents = AnonymousContents::Make(
      [](const ContentContext&, const Entity&, RenderPass&) { return true; },
      [read_area](const Entity&) { return read_area; });
  contents->SetCoverageHint(read_area);
  Entity input_entity = entity.Clone();
  input_entity.SetContents(std::move(contents));
  return input_entity;
}

}  // namespace

void RuntimeEffectFilterContents::SetRuntimeStage(
    std::shared_ptr<RuntimeStage> runtime_stage) {
  runtime_stage_ = std::move(runtime_stage);
}

void RuntimeEffectFilterContents::SetUniforms(
    std::shared_ptr<std::vector<uint8_t>> uniforms) {
  uniforms_ = std::move(uniforms);
}

void RuntimeEffectFilterContents::SetTextureInputs(
    std::vector<RuntimeEffectContents::TextureInput> texture_inputs) {
  texture_inputs_ = std::move(texture_inputs);
}

void RuntimeEffectFilterContents::SetRadius(Scalar radius_x, Scalar radius_y) {
  // Whole pixels, so that a texture that is made larger by the radius stays on
  // the same pixel grid.
  radius_x_ = std::ceil(std::max(radius_x, 0.0f));
  radius_y_ = std::ceil(std::max(radius_y, 0.0f));
}

bool RuntimeEffectFilterContents::HasRadius() const {
  return std::isfinite(radius_x_) || std::isfinite(radius_y_);
}

Rect RuntimeEffectFilterContents::ExpandByRadius(const Rect& area) const {
  return area.Expand(std::isfinite(radius_x_) ? radius_x_ : 0.0f,
                     std::isfinite(radius_y_) ? radius_y_ : 0.0f);
}

// |FilterContents|
std::optional<Entity> RuntimeEffectFilterContents::RenderFilter(
    const FilterInput::Vector& inputs,
    const ContentContext& renderer,
    const Entity& entity,
    const Matrix& effect_transform,
    const Rect& coverage,
    const std::optional<Rect>& coverage_hint) const {
  if (inputs.empty()) {
    return std::nullopt;
  }

  // The shader reads what is needed of its output, and as far around that as
  // the radius says. No more than that has to be rendered for it.
  std::optional<Rect> whole_input_coverage = inputs[0]->GetCoverage(entity);
  std::optional<Rect> read_area;
  if (coverage_hint.has_value() && whole_input_coverage.has_value() &&
      HasRadius()) {
    read_area = coverage_hint->Expand(radius_x_, radius_y_)
                    .Intersection(whole_input_coverage.value());
  }

  std::optional<Snapshot> input_snapshot = inputs[0]->GetSnapshot(
      "RuntimeEffectContents", renderer,
      read_area.has_value() ? MakeInputEntity(entity, read_area.value())
                            : entity.Clone(),
      /*coverage_limit=*/std::nullopt, /*mip_count=*/1, read_area);
  if (!input_snapshot.has_value()) {
    return std::nullopt;
  }

  std::optional<Rect> maybe_input_coverage = input_snapshot->GetCoverage();
  if (!maybe_input_coverage.has_value()) {
    return std::nullopt;
  }

  // If the input snapshot does not have an identity transform the
  // ImageFilter.shader will not correctly render as it does not know what the
  // transform is in order to incorporate this into sampling. We need to
  // re-rasterize the input snapshot so that the transform is absorbed into the
  // texture.
  // We can technically render this only when the snapshot is just a translated
  // version of the original. Unfortunately there isn't a way to test for that
  // though. Blur with low sigmas will return a transform that doesn't scale but
  // has a tiny offset to account for the blur radius. That's indistinguishable
  // from `ImageFilter.compose` which slightly increase the size to account for
  // rounding errors and add an offset. Said another way; ideally we would skip
  // this branch for the unit test `ComposePaintRuntimeOuter`, but do it for
  // `ComposeBackdropRuntimeOuterBlurInner`.
  if (input_snapshot->ShouldRasterizeForRuntimeEffects()) {
    Vector2 entity_offset =
        Vector2(entity.GetTransform().m[12], entity.GetTransform().m[13]);
    Matrix inverse = input_snapshot->transform.Invert();
    // The shader may read beyond its coverage, as far as the radius says.
    const Rect rasterized_area =
        HasRadius() ? ExpandByRadius(coverage)
                          .Intersection(maybe_input_coverage.value())
                          .value_or(coverage)
                    : coverage;
    Quad quad = inverse.Transform(Quad{
        rasterized_area.GetLeftTop(),     //
        rasterized_area.GetRightTop(),    //
        rasterized_area.GetLeftBottom(),  //
        rasterized_area.GetRightBottom()  //
    });
    // The shader sees the size of the texture. It must not depend on how much
    // of the input was rendered for this place, so take the whole input.
    const Rect texture_coverage =
        read_area.has_value()
            ? whole_input_coverage.value_or(maybe_input_coverage.value())
            : maybe_input_coverage.value();
    TextureContents texture_contents;
    texture_contents.SetTexture(input_snapshot->texture);
    std::optional<Rect> bounds =
        Rect::MakePointBounds(quad.begin(), quad.end());
    if (bounds.has_value()) {
      texture_contents.SetSourceRect(bounds.value());
      texture_contents.SetDestinationRect(rasterized_area);
      texture_contents.SetStencilEnabled(false);
      texture_contents.SetSamplerDescriptor(input_snapshot->sampler_descriptor);

      // Use an AnonymousContents to restore the padding around the input that
      // may have been cut out with a clip rect to maintain the correct
      // coordinates for the fragment shader to perform.
      auto anonymous_contents = AnonymousContents::Make(
          [&texture_contents](const ContentContext& renderer,
                              const Entity& entity, RenderPass& pass) -> bool {
            return texture_contents.Render(renderer, entity, pass);
          },
          [texture_coverage,
           entity_offset](const Entity& entity) -> std::optional<Rect> {
            // The LT values come from the offset of the clip rect, that creates
            // the clipping effect on the content that will be rendered from
            // the fragment shader.  The RB values define the region we'll be
            // synthesizing and ultimately defines the width and the height of
            // the rasterized image.  The LT values can be thought of shifting
            // the window that will be rasterized. Since we are shifting from
            // the top-left corner, that is effectively pushing the the bottom
            // right corner lower, outside of the rendering space.  So, we can
            // clamp those values to the coverage's RB values.  This doesn't
            // cause the fragment shader's rendering to deform because the
            // magic width/height values sent to the fragment shader don't take
            // the rasterized image's size into account.
            return Rect::MakeLTRB(entity_offset.x, entity_offset.y,
                                  texture_coverage.GetRight(),
                                  texture_coverage.GetBottom());
          });

      Entity entity;
      // In order to maintain precise coordinates in the fragment shader we need
      // to eliminate the padding typically given to RenderToSnapshot results.
      input_snapshot = anonymous_contents->RenderToSnapshot(
          renderer, entity, {.coverage_expansion = 0});
      if (!input_snapshot.has_value()) {
        return std::nullopt;
      }
    }
  }

  // The shader is required to have at least one sampler, the first of
  // which is treated as the input and a vec2 size uniform to compute the
  // offsets. These are validated at the dart:ui layer, but to avoid crashes we
  // check here too.
  if (texture_inputs_.size() < 1 || uniforms_->size() < 8) {
    VALIDATION_LOG
        << "Invalid fragment shader in RuntimeEffectFilterContents. "
        << "Shader must have at least one sampler and a vec2 size uniform.";
    return std::nullopt;
  }

  // Update uniform values.
  std::vector<RuntimeEffectContents::TextureInput> texture_input_copy =
      texture_inputs_;
  texture_input_copy[0].texture = input_snapshot->texture;

  Size size = Size(input_snapshot->texture->GetSize());
  memcpy(uniforms_->data(), &size, sizeof(Size));

  Matrix snapshot_transform = input_snapshot->transform;
  //----------------------------------------------------------------------------
  /// Create AnonymousContents for rendering.
  ///
  RenderProc render_proc =
      [snapshot_transform, input_snapshot, runtime_stage = runtime_stage_,
       uniforms = uniforms_, texture_inputs = texture_input_copy](
          const ContentContext& renderer, const Entity& entity,
          RenderPass& pass) -> bool {
    FillRectGeometry geom(Rect::MakeSize(input_snapshot->texture->GetSize()));
    RuntimeEffectContents contents(&geom);
    contents.SetRuntimeStage(runtime_stage);
    contents.SetUniformData(uniforms);
    contents.SetTextureInputs(texture_inputs);
    Entity offset_entity = entity.Clone();
    offset_entity.SetTransform(entity.GetTransform() * snapshot_transform);
    return contents.Render(renderer, offset_entity, pass);
  };

  CoverageProc coverage_proc =
      [coverage](const Entity& entity) -> std::optional<Rect> {
    return coverage;
  };

  auto contents = AnonymousContents::Make(render_proc, coverage_proc);

  Entity sub_entity;
  sub_entity.SetContents(std::move(contents));
  sub_entity.SetBlendMode(entity.GetBlendMode());
  sub_entity.SetTransform(input_snapshot->transform *
                          snapshot_transform.Invert());

  return sub_entity;
}

// |FilterContents|
std::optional<Rect> RuntimeEffectFilterContents::GetFilterSourceCoverage(
    const Matrix& effect_transform,
    const Rect& output_limit) const {
  return ExpandByRadius(output_limit);
}

}  // namespace impeller
