// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_ENTITY_ENTITY_PASS_CLIP_STACK_H_
#define FLUTTER_IMPELLER_ENTITY_ENTITY_PASS_CLIP_STACK_H_

#include <optional>
#include <vector>

#include "impeller/entity/contents/clip_contents.h"
#include "impeller/geometry/rect.h"

namespace impeller {

struct ClipCoverageLayer {
  std::optional<Rect> coverage;
  size_t clip_height = 0;
};

/// @brief Tracks active clip coverage and recorded clip entities for each
///        subpass in a `Canvas`.
///
/// Impeller enforces clips with pass scissor rects (for pixel-aligned or non-AA
/// axis-aligned intersect rectangles) and persistent depth-buffer writes (using
/// temporary stencil preparation where needed). When `Canvas::FlipBackdrop`
/// ends the current render pass and starts a new render pass (for backdrop
/// filters or emulated advanced blends), the new pass begins with cleared depth
/// and stencil buffers and replays the current subpass's entries in
/// `GetReplayEntities()` to restore active scissor rects and depth clips.
class EntityPassClipStack {
 public:
  struct ReplayResult {
    ClipContents clip_contents;
    Matrix transform;
    std::optional<Rect> clip_coverage;
    uint32_t clip_depth = 0;
    /// The clip stack height at which this clip entity was recorded.
    /// Used during restoration to preserve parent clips while popping child
    /// scopes.
    size_t clip_height = 0;
  };

  struct ClipStateResult {
    /// Whether or not the Entity should be rendered. If false, the Entity may
    /// be safely skipped.
    bool should_render = false;
    /// Whether or not the current clip coverage changed during the call to
    /// `ApplyClipState`.
    bool clip_did_change = false;
  };

  /// Create a new [EntityPassClipStack] with an initialized coverage rect.
  explicit EntityPassClipStack(const Rect& initial_coverage_rect);

  ~EntityPassClipStack() = default;

  /// @brief Rounds the global coverage of an axis-aligned intersect clip
  ///        rectangle when it can be enforced with a pass scissor instead of a
  ///        depth write (`!is_aa` or edges within ~0.125 px of an integer).
  ///        Returns `std::nullopt` if depth clipping is required.
  static std::optional<Rect> RoundAxisAlignedIntersectClipCoverage(
      const Rect& coverage,
      bool is_aa);

  std::optional<Rect> CurrentClipCoverage() const;

  void PushSubpass(std::optional<Rect> subpass_coverage, size_t clip_height);

  void PopSubpass();

  bool HasCoverage() const;

  ClipStateResult RecordClip(const ClipContents& clip_contents,
                             Matrix transform,
                             Point global_pass_position,
                             uint32_t clip_depth,
                             size_t clip_height_floor,
                             bool is_aa);

  ReplayResult& GetLastReplayResult() {
    return GetCurrentSubpassState().rendered_clip_entities.back();
  }

  ClipStateResult RecordRestore(Point global_pass_position,
                                size_t restore_height);

  const std::vector<ReplayResult>& GetReplayEntities() const;

  // Visible for testing.
  const std::vector<ClipCoverageLayer> GetClipCoverageLayers() const;

 private:
  struct SubpassState {
    std::vector<ReplayResult> rendered_clip_entities;
    std::vector<ClipCoverageLayer> clip_coverage;
  };

  SubpassState& GetCurrentSubpassState();

  std::vector<SubpassState> subpass_state_;
  size_t next_replay_index_ = 0;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_ENTITY_ENTITY_PASS_CLIP_STACK_H_
