// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/filters/matrix_filter_contents.h"

namespace impeller {

MatrixFilterContents::MatrixFilterContents() = default;

MatrixFilterContents::~MatrixFilterContents() = default;

void MatrixFilterContents::SetMatrix(Matrix matrix) {
  matrix_ = matrix;
}

void MatrixFilterContents::SetRenderingMode(
    Entity::RenderingMode rendering_mode) {
  rendering_mode_ = rendering_mode;
  FilterContents::SetRenderingMode(rendering_mode);
}

void MatrixFilterContents::SetSamplerDescriptor(const SamplerDescriptor& desc) {
  sampler_descriptor_ = desc;
}

namespace {
Matrix CalculateSubpassTransform(const Matrix& snapshot_transform,
                                 const Matrix& effect_transform,
                                 const Matrix& matrix,
                                 Entity::RenderingMode rendering_mode) {
  if (rendering_mode ==
      Entity::RenderingMode::kSubpassAppendSnapshotTransform) {
    return snapshot_transform *  //
           effect_transform *    //
           matrix *              //
           effect_transform.Invert();
  } else {
    FML_DCHECK(rendering_mode ==
               Entity::RenderingMode::kSubpassPrependSnapshotTransform);
    return effect_transform *           //
           matrix *                     //
           effect_transform.Invert() *  //
           snapshot_transform;
  }
}
Matrix CalculateFilterTransform(const Matrix& input_transform,
                                const Matrix& effect_transform,
                                const Matrix& matrix,
                                Entity::RenderingMode rendering_mode) {
  if (rendering_mode ==
      Entity::RenderingMode::kSubpassAppendSnapshotTransform) {
    // In append mode, the filter matrix is applied in the input's snapshot
    // coordinate space (e.g. an un-translated backdrop texture). Conjugating by
    // the input transform preserves that origin even if the input snapshot is
    // cropped by `input_coverage_limit`.
    return input_transform * effect_transform * matrix *
           effect_transform.Invert() * input_transform.Invert();
  }
  if (rendering_mode ==
      Entity::RenderingMode::kSubpassPrependSnapshotTransform) {
    // For subpass backdrop filters, `effect_transform` carries the captured
    // scene CTM while `entity.GetTransform()` is the screen-space subpass
    // offset.
    return effect_transform * matrix * effect_transform.Invert();
  }
  return input_transform * matrix * input_transform.Invert();
}
}  // namespace

std::optional<Entity> MatrixFilterContents::RenderFilter(
    const FilterInput::Vector& inputs,
    const ContentContext& renderer,
    const Entity& entity,
    const Matrix& effect_transform,
    const Rect& coverage,
    const std::optional<Rect>& coverage_hint) const {
  if (inputs.empty()) {
    return std::nullopt;
  }

  Matrix input_transform =
      rendering_mode_ == Entity::RenderingMode::kSubpassAppendSnapshotTransform
          ? inputs[0]->GetTransform(entity)
          : entity.GetTransform();
  Matrix filter_transform = CalculateFilterTransform(
      input_transform, effect_transform, matrix_, rendering_mode_);

  std::optional<Rect> input_coverage_limit;
  if (coverage_hint.has_value()) {
    if (!matrix_.IsFinite() || !matrix_.IsInvertible() ||
        !filter_transform.IsFinite() || !filter_transform.IsInvertible()) {
      return std::nullopt;
    }
    Matrix inverse = filter_transform.Invert();
    if (!inverse.IsFinite()) {
      return std::nullopt;
    }
    input_coverage_limit = coverage_hint->TransformAndClipBounds(inverse);
  }

  auto snapshot =
      inputs[0]->GetSnapshot("Matrix", renderer, entity, input_coverage_limit);
  if (!snapshot.has_value()) {
    return std::nullopt;
  }

  snapshot->transform = filter_transform * snapshot->transform;
  snapshot->sampler_descriptor = sampler_descriptor_;
  return Entity::FromSnapshot(snapshot.value(), entity.GetBlendMode());
}

std::optional<Rect> MatrixFilterContents::GetFilterSourceCoverage(
    const Matrix& effect_transform,
    const Rect& output_limit) const {
  auto transform = effect_transform *          //
                   matrix_ *                   //
                   effect_transform.Invert();  //
  if (!matrix_.IsFinite() || !matrix_.IsInvertible() || !transform.IsFinite() ||
      !transform.IsInvertible()) {
    return std::nullopt;
  }
  auto inverse = transform.Invert();
  if (!inverse.IsFinite()) {
    return std::nullopt;
  }
  return output_limit.TransformAndClipBounds(inverse);
}

std::optional<Rect> MatrixFilterContents::GetFilterCoverage(
    const FilterInput::Vector& inputs,
    const Entity& entity,
    const Matrix& effect_transform) const {
  if (inputs.empty()) {
    return std::nullopt;
  }

  std::optional<Rect> coverage = inputs[0]->GetCoverage(entity);
  if (!coverage.has_value()) {
    return std::nullopt;
  }
  Matrix input_transform = inputs[0]->GetTransform(entity);
  if (coverage->IsMaximum()) {
    Matrix filter_transform = CalculateFilterTransform(
        input_transform, effect_transform, matrix_, rendering_mode_);
    if (!matrix_.IsFinite() || !matrix_.IsInvertible() ||
        !filter_transform.IsFinite() || !filter_transform.IsInvertible() ||
        !filter_transform.Invert().IsFinite()) {
      return std::nullopt;
    }
    return Rect::MakeMaximum();
  }
  if (rendering_mode_ ==
          Entity::RenderingMode::kSubpassPrependSnapshotTransform ||
      rendering_mode_ ==
          Entity::RenderingMode::kSubpassAppendSnapshotTransform) {
    Rect coverage_bounds = coverage->TransformBounds(input_transform.Invert());
    Matrix transform = CalculateSubpassTransform(
        input_transform, effect_transform, matrix_, rendering_mode_);
    return coverage_bounds.TransformBounds(transform);
  } else {
    Matrix transform = input_transform *          //
                       matrix_ *                  //
                       input_transform.Invert();  //
    return coverage->TransformBounds(transform);
  }
}

}  // namespace impeller
