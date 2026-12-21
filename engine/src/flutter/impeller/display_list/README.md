# Impeller DisplayList Execution

`//impeller/display_list` is Impeller's execution layer for renderer-agnostic
`flutter::DisplayList` recordings from
[`//flutter/display_list`](/engine/src/flutter/display_list/README.md). It
connects `//flutter/flow` to `//impeller/entity` and `//impeller/renderer`,
taking over the role of the removed `//impeller/aiks` layer.

## Two-Pass Dispatch

Impeller encodes GPU commands eagerly as operations arrive on `Canvas`, so it
needs frame-wide facts before rendering begins. Static root-level readback
decisions come from precomputed `DisplayList` metadata
(`root_has_backdrop_filter()` and `max_root_blend_mode()`, checked in
`CanvasDlDispatcher::Create`). Dynamic frame-wide data is gathered by an upfront
pass in `RenderToTarget` and `DisplayListToTexture` (`dl_dispatcher.h`):

```mermaid
flowchart TD
    Start["<b>Start of frame</b><br/>&nbsp;<br/>RenderToTarget / DisplayListToTexture"]
    Pass1["<b>Pass 1: FirstPassDispatcher</b><br/>&nbsp;<br/>Walks DisplayList to count backdrops,<br/>compute group coverage unions, and prep text"]
    Setup["<b>Create CanvasDlDispatcher</b><br/>&nbsp;<br/>Reads static DisplayList root readback hints<br/>Passes backdrop data to Canvas via SetBackdropData()"]
    Pass2["<b>Pass 2: CanvasDlDispatcher</b><br/>&nbsp;<br/>Walks DisplayList, decodes Paint attributes,<br/>and issues draws, clips, transforms, and layers to Canvas"]
    End["<b>End of frame</b><br/>&nbsp;<br/>FinishRecording() calls Canvas::EndReplay()<br/>to end root pass, blit if needed, and submit GPU commands"]

    Start --> Pass1
    Pass1 -- TakeBackdropData() --> Setup
    Setup --> Pass2
    Pass2 --> End
```

The two passes perform slightly different culling (see
[flutter/flutter#182639](https://github.com/flutter/flutter/issues/182639)), so
`CanvasDlDispatcher` does not assume a 1:1 operation order match with
`FirstPassDispatcher`. First-pass data is passed via keyed maps such as
`backdrop_data_` rather than positionally indexed vectors.

## Render Passes and `Canvas::FlipBackdrop`

`Canvas` maintains a stack of lazy render passes (`render_passes_`) alongside a
per-subpass clip tracker (`EntityPassClipStack`). A `SaveLayer` that requires an
offscreen buffer pushes a new subpass onto `render_passes_`, and its matching
`Restore` ends that subpass and composites the resulting texture back into the
parent pass.

In addition to `SaveLayer` subpasses, Impeller must split the current render
pass in place whenever an operation needs a separate sampled backdrop texture,
because a GPU render pass cannot sample from its own active color attachment.
(On devices with framebuffer fetch, advanced blends read the active color
attachment in place without splitting.) Pass splits occur in two cases:

* **`SaveLayer` with a `backdrop_filter`**, when the backdrop texture is not
  already cached by a shared `backdrop_id`.
* **Emulated advanced blends** on devices without framebuffer fetch, both for
  direct draws (`Canvas::AddRenderEntityToCurrentPass`) and when restoring a
  `SaveLayer` with an advanced blend mode.

```mermaid
flowchart TD
    CurPass["<b>Current render pass</b><br/>&nbsp;<br/>Draws clips and entities<br/>Records active clips in EntityPassClipStack"]
    NeedSplit{"Uncached BackdropFilter or<br/>emulated advanced blend?"}
    EndCur["<b>FlipBackdrop: End current pass</b><br/>&nbsp;<br/>Color attachment becomes a sampleable Texture"]
    StartNew["<b>Start new render pass</b><br/>&nbsp;<br/>Fresh cleared depth/stencil buffer"]
    RestoreColor["Restore prior color into new pass"]
    ReplayClips["Replay current-subpass clips from EntityPassClipStack"]
    PushSubpass["Push SaveLayer subpass"]
    DrawSubpass["Draw filtered backdrop and layer children"]
    RestoreSubpass["Restore: composite subpass into new pass"]
    ContinueCur["Continue drawing in current pass"]
    DrawBlend["Draw blended entity in new pass"]

    CurPass --> NeedSplit
    NeedSplit -- Yes --> EndCur
    NeedSplit -- No --> ContinueCur
    EndCur --> StartNew
    StartNew --> RestoreColor
    RestoreColor --> ReplayClips
    ReplayClips -- BackdropFilter --> PushSubpass
    ReplayClips -- Advanced blend --> DrawBlend
    PushSubpass --> DrawSubpass
    DrawSubpass --> RestoreSubpass
```

Key details of the pass split:

* **Target selection**: On the backdrop-filter path, the new render pass
  switches to the original root `RenderTarget` (onscreen or offscreen snapshot)
  when `should_use_onscreen` is true. That requires all three conditions:
  framebuffer fetch support (`SupportsFramebufferFetch()`),
  `backdrop_count_ == 0`, and being in the root pass
  (`render_passes_.size() == 1u`). Both emulated advanced-blend callers pass
  `should_use_onscreen = false`.
* **Restoring prior color**: When MSAA is active or the new pass targets a
  different color attachment, `FlipBackdrop` draws the previous texture as a
  `TextureContents` entity with `BlendMode::kSrc`. When reusing the same
  non-MSAA target (`contents_already_present`), `InlinePassContext` reloads the
  attachment in place with `LoadAction::kLoad` and skips the draw, since
  sampling a texture while rendering into it is undefined behavior.
* **Per-subpass clip replay**: `FlipBackdrop` replays only the **current
  subpass** entries whose `clip_depth > current_depth`, restoring both scissor
  rects (`SetClipScissor`) and depth clip geometry. Parent-subpass clips are not
  replayed into a child subpass, and `Restore` pops the child subpass before
  calling `FlipBackdrop` when needed.

Because `FlipBackdrop` starts a new render pass with cleared depth/stencil
buffers and fresh scissor state, bugs that drop or misorder entries in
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
