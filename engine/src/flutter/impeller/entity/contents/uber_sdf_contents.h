// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_CONTENTS_H_
#define FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_CONTENTS_H_

#include <memory>
#include <optional>

#include "flutter/impeller/entity/contents/color_source_contents.h"
#include "flutter/impeller/entity/contents/contents.h"
#include "impeller/entity/contents/uber_sdf_batch.h"
#include "impeller/entity/contents/uber_sdf_parameters.h"
#include "impeller/entity/geometry/geometry.h"
#include "impeller/geometry/color.h"
#include "impeller/geometry/rect.h"

namespace impeller {

class UberSDFContents : public ColorSourceContents {
 public:
  static std::unique_ptr<UberSDFContents> Make(
      const UberSDFParameters& params,
      std::unique_ptr<Geometry> geometry);

  ~UberSDFContents() override;

  bool Render(const ContentContext& renderer,
              const Entity& entity,
              RenderPass& pass) const override;

  std::optional<Rect> GetCoverage(const Entity& entity) const override;

  Color GetColor() const;

  bool ApplyColorFilter(const ColorFilterProc& color_filter_proc) override;

  const Geometry* GetGeometry() const override;

  std::optional<Color> AsBackgroundColor(const Entity& entity,
                                         ISize target_size) const override;

  /// Returns this contents if `CanRenderInstanced`.
  const UberSDFContents* AsBatchableUberSDF() const override;

  /// Whether this shape can be drawn by the instanced UberSDF pipeline (see
  /// `UberSDFInstanceBatch`). Only solid colors are supported.
  bool CanRenderInstanced() const;

  /// Fills `instance` with the per-instance data for drawing this shape with
  /// `entity` into `pass` using the instanced UberSDF pipeline.
  void WriteInstance(const Entity& entity,
                     const RenderPass& pass,
                     UberSDFInstanceData& instance) const;

 private:
  explicit UberSDFContents(const UberSDFParameters& params,
                           std::unique_ptr<Geometry> geometry);

  /// Renders using a pre-baked gradient ramp texture.
  bool RenderTexture(const ContentContext& renderer,
                     const Entity& entity,
                     RenderPass& pass) const;

  /// Renders using a storage buffer of gradient stops.
  bool RenderSSBO(const ContentContext& renderer,
                  const Entity& entity,
                  RenderPass& pass) const;

  UberSDFParameters params_;
  std::unique_ptr<Geometry> geometry_;

  UberSDFContents(const UberSDFContents&) = delete;

  UberSDFContents& operator=(const UberSDFContents&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_CONTENTS_H_
