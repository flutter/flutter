# Impeller DisplayList Execution

`//impeller/display_list` is Impeller's execution layer for renderer-agnostic
`flutter::DisplayList` recordings from
[`//flutter/display_list`](/engine/src/flutter/display_list/README.md). It
connects `//flutter/flow` to `//impeller/entity` and `//impeller/renderer`,
taking over the role of the removed `//impeller/aiks` layer.

## Two-Pass Dispatch

Impeller encodes GPU commands eagerly as operations are dispatched to `Canvas`,
so it needs certain frame-wide facts before rendering begins. Static root-level
decisions, such as whether the root pass requires offscreen readback for a
backdrop filter or an emulated advanced blend, come from precomputed
`DisplayList` metadata (`root_has_backdrop_filter()` and
`max_root_blend_mode()`, checked in `CanvasDlDispatcher::Create`). Dynamic
frame-wide data, such as how many backdrop filters remain (so the final flip can
target the original root render target), the combined coverage of backdrop
filters that share a group ID, and which glyphs need to be populated in text
atlases, is gathered by an upfront pass.

To gather that dynamic information before rendering, `RenderToTarget` and
`DisplayListToTexture` in `dl_dispatcher.h` dispatch the `DisplayList` in two
passes:

1. **`FirstPassDispatcher`** walks the display list before rendering begins to
   collect frame-wide metadata for `Canvas`. It counts backdrop filters,
   computes the coverage union for backdrop filters that share a `backdrop_id`,
   and prepares text frames.
2. **`CanvasDlDispatcher`** walks the display list to issue draw, clip,
   transform, and layer calls on `impeller::Canvas`, decoding `DlOpReceiver`
   attributes into `Paint` and converting geometry into Impeller `Entity` and
   `Contents` objects.

The two passes perform slightly different culling (see
[flutter/flutter#182639](https://github.com/flutter/flutter/issues/182639)), so
`CanvasDlDispatcher` does not assume a 1:1 operation order match with
`FirstPassDispatcher`. Data from the first pass is passed via keyed maps such as
`backdrop_data_` rather than positionally indexed vectors.

## Render Passes and `Canvas::FlipBackdrop`

`Canvas` maintains a stack of lazy render passes in `render_passes_` alongside a
matching clip tracker in `EntityPassClipStack`. A `SaveLayer` that requires an
offscreen buffer pushes a new subpass onto `render_passes_`, and its matching
`Restore` ends that subpass and composites the resolved texture back into the
parent pass.

In addition to `SaveLayer` subpasses, Impeller must sometimes split the current
render pass in place. A GPU render pass cannot sample from its own active color
attachment, so any operation that requires a separate sampled backdrop texture
must flush the active pass first. (On devices that support framebuffer fetch,
advanced blends read the active color attachment in place without splitting the
pass.) Pass splits happen in two situations:

* **`SaveLayer` with a `backdrop_filter`**, when the backdrop texture is not
  already cached by a shared `backdrop_id`.
* **Emulated advanced blends** on devices that do not support framebuffer fetch,
  both for direct draws in `Canvas::AddRenderEntityToCurrentPass` and when
  restoring a `SaveLayer` with an advanced blend mode.

In both cases, `Canvas::FlipBackdrop` performs the pass split:

1. Ends the current render pass so its color attachment is available as a
   sampleable `Texture` (resolving MSAA if MSAA is active).
2. Starts a **new render pass**, either on the offscreen pass target or on the
   original root `RenderTarget` (which may be onscreen or an offscreen snapshot)
   when `should_use_onscreen` is true. Only the backdrop-filter path can set
   `should_use_onscreen`, and only when all three hold: the device supports
   framebuffer fetch (`SupportsFramebufferFetch()`), `backdrop_count_` reaches
   zero, and `Canvas` is in the root pass (`render_passes_.size() == 1u`). Both
   emulated advanced-blend callers pass `should_use_onscreen = false`.
3. Preserves the prior color contents in the new render pass:
   * When MSAA is active or the new pass targets a different color attachment
     (such as switching to the root target), draws the previous backdrop texture
     into the new pass as an `MSAA backdrop` `TextureContents` entity with
     `BlendMode::kSrc`, avoiding storing and reloading transient MSAA
     attachments (explicitly a texture draw, not a blit).
   * When reusing the same non-MSAA target (`contents_already_present`),
     `InlinePassContext` reloads the attachment directly with
     `LoadAction::kLoad` and skips the draw, because drawing a texture into
     itself is undefined behavior.
4. Replays every still-active clip for the **current subpass** from
   `EntityPassClipStack::GetReplayEntities` into the new pass, restoring both
   each clip's scissor rect (`SetClipScissor`) and any depth-buffer clip
   geometry into the pass's cleared depth/stencil buffer. Parent-subpass clips
   are not replayed into a child subpass, and `Restore` pops the child subpass
   before calling `FlipBackdrop` when needed.

Because `FlipBackdrop` starts a new render pass with cleared depth/stencil
buffers and fresh scissor state, active clips are only preserved across a
backdrop filter or emulated advanced blend if they are still present in the
current subpass of `EntityPassClipStack`. Bugs that drop or misorder entries in
`EntityPassClipStack` may stay invisible within a single render pass, where the
existing depth buffer and scissor still hold prior clips, and only surface once
`FlipBackdrop` forces a pass split and clip replay.

## Depth-Based Clipping

Impeller stores persistent clip state in the **depth buffer** rather than a
persistent stencil buffer, combined with two other mechanisms:

* **Temporary stencil preparation**: Non-rectangular or anti-aliased clips use
  stencil-and-cover (a stencil preparation draw followed by a cover draw that
  writes depth), while simple difference clips can write depth directly without
  stencil preparation.
* **Scissor-only rectangular clips**: Pixel-aligned (or non-AA) axis-aligned
  intersect rectangles skip depth writes (`should_render = false`) and are
  enforced solely by the render pass scissor rect. Coverage-changing rectangles
  are still recorded in `EntityPassClipStack` (with no geometry) so
  `FlipBackdrop` restores their scissor across pass splits.

During recording, `DisplayListBuilder` precomputes `total_content_depth` for
each `Save` and `SaveLayer`. When `Canvas` enters a `Save` or `SaveLayer`, it
computes the scope's `clip_depth` limit (`current_depth_ + total_content_depth`),
and clips applied inside that scope inherit that `clip_depth`. Each depth clip
writes its `clip_depth` into the **excluded** (clipped-out) pixels. Regular
draws advance `current_depth_` and render with a greater-or-equal depth test:
inside the clip region draws always pass, while in excluded pixels draws are
rejected up through `clip_depth` inclusive. Once `current_depth_` exceeds
`clip_depth`, draws escape the clip, which is why `Restore` advances
`current_depth_` to the outgoing scope's `clip_depth` so the next draw escapes
any expired clips.

When `FlipBackdrop` replays clips into the new render pass, it skips any replay
entry whose `clip_depth <= current_depth` since that clip scope has already
expired. For emulated advanced blends, the blended entity's depth is already
assigned (whether `current_depth_` was incremented or reused via `reuse_depth`),
so callers pass `post_depth_increment = true` to compare against
`current_depth_ - 1` and include clips whose `clip_depth` equals that draw's
depth.

## Key Files

| File | Responsibility |
| :--- | :--- |
| `dl_dispatcher.h`, `dl_dispatcher.cc` | `DlDispatcherBase` attribute decoding, `FirstPassDispatcher`, `CanvasDlDispatcher`, `RenderToTarget`, and `DisplayListToTexture` entry points. |
| `canvas.h`, `canvas.cc` | Render pass stack, `Save`/`SaveLayer`/`Restore`, `FlipBackdrop` pass splitting, and entity submission. |
| `paint.h`, `paint.cc` | `Paint` state populated from `DlOpReceiver` attribute calls (holding `DlColorSource`, `DlColorFilter`, and `DlImageFilter` pointers), plus Impeller `Contents` creation and filter wrapping. |
| `aiks_context.h`, `aiks_context.cc` | Thin wrapper owning `Context` and `ContentContext` (rendering entry points live in `dl_dispatcher.h`). |
| [`entity_pass_clip_stack.h`](/engine/src/flutter/impeller/entity/entity_pass_clip_stack.h) | Per-subpass clip coverage and `ReplayResult` list replayed by `Canvas::FlipBackdrop`. |
