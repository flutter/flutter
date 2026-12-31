// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_DISPLAY_LIST_CANVAS_H_
#define FLUTTER_IMPELLER_DISPLAY_LIST_CANVAS_H_

#include <deque>
#include <functional>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/display_list/effects/dl_image_filter.h"
#include "flutter/display_list/geometry/dl_path.h"
#include "impeller/core/sampler_descriptor.h"
#include "impeller/display_list/paint.h"
#include "impeller/entity/contents/atlas_contents.h"
#include "impeller/entity/contents/clip_contents.h"
#include "impeller/entity/contents/solid_rrect_like_blur_contents.h"
#include "impeller/entity/contents/text_contents.h"
#include "impeller/entity/contents/uber_sdf_batch.h"
#include "impeller/entity/contents/uber_sdf_parameters.h"
#include "impeller/entity/entity.h"
#include "impeller/entity/entity_pass_clip_stack.h"
#include "impeller/entity/geometry/geometry.h"
#include "impeller/entity/geometry/round_rect_geometry.h"
#include "impeller/entity/geometry/round_superellipse_geometry.h"
#include "impeller/entity/geometry/vertices_geometry.h"
#include "impeller/entity/inline_pass_context.h"
#include "impeller/geometry/arc.h"
#include "impeller/geometry/matrix.h"
#include "impeller/geometry/point.h"
#include "impeller/geometry/round_rect.h"
#include "impeller/geometry/vector.h"
#include "impeller/renderer/snapshot.h"
#include "impeller/typographer/text_frame.h"
#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

namespace impeller {

struct BackdropData {
  size_t backdrop_count = 0;
  bool all_filters_equal = true;
  std::shared_ptr<Texture> texture_slot;
  // A single snapshot of the backdrop filter that is used when there are
  // multiple backdrops that share an identical filter.
  std::optional<Snapshot> shared_filter_snapshot;
  std::shared_ptr<flutter::DlImageFilter> last_backdrop;
  // The union of the coverage bounding boxes for all backdrop filters
  // that share this backdrop_id.
  Rect coverage_union;
};

struct CanvasStackEntry {
  Matrix transform;
  uint32_t clip_depth = 0u;
  size_t clip_height = 0u;
  // The number of clips tracked for this canvas stack entry.
  size_t num_clips = 0u;
  Scalar distributed_opacity = 1.0f;
  Entity::RenderingMode rendering_mode = Entity::RenderingMode::kDirect;
  // Whether all entities in the current save should be skipped.
  bool skipping = false;
  // Whether subpass coverage was rounded out to pixel coverage, or if false
  // truncated.
  bool did_round_out = false;
};

enum class PointStyle {
  /// @brief Points are drawn as squares.
  kRound,

  /// @brief Points are drawn as circles.
  kSquare,
};

/// Controls the behavior of the source rectangle given to DrawImageRect.
enum class SourceRectConstraint {
  /// @brief Faster, but may sample outside the bounds of the source rectangle.
  kFast,

  /// @brief Sample only within the source rectangle. May be slower.
  kStrict,
};

/// Specifies how much to trust the bounds rectangle provided for a list
/// of contents. Used by both |EntityPass| and |Canvas::SaveLayer|.
enum class ContentBoundsPromise {
  /// @brief The caller makes no claims related to the size of the bounds.
  kUnknown,

  /// @brief The caller claims the bounds are a reasonably tight estimate
  ///        of the coverage of the contents and should contain all of the
  ///        contents.
  kContainsContents,

  /// @brief The caller claims the bounds are a subset of an estimate of
  ///        the reasonably tight bounds but likely clips off some of the
  ///        contents.
  kMayClipContents,
};

class UberSDFContents;

/// The render target and lazily created render pass for one level of the
/// Canvas's pass stack (the root, or a save layer), along with the pass's
/// pending batched UberSDF draws (see `UberSDFInstanceBatch`).
///
/// Entities are drawn with `Render`, which batches what it can. Otherwise the
/// render pass is only reachable through `GetRenderPass` and `EndPass`, which
/// draw the pending batched instances first. This preserves painter's order
/// for everything else drawn into, or ending, the pass.
class LazyRenderingConfig {
 public:
  LazyRenderingConfig(ContentContext& renderer,
                      std::unique_ptr<EntityPassTarget> p_entity_pass_target);

  LazyRenderingConfig(LazyRenderingConfig&&) = default;

  /// Whether or not the clear color texture can still be updated.
  bool IsApplyingClearColor() const;

  bool IsValid() const;

  std::shared_ptr<Texture> GetTexture() const;

  EntityPassTarget* GetEntityPassTarget() const;

  /// Returns the render pass, beginning it if needed, after drawing any
  /// pending batched UberSDF instances into it.
  ///
  /// Don't hold on to the returned pass across later draws: instances
  /// batched by `AppendSDF` in the meantime would not be drawn before
  /// commands issued through the held pass.
  const std::shared_ptr<RenderPass>& GetRenderPass();

  /// Draws any pending batched UberSDF instances, then ends the render pass.
  bool EndPass(bool is_onscreen = false);

  /// Draws `entity` into the render pass, beginning it if needed. Batchable
  /// UberSDF entities (see `Contents::AsBatchableUberSDF`) are added to the
  /// pass's batch instead.
  void Render(const Entity& entity);

 private:
  /// Adds a batchable UberSDF entity to this pass's batch, beginning the pass
  /// if needed. This is the only way to use the pass without first drawing
  /// the pending instances.
  void AppendSDF(const Entity& entity, const UberSDFContents& contents);

  void FlushSDFBatch();

  // Non-owning; a pointer keeps this class movable.
  ContentContext* renderer_;
  std::unique_ptr<EntityPassTarget> entity_pass_target_;
  std::unique_ptr<InlinePassContext> inline_pass_context_;
  // Pending instances are dropped, not drawn, if this config is destroyed
  // without `EndPass` (e.g. for an abandoned frame).
  UberSDFInstanceBatch sdf_batch_;
};

class Canvas {
 public:
  static constexpr uint32_t kMaxDepth = 1 << 24;

  static absl::StatusOr<Canvas> Create(
      ContentContext& renderer,
      const RenderTarget& render_target,
      bool is_onscreen,
      bool requires_readback,
      std::optional<Rect> cull_rect = std::nullopt);

  static absl::StatusOr<Canvas> Create(ContentContext& renderer,
                                       const RenderTarget& render_target,
                                       bool is_onscreen,
                                       bool requires_readback,
                                       IRect32 cull_rect);

  Canvas(Canvas&&) = default;

  ~Canvas() = default;

  /// @brief Update the backdrop data used to group together backdrop filters
  ///        within the same layer
  void SetBackdropData(std::unordered_map<int64_t, BackdropData> backdrop_data,
                       size_t backdrop_count);

  const std::unordered_map<int64_t, BackdropData>& GetBackdropData() const {
    return backdrop_data_;
  }

  /// @brief Return the culling bounds of the current render target, or nullopt
  ///        if there is no coverage.
  std::optional<Rect> GetLocalCoverageLimit() const;

  void Save(uint32_t total_content_depth = kMaxDepth);

  void SaveLayer(
      const Paint& paint,
      std::optional<Rect> bounds = std::nullopt,
      const flutter::DlImageFilter* backdrop_filter = nullptr,
      ContentBoundsPromise bounds_promise = ContentBoundsPromise::kUnknown,
      uint32_t total_content_depth = kMaxDepth,
      bool can_distribute_opacity = false,
      std::optional<int64_t> backdrop_id = std::nullopt);

  bool Restore();

  size_t GetSaveCount() const;

  void RestoreToCount(size_t count);

  const Matrix& GetCurrentTransform() const;

  void ResetTransform();

  void Transform(const Matrix& transform);

  void Concat(const Matrix& transform);

  void PreConcat(const Matrix& transform);

  void Translate(const Vector3& offset);

  void Scale(const Vector2& scale);

  void Scale(const Vector3& scale);

  void Skew(Scalar sx, Scalar sy);

  void Rotate(Radians radians);

  void DrawPath(const flutter::DlPath& path, const Paint& paint);

  void DrawPaint(const Paint& paint);

  void DrawLine(const Point& p0,
                const Point& p1,
                const Paint& paint,
                bool reuse_depth = false);

  void DrawDashedLine(const Point& p0,
                      const Point& p1,
                      Scalar on_length,
                      Scalar off_length,
                      const Paint& paint);

  void DrawRect(const Rect& rect, const Paint& paint);

  void DrawOval(const Rect& rect, const Paint& paint);

  void DrawArc(const Arc& arc, const Paint& paint);

  void DrawRoundRect(const RoundRect& rect, const Paint& paint);

  void DrawDiffRoundRect(const RoundRect& outer,
                         const RoundRect& inner,
                         const Paint& paint);

  void DrawRoundSuperellipse(const RoundSuperellipse& rse, const Paint& paint);

  void DrawCircle(const Point& center, Scalar radius, const Paint& paint);

  void DrawPoints(const Point points[],
                  uint32_t count,
                  Scalar radius,
                  const Paint& paint,
                  PointStyle point_style);

  void DrawImage(const std::shared_ptr<Texture>& image,
                 Point offset,
                 const Paint& paint,
                 const SamplerDescriptor& sampler = {});

  void DrawImageRect(
      const std::shared_ptr<Texture>& image,
      Rect source,
      Rect dest,
      const Paint& paint,
      const SamplerDescriptor& sampler = {},
      SourceRectConstraint src_rect_constraint = SourceRectConstraint::kFast);

  void DrawTextFrame(const std::shared_ptr<TextFrame>& text_frame,
                     Point position,
                     const Paint& paint);

  /// @brief Get the path that DrawTextFrame renders `text_frame` with instead
  ///        of the glyph atlas.
  ///
  /// Text that is too large under `transform` is rendered as a path when one
  /// is available. Such text doesn't need to be added to the glyph atlas.
  ///
  /// @return The path, or `std::nullopt` if `text_frame` is rendered with the
  ///         glyph atlas.
  static std::optional<flutter::DlPath> GetTextFramePath(
      const TextFrame& text_frame,
      const Matrix& transform);

  void DrawVertices(const std::shared_ptr<VerticesGeometry>& vertices,
                    BlendMode blend_mode,
                    const Paint& paint);

  void DrawAtlas(const std::shared_ptr<AtlasContents>& atlas_contents,
                 const Paint& paint);

  void ClipGeometry(const Geometry& geometry,
                    Entity::ClipOperation clip_op,
                    bool is_aa = true);

  void EndReplay();

  uint64_t GetOpDepth() const { return current_depth_; }

  uint64_t GetMaxOpDepth() const { return transform_stack_.back().clip_depth; }

  struct SaveLayerState {
    Paint paint;
    Rect coverage;
  };

  // Visible for testing.
  bool RequiresReadback() const { return requires_readback_; }

  // Visible for testing.
  Scalar GetDistributedOpacity() const {
    return transform_stack_.back().distributed_opacity;
  }

  // Whether the current device has the capabilities to blit an offscreen
  // texture into the onscreen.
  //
  // This requires the availibility of the blit framebuffer command, but is
  // disabled for GLES. A simple glBlitFramebuffer does not support resolving
  // different sample counts which may be present in GLES when using MSAA.
  //
  // Visible for testing.
  bool SupportsBlitToOnscreen() const;

  /// For picture snapshots we need addition steps to verify that final mipmaps
  /// are generated.
  bool EnsureFinalMipmapGeneration() const;

  /// Returns true if the paint is compatible with SDF rendering.
  ///
  static bool IsCompatibleWithSDFRendering(const Paint& paint,
                                           const Matrix& transform = Matrix());

 private:
  class BlurShape {
   public:
    virtual ~BlurShape() = default;
    virtual Rect GetBounds() const = 0;
    virtual std::shared_ptr<SolidBlurContents> BuildBlurContent(
        Sigma sigma) = 0;
    virtual const Geometry& BuildDrawGeometry() = 0;
  };
  class RRectBlurShape;
  class RSuperellipseBlurShape;
  class PathBlurShape;

  ContentContext& renderer_;
  RenderTarget render_target_;
  const bool is_onscreen_;
  bool requires_readback_;
  EntityPassClipStack clip_coverage_stack_;

  std::deque<CanvasStackEntry> transform_stack_;
  std::optional<Rect> initial_cull_rect_;
  std::vector<LazyRenderingConfig> render_passes_;
  std::vector<SaveLayerState> save_layer_state_;

  /// Backdrop layers identified by an optional backdrop id.
  ///
  /// This is not the same as the [backdrop_count_] below as not
  /// all backdrop filters will have an identified backdrop id. The
  /// backdrop_count_ is also mutated during rendering.
  std::unordered_map<int64_t, BackdropData> backdrop_data_;

  /// The remaining number of backdrop filters.
  ///
  /// This value is decremented while rendering. When it reaches 0, then
  /// the FlipBackdrop can use the onscreen render target instead of
  /// another offscreen.
  ///
  /// This optimization is disabled on devices that do not support framebuffer
  /// fetch (iOS Simulator and certain OpenGLES devices).
  size_t backdrop_count_ = 0u;

  // All geometry objects created for regular draws can be stack allocated,
  // but clip geometries must be cached for record/replay for backdrop filters
  // and so must be kept alive longer.
  std::vector<std::unique_ptr<Geometry>> clip_geometry_;

  uint64_t current_depth_ = 0u;

  Canvas(ContentContext& renderer,
         const RenderTarget& render_target,
         bool is_onscreen,
         bool requires_readback);

  Point GetGlobalPassPosition() const;

  // clip depth of the previous save or 0.
  size_t GetClipHeightFloor() const;

  /// @brief Whether all entites should be skipped until a corresponding
  ///        restore.
  bool IsSkipping() const;

  /// @brief Skip all rendering/clipping entities until next restore.
  void SkipUntilMatchingRestore(size_t total_content_depth);

  absl::Status SetupRenderPass();

  /// @brief  Ends the current render pass, obtains its color texture (resolving
  ///         MSAA if active), and starts a new render pass initialized with the
  ///         previous backdrop contents and active clips.
  ///
  /// The returned texture is used as the input for backdrop filters and
  /// emulated advanced blends. Returns nullptr if there was a validation
  /// failure.
  ///
  /// Starting a new render pass clears the depth and stencil buffers. When the
  /// new pass uses a different color attachment (the MSAA path or switching to
  /// the root target), this method draws the previous backdrop texture into the
  /// new pass (`TextureContents` with `BlendMode::kSrc`); when reusing the same
  /// non-MSAA target, the pass reloads color directly via `LoadAction::kLoad`
  /// and skips the draw. In both cases, it replays active clips for the current
  /// subpass from [clip_coverage_stack_] whose `clip_depth` exceeds the current
  /// depth, restoring both scissor rects and depth-buffer clip geometry.
  ///
  /// [should_remove_texture] defaults to false. If true, the render target
  /// texture is removed from the entity pass target. This allows the texture to
  /// be cached by the canvas dispatcher for usage in the backdrop filter reuse
  /// mechanism.
  ///
  /// [should_use_onscreen] defaults to false. If true, the new render pass
  /// targets the original root render target (which may be onscreen or an
  /// offscreen snapshot) and sets requires_readback_ to false. Only set by the
  /// backdrop-filter path on the root pass when `backdrop_count_ == 0` and the
  /// device supports framebuffer fetch.
  ///
  /// [post_depth_increment] defaults to false. If true, clip replay compares
  /// against `current_depth_ - 1` because the blended entity's depth is already
  /// assigned (even when reused), so replay must include clips at that depth.
  std::shared_ptr<Texture> FlipBackdrop(Point global_pass_position,
                                        bool should_remove_texture = false,
                                        bool should_use_onscreen = false,
                                        bool post_depth_increment = false);

  bool BlitToOnscreen(bool is_onscreen = false);

  size_t GetClipHeight() const;

  void Initialize(std::optional<Rect> cull_rect);

  void Reset();

  void AddRenderEntityWithFiltersToCurrentPass(
      Entity& entity,
      const Geometry* geometry,
      const Paint& paint,
      bool reuse_depth = false,
      std::shared_ptr<Contents> override_contents = nullptr);

  /// @brief  Adds a rendering entity using the UberSDF pipeline
  ///         to the current render pass.
  ///
  /// @param  paint            The paint style to apply.
  /// @param  params           The SDF parameters for the shape.
  /// @param  reuse_depth       Whether to reuse the current depth value or
  ///                          allocate a new depth layer.
  /// @param  shape_transform  An optional transform applied to the shape
  ///                          relative to the current canvas transform.
  void AddRenderSDFEntityToCurrentPass(
      const Paint& paint,
      UberSDFParameters params,
      bool reuse_depth = false,
      const std::optional<Matrix>& shape_transform = std::nullopt);

  void AddRenderEntityToCurrentPass(Entity& entity, bool reuse_depth = false);

  /// Returns true if this operation is consistent with a DrawShadow-like
  /// operation.
  static bool IsShadowBlurDrawOperation(const Paint& paint);

  bool AttemptDrawLineSDF(const Point& p0,
                          const Point& p1,
                          const Paint& paint,
                          bool reuse_depth);

  bool AttemptDrawAntialiasedCircle(const Point& center,
                                    Scalar radius,
                                    const Paint& paint);

  /// Returns the radius common to both width and height of all corners,
  /// or -1 if the radii are not uniform.
  static Scalar GetCommonRRectLikeRadius(const RoundingRadii& radii);

  bool AttemptDrawBlurredPathSource(const PathSource& source,
                                    const Paint& paint);

  bool AttemptDrawBlurredRRect(const RoundRect& round_rect, const Paint& paint);

  bool AttemptDrawBlurredRSuperellipse(const RoundSuperellipse& rse,
                                       const Paint& paint);

  bool AttemptDrawBlur(BlurShape& shape, const Paint& paint);

  /// For simple DrawImageRect calls, optimize any draws with a color filter
  /// into the corresponding atlas draw.
  ///
  /// Returns whether not the optimization was applied.
  bool AttemptColorFilterOptimization(const std::shared_ptr<Texture>& image,
                                      Rect source,
                                      Rect dest,
                                      const Paint& paint,
                                      const SamplerDescriptor& sampler,
                                      SourceRectConstraint src_rect_constraint);

  bool AttemptBlurredTextOptimization(
      const std::shared_ptr<TextFrame>& text_frame,
      const std::shared_ptr<TextContents>& text_contents,
      Entity& entity,
      const Paint& paint);

  RenderPass& GetCurrentRenderPass();

  Canvas(const Canvas&) = delete;

  Canvas& operator=(const Canvas&) = delete;

  Canvas& operator=(Canvas&&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_DISPLAY_LIST_CANVAS_H_
