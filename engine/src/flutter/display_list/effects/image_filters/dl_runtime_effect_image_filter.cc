// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/display_list/effects/image_filters/dl_runtime_effect_image_filter.h"

#include <cmath>

namespace flutter {

std::shared_ptr<DlImageFilter> DlRuntimeEffectImageFilter::Make(
    sk_sp<DlRuntimeEffect> runtime_effect,
    std::vector<std::shared_ptr<DlColorSource>> samplers,
    std::shared_ptr<std::vector<uint8_t>> uniform_data,
    DlImageSampling input_sampling,
    DlScalar radius_x,
    DlScalar radius_y) {
  return std::make_shared<DlRuntimeEffectImageFilter>(
      std::move(runtime_effect), std::move(samplers), std::move(uniform_data),
      input_sampling, radius_x, radius_y);
}

DlIRect DlRuntimeEffectImageFilter::ExpandByRadius(
    const DlIRect& bounds) const {
  // The shader works on physical pixels, so the transform doesn't scale the
  // radius.
  return DlIRect::RoundOut(
      DlRect::Make(bounds).Expand(std::isfinite(radius_x_) ? radius_x_ : 0.0f,
                                  std::isfinite(radius_y_) ? radius_y_ : 0.0f));
}

DlRect* DlRuntimeEffectImageFilter::map_local_bounds(
    const DlRect& input_bounds,
    DlRect& output_bounds) const {
  output_bounds = input_bounds;
  return &output_bounds;
}

DlIRect* DlRuntimeEffectImageFilter::map_device_bounds(
    const DlIRect& input_bounds,
    const DlMatrix& ctm,
    DlIRect& output_bounds) const {
  output_bounds = ExpandByRadius(input_bounds);
  return &output_bounds;
}

DlIRect* DlRuntimeEffectImageFilter::get_input_device_bounds(
    const DlIRect& output_bounds,
    const DlMatrix& ctm,
    DlIRect& input_bounds) const {
  input_bounds = ExpandByRadius(output_bounds);
  return &input_bounds;
}

bool DlRuntimeEffectImageFilter::equals_(const DlImageFilter& other) const {
  FML_DCHECK(other.type() == DlImageFilterType::kRuntimeEffect);
  auto that = static_cast<const DlRuntimeEffectImageFilter*>(&other);
  if (runtime_effect_ != that->runtime_effect_ ||
      samplers_.size() != that->samplers().size() ||
      uniform_data_->size() != that->uniform_data()->size() ||
      input_sampling_ != that->input_sampling() ||
      radius_x_ != that->radius_x() || radius_y_ != that->radius_y()) {
    return false;
  }
  for (auto i = 0u; i < samplers_.size(); i++) {
    if (samplers_[i] != that->samplers()[i]) {
      return false;
    }
  }
  for (auto i = 0u; i < uniform_data_->size(); i++) {
    if (uniform_data_->at(i) != that->uniform_data()->at(i)) {
      return false;
    }
  }
  return true;
}

}  // namespace flutter
