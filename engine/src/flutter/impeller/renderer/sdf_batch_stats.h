// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_SDF_BATCH_STATS_H_
#define FLUTTER_IMPELLER_RENDERER_SDF_BATCH_STATS_H_

#include <cstdint>
#include <optional>

#include "impeller/geometry/rect.h"

namespace impeller {

class RenderPass;

/// TEMPORARY BENCHMARK INSTRUMENTATION (not for landing).
///
/// Records every RenderPass draw together with information about the entity
/// that produced it, and simulates how many draw calls would remain under
/// several UberSDF batching strategies. Enabled by setting the environment
/// variable `IMPELLER_SDF_BATCH_STATS=1`. Emits one `SDFSTAT,...` CSV line to
/// stderr per frame.
namespace sdf_batch_stats {

enum class DrawClass : uint8_t {
  /// Draw not produced by a directly-rendered entity (clips, backdrops,
  /// replays, blits-as-draws, ...). Treated as a full barrier.
  kUnknown = 0,
  /// Draw produced by a non-UberSDF entity.
  kOther = 1,
  /// UberSDF entity, solid color.
  kSdfSolid = 2,
  /// UberSDF entity, gradient color source (per-draw SSBO/texture binding).
  kSdfGradient = 3,
};

struct EntityInfo {
  DrawClass draw_class = DrawClass::kOther;
  /// Pipeline-affecting state that must match for draws to batch.
  uint32_t blend_key = 0;
  /// Coverage in pass-local coordinates, if known.
  std::optional<Rect> coverage;
  /// The pass the entity is being rendered into. Draws landing in any other
  /// pass (e.g. offscreen filter passes) are recorded as kOther with unknown
  /// coverage.
  const RenderPass* pass = nullptr;
};

bool IsEnabled();

/// Sets the entity context for subsequent draws (until EndEntity).
void BeginEntity(const EntityInfo& info);
/// Clears the entity context. `render_ns` is the CPU time spent rendering it.
void EndEntity(int64_t render_ns);

/// Called for every draw issued on `pass`.
void OnDraw(const RenderPass* pass);
/// Called when `pass` is encoded (end of pass).
void OnPassEnd(const RenderPass* pass);
/// Called at the end of each frame (Canvas::EndReplay).
void OnFrameEnd();

}  // namespace sdf_batch_stats
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_SDF_BATCH_STATS_H_
