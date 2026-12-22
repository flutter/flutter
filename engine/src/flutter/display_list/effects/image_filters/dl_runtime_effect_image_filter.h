// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_DISPLAY_LIST_EFFECTS_IMAGE_FILTERS_DL_RUNTIME_EFFECT_IMAGE_FILTER_H_
#define FLUTTER_DISPLAY_LIST_EFFECTS_IMAGE_FILTERS_DL_RUNTIME_EFFECT_IMAGE_FILTER_H_

#include "display_list/effects/dl_image_filter.h"

#include <limits>

#include "flutter/display_list/effects/dl_color_source.h"
#include "flutter/display_list/effects/dl_runtime_effect.h"

namespace flutter {

class DlRuntimeEffectImageFilter final : public DlImageFilter {
 public:
  /// The radius of a shader that doesn't say how far it reads.
  static constexpr DlScalar kUnknownRadius =
      std::numeric_limits<DlScalar>::infinity();

  explicit DlRuntimeEffectImageFilter(
      sk_sp<DlRuntimeEffect> runtime_effect,
      std::vector<std::shared_ptr<DlColorSource>> samplers,
      std::shared_ptr<std::vector<uint8_t>> uniform_data,
      DlImageSampling input_sampling = DlImageSampling::kNearestNeighbor,
      DlScalar radius_x = kUnknownRadius,
      DlScalar radius_y = kUnknownRadius)
      : runtime_effect_(std::move(runtime_effect)),
        samplers_(std::move(samplers)),
        uniform_data_(std::move(uniform_data)),
        input_sampling_(input_sampling),
        radius_x_(radius_x),
        radius_y_(radius_y) {}

  std::shared_ptr<DlImageFilter> shared() const override {
    return std::make_shared<DlRuntimeEffectImageFilter>(
        this->runtime_effect_, this->samplers_, this->uniform_data_,
        this->input_sampling_, this->radius_x_, this->radius_y_);
  }

  static std::shared_ptr<DlImageFilter> Make(
      sk_sp<DlRuntimeEffect> runtime_effect,
      std::vector<std::shared_ptr<DlColorSource>> samplers,
      std::shared_ptr<std::vector<uint8_t>> uniform_data,
      DlImageSampling input_sampling = DlImageSampling::kNearestNeighbor,
      DlScalar radius_x = kUnknownRadius,
      DlScalar radius_y = kUnknownRadius);

  DlImageFilterType type() const override {
    return DlImageFilterType::kRuntimeEffect;
  }
  size_t size() const override { return sizeof(*this); }

  bool modifies_transparent_black() const override { return false; }

  DlRect* map_local_bounds(const DlRect& input_bounds,
                           DlRect& output_bounds) const override;

  DlIRect* map_device_bounds(const DlIRect& input_bounds,
                             const DlMatrix& ctm,
                             DlIRect& output_bounds) const override;

  DlIRect* get_input_device_bounds(const DlIRect& output_bounds,
                                   const DlMatrix& ctm,
                                   DlIRect& input_bounds) const override;

  const DlRuntimeEffectImageFilter* asRuntimeEffectFilter() const override {
    return this;
  }

  const sk_sp<DlRuntimeEffect> runtime_effect() const {
    return runtime_effect_;
  }

  const std::vector<std::shared_ptr<DlColorSource>>& samplers() const {
    return samplers_;
  }

  const std::shared_ptr<std::vector<uint8_t>>& uniform_data() const {
    return uniform_data_;
  }

  DlImageSampling input_sampling() const { return input_sampling_; }

  /// How far away from the pixel that it computes the shader reads its input at
  /// most, in physical pixels whatever the transform is, or |kUnknownRadius|.
  DlScalar radius_x() const { return radius_x_; }
  DlScalar radius_y() const { return radius_y_; }

 protected:
  bool equals_(const DlImageFilter& other) const override;

 private:
  /// The bounds, and the pixels around them that are within the radius.
  ///
  /// Along an axis with an unknown radius, it assumes that the shader only
  /// reads the pixel that it computes.
  DlIRect ExpandByRadius(const DlIRect& bounds) const;

  sk_sp<DlRuntimeEffect> runtime_effect_;
  std::vector<std::shared_ptr<DlColorSource>> samplers_;
  std::shared_ptr<std::vector<uint8_t>> uniform_data_;
  DlImageSampling input_sampling_;
  DlScalar radius_x_;
  DlScalar radius_y_;
};

}  // namespace flutter

#endif  // FLUTTER_DISPLAY_LIST_EFFECTS_IMAGE_FILTERS_DL_RUNTIME_EFFECT_IMAGE_FILTER_H_
