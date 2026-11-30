// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_
#define FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_

#include <array>
#include <memory>
#include <optional>
#include <vector>

#include "impeller/entity/entity.h"
#include "impeller/geometry/color.h"

namespace impeller {

class ContentContext;
class RenderPass;
class UberSDFContents;
class VertexDescriptor;

/// Per-instance vertex data for `uber_sdf_instanced.vert`.
///
/// Every field is a float vector so the struct is tightly packed and
/// standard-layout (the vertex descriptor uses `offsetof`).
struct UberSDFInstanceData {
  /// Column-major model-view-projection matrix including the clip depth.
  std::array<float, 16> mvp;
  /// Local-space LTRB bounds of the quad (padded for stroke and AA).
  std::array<float, 4> bounds;
  std::array<float, 4> color;
  std::array<float, 4> radii;
  /// xy: half size, zw: device pixel size in local space.
  std::array<float, 4> size_pixel;
  /// xy: superellipse degree, zw: circle_center_top.
  std::array<float, 4> superellipse;
  /// xy: circle_center_right, zw: shape center.
  std::array<float, 4> center_right;
  /// x: type, y: stroked, z: stroke width, w: stroke join.
  std::array<float, 4> flags;
};
static_assert(sizeof(UberSDFInstanceData) == 44 * sizeof(float));

/// Accumulates consecutive, compatible solid-color UberSDF draws and renders
/// them with a single instanced draw call.
///
/// The owner (Canvas) must call `Flush` before anything else is drawn into
/// (or ends) the render pass the batch targets, so that painter's order is
/// preserved. Each instance keeps its own clip depth in its transform.
class UberSDFInstanceBatch {
 public:
  /// Whether batching is enabled. On by default (experiment); set the
  /// environment variable `IMPELLER_SDF_INSTANCING=0` to disable. Can be
  /// overridden by `SetEnabledForTesting`.
  static bool IsEnabled();

  static void SetEnabledForTesting(std::optional<bool> enabled);

  /// The vertex descriptor for the instanced pipeline: binding 0 is a
  /// per-vertex unit quad, binding 1 is per-instance `UberSDFInstanceData`.
  static std::shared_ptr<VertexDescriptor> MakeVertexDescriptor();

  UberSDFInstanceBatch();

  ~UberSDFInstanceBatch();

  /// Appends `contents` (rendered with `entity`) to the batch. Flushes the
  /// pending batch first if it targets a different pass or blend mode.
  void Append(const ContentContext& renderer,
              const Entity& entity,
              const UberSDFContents& contents,
              const std::shared_ptr<RenderPass>& pass);

  /// Renders and clears any pending instances. Returns false if the draw
  /// failed.
  bool Flush(const ContentContext& renderer);

  bool IsEmpty() const { return instances_.empty(); }

  size_t GetPendingCount() const { return instances_.size(); }

  /// The render pass the pending instances target, if any.
  const RenderPass* GetPendingPass() const { return pass_.get(); }

 private:
  std::shared_ptr<RenderPass> pass_;
  BlendMode blend_mode_ = BlendMode::kSrcOver;
  std::vector<UberSDFInstanceData> instances_;

  UberSDFInstanceBatch(const UberSDFInstanceBatch&) = delete;

  UberSDFInstanceBatch& operator=(const UberSDFInstanceBatch&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_ENTITY_CONTENTS_UBER_SDF_BATCH_H_
