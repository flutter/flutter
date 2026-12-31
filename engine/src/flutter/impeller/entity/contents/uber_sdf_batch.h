// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_
#define FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_

#include <cstddef>
#include <memory>
#include <type_traits>
#include <vector>

#include "impeller/entity/entity.h"
#include "impeller/geometry/color.h"
#include "impeller/geometry/matrix.h"
#include "impeller/geometry/point.h"
#include "impeller/geometry/rect.h"
#include "impeller/geometry/scalar.h"
#include "impeller/geometry/vector.h"

namespace impeller {

class ContentContext;
class Context;
class RenderPass;
class UberSDFContents;
class VertexDescriptor;

/// Per-instance vertex data for `uber_sdf_instanced.vert`.
///
/// Each group of fields below maps to one vec4 vertex attribute, so adjacent
/// `Point`s and `Scalar`s must stay contiguous (see the static asserts).
struct UberSDFInstanceData {
  /// Model-view-projection matrix including the clip depth (4 attributes, one
  /// per column).
  Matrix mvp;
  /// Local-space bounds of the quad, padded for stroke and AA.
  Rect bounds;
  /// Unpremultiplied color with the paint opacity folded into alpha.
  Color color;
  Vector4 radii;
  Point size;
  Point pixel_size;
  Point superellipse_degree;
  Point circle_center_top;
  Point circle_center_right;
  Point center;
  Scalar type = 0.0f;
  Scalar stroked = 0.0f;
  Scalar stroke_width = 0.0f;
  Scalar stroke_join = 0.0f;
};
static_assert(sizeof(UberSDFInstanceData) == 44 * sizeof(Scalar));
// The vertex descriptor uses `offsetof`, and instances are uploaded as raw
// bytes.
static_assert(std::is_standard_layout_v<UberSDFInstanceData>);
static_assert(std::is_trivially_copyable_v<UberSDFInstanceData>);
// Fields that share a vec4 attribute must be contiguous.
static_assert(offsetof(UberSDFInstanceData, pixel_size) ==
              offsetof(UberSDFInstanceData, size) + sizeof(Point));
static_assert(offsetof(UberSDFInstanceData, circle_center_top) ==
              offsetof(UberSDFInstanceData, superellipse_degree) +
                  sizeof(Point));
static_assert(offsetof(UberSDFInstanceData, center) ==
              offsetof(UberSDFInstanceData, circle_center_right) +
                  sizeof(Point));
static_assert(offsetof(UberSDFInstanceData, stroke_join) ==
              offsetof(UberSDFInstanceData, type) + 3 * sizeof(Scalar));

/// Accumulates consecutive, compatible solid-color UberSDF draws and renders
/// them with a single instanced draw call.
///
/// A batch targets a single render pass: the owner must pass the same pass to
/// every `Append` and `Flush`, and must call `Flush` before anything else is
/// drawn into (or ends) that pass, so that painter's order is preserved. Each
/// instance keeps its own clip depth in its transform.
class UberSDFInstanceBatch {
 public:
  /// Upper bound on instances per draw, to bound the transient allocation.
  static constexpr size_t kMaxInstancesPerDraw = 4096u;

  /// Whether batching can be used with `context`: SDF rendering and batching
  /// are enabled (`Flags::use_sdfs` and `Flags::use_sdf_instancing`), the
  /// backend supports enough instanced vertex attributes, and the shader
  /// library contains the instanced shaders.
  ///
  /// `ContentContext` only creates the instanced pipeline when this is true
  /// at construction (see `ContentContext::HasUberSDFInstancedPipeline`).
  static bool IsSupported(const Context& context);

  /// The vertex descriptor for the instanced pipeline: binding 0 is a
  /// per-vertex unit quad, binding 1 is per-instance `UberSDFInstanceData`.
  static std::shared_ptr<VertexDescriptor> MakeVertexDescriptor();

  UberSDFInstanceBatch();

  ~UberSDFInstanceBatch();

  UberSDFInstanceBatch(UberSDFInstanceBatch&&) noexcept;

  UberSDFInstanceBatch& operator=(UberSDFInstanceBatch&&) noexcept;

  /// Appends `contents` (rendered with `entity` into `pass`) to the batch.
  /// Flushes the pending instances into `pass` first if the blend mode
  /// changes or the batch is full. Shapes with empty bounds draw nothing and
  /// are dropped.
  ///
  /// The entity's blend mode must be a pipeline blend mode (at most
  /// `Entity::kLastPipelineBlendMode`).
  void Append(const ContentContext& renderer,
              const Entity& entity,
              const UberSDFContents& contents,
              RenderPass& pass);

  /// Renders the pending instances into `pass` and clears them. Returns false
  /// if the draw failed.
  bool Flush(const ContentContext& renderer, RenderPass& pass);

  bool IsEmpty() const { return instances_.empty(); }

  size_t GetPendingCount() const { return instances_.size(); }

 private:
  BlendMode blend_mode_ = BlendMode::kSrcOver;
  std::vector<UberSDFInstanceData> instances_;

  UberSDFInstanceBatch(const UberSDFInstanceBatch&) = delete;

  UberSDFInstanceBatch& operator=(const UberSDFInstanceBatch&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_
