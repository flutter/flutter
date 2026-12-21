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

Matrix MatrixFilterContents::GetMatrixInEntitySpace(
    const Entity& entity,
    const Matrix& effect_transform) const {
  // The transform from the local space of the canvas, where the matrix is
  // defined, to the space the entity is rendered in.
  Matrix local_to_entity;
  switch (rendering_mode_) {
    case Entity::RenderingMode::kDirect:
      local_to_entity = entity.GetTransform();
      break;
    case Entity::RenderingMode::kSubpass:
      local_to_entity = effect_transform;
      break;
    case Entity::RenderingMode::kBackdrop:
      // The effect transform of a backdrop filter is only the basis of the
      // current transform, which is enough to scale a blur radius but not to
      // tell where the origin of the matrix is.
      local_to_entity = entity.GetTransform() * GetLocalToPassTransform();
      break;
  }
  return local_to_entity * matrix_ * local_to_entity.Invert();
}

std::optional<Entity> MatrixFilterContents::RenderFilter(
    const FilterInput::Vector& inputs,
    const ContentContext& renderer,
    const Entity& entity,
    const Matrix& effect_transform,
    const Rect& coverage,
    const std::optional<Rect>& coverage_hint) const {
  auto snapshot = inputs[0]->GetSnapshot("Matrix", renderer, entity);
  if (!snapshot.has_value()) {
    return std::nullopt;
  }

  // If the input is another filter, the transform of its snapshot already holds
  // the effect of that filter, for example the padding of a blur. The matrix is
  // applied on top of it.
  snapshot->transform =
      GetMatrixInEntitySpace(entity, effect_transform) * snapshot->transform;
  snapshot->sampler_descriptor = sampler_descriptor_;
  if (!snapshot.has_value()) {
    return std::nullopt;
  }
  return Entity::FromSnapshot(snapshot.value(), entity.GetBlendMode());
}

std::optional<Rect> MatrixFilterContents::GetFilterSourceCoverage(
    const Matrix& effect_transform,
    const Rect& output_limit) const {
  auto transform = effect_transform *          //
                   matrix_ *                   //
                   effect_transform.Invert();  //
  if (!transform.IsInvertible()) {
    return std::nullopt;
  }
  auto inverse = transform.Invert();
  return output_limit.TransformBounds(inverse);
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

  return coverage->TransformBounds(
      GetMatrixInEntitySpace(entity, effect_transform));
}

}  // namespace impeller
