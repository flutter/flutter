// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/filters/runtime_effect_filter_contents.h"

#include <cstring>
#include <limits>
#include <optional>

#include "impeller/base/validation.h"
#include "impeller/entity/contents/anonymous_contents.h"
#include "impeller/entity/contents/runtime_effect_contents.h"
#include "impeller/entity/contents/texture_contents.h"
#include "impeller/geometry/point.h"
#include "impeller/geometry/size.h"

namespace impeller {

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

void RuntimeEffectFilterContents::SetRenderingMode(
    Entity::RenderingMode rendering_mode) {
  rendering_mode_ = rendering_mode;
  FilterContents::SetRenderingMode(rendering_mode);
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

  // Where the texture begins that the runtime effect gets, if the input has to
  // be rasterized again.
  Point rasterized_origin(entity.GetTransform().m[12],
                          entity.GetTransform().m[13]);

  // Only the part of the input that is visible is kept then. So the input
  // doesn't have to render anything else, for example a blur of the whole
  // screen.
  Rect rasterized_area = coverage;
  std::optional<Rect> maybe_input_coverage =
      inputs[0]->GetCoverageToRasterize(renderer, entity);
  bool should_rasterize = maybe_input_coverage.has_value();
  std::optional<Rect> coverage_limit;
  std::optional<Rect> coverage_without_padding;
  if (maybe_input_coverage.has_value()) {
    if (coverage_hint.has_value()) {
      // In a backdrop group, the hint can be at a fraction of a pixel. The
      // pixels at its edges must not be drawn only partly, otherwise the sharp
      // backdrop shines through.
      std::optional<Rect> visible_area =
          coverage.Intersection(Rect::RoundOut(*coverage_hint));
      if (!visible_area.has_value()) {
        return std::nullopt;
      }
      rasterized_area = visible_area.value();
    }
    coverage_limit = rasterized_area;
  } else if (rendering_mode_ != Entity::RenderingMode::kDirect) {
    // Other filters over a blur draw it into a texture of their own, together
    // with its padding. They can leave out the padding, so that it doesn't have
    // to be removed afterwards. A draw call keeps it, because the soft edge of
    // the blur is in there.
    coverage_without_padding = inputs[0]->GetCoverageWithoutPadding(entity);
    if (coverage_without_padding.has_value()) {
      coverage_limit = Rect::MakeLTRB(coverage_without_padding->GetLeft(),
                                      coverage_without_padding->GetTop(),
                                      std::numeric_limits<Scalar>::max(),
                                      std::numeric_limits<Scalar>::max());
    }
  }

  std::optional<Snapshot> input_snapshot = inputs[0]->GetSnapshot(
      "RuntimeEffectContents", renderer, entity, coverage_limit);
  if (!input_snapshot.has_value()) {
    return std::nullopt;
  }

  if (coverage_without_padding.has_value() &&
      input_snapshot->transform.IsTranslationOnly() &&
      !input_snapshot->ShouldRasterizeForRuntimeEffects()) {
    // The padding is still there if the texture begins somewhere else.
    rasterized_origin = coverage_without_padding->GetOrigin();
    should_rasterize =
        input_snapshot->transform != Matrix::MakeTranslation(rasterized_origin);
  }
  if (!maybe_input_coverage.has_value()) {
    maybe_input_coverage = input_snapshot->GetCoverage();
  }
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
  if (should_rasterize || input_snapshot->ShouldRasterizeForRuntimeEffects()) {
    Matrix inverse = input_snapshot->transform.Invert();
    Quad quad = inverse.Transform(Quad{
        rasterized_area.GetLeftTop(),     //
        rasterized_area.GetRightTop(),    //
        rasterized_area.GetLeftBottom(),  //
        rasterized_area.GetRightBottom()  //
    });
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
          [maybe_input_coverage,
           rasterized_origin](const Entity& entity) -> std::optional<Rect> {
            Rect coverage = maybe_input_coverage.value();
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
            return Rect::MakeLTRB(rasterized_origin.x, rasterized_origin.y,
                                  coverage.GetRight(), coverage.GetBottom());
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
  return output_limit;
}

}  // namespace impeller
