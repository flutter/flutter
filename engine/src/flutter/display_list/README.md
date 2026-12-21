# Flutter DisplayList

`//flutter/display_list` is Flutter's renderer-agnostic command recording and
dispatch library. It captures a persistent sequence of 2D rendering operations
and precomputed metadata that can be replayed into different renderers, such as
Impeller and Skia, or inspected by engine analysis utilities.

## Architecture

Recording lives in `dl_canvas.h` and `dl_builder.h`, immutable storage in
`display_list.h`, and visitor dispatch in `dl_op_receiver.h` (with helper base
classes and state trackers in `utils/`):

```mermaid
---
config:
  flowchart:
    wrappingWidth: 400
---
flowchart TD
    Caller["<b>Flutter Framework / dart:ui</b><br/>and engine callers (flow)"]
    Builder["<b>DisplayListBuilder</b><br/>implements DlCanvas<br/>&nbsp;<br/>Paint-per-call recording<br/>Tracks transform, clip, save<br/>Computes summary metadata"]
    DL["<b>DisplayList</b><br/>&nbsp;<br/>Immutable op stream<br/>Bounds and optional RTree<br/>Precomputed hints"]
    Receiver["<b>DlOpReceiver</b> (interface)<br/>&nbsp;<br/>Stateful op visitor<br/>Invoked during dispatch"]
    Impeller["<b>CanvasDlDispatcher</b><br/>&nbsp;<br/>Impeller renderer"]
    Skia["<b>DlSkCanvasDispatcher</b><br/>&nbsp;<br/>Skia renderer"]
    Screen["<b>GPU / Screen</b>"]

    Caller -- records draw commands --> Builder
    Builder -- builds --> DL
    DL -- dispatches ops --> Receiver
    Receiver -. implemented by .-> Impeller
    Receiver -. implemented by .-> Skia
    Impeller -- drives impeller::Canvas --> Screen
    Skia -- rasterizes via SkCanvas --> Screen
```

## Precomputed Metadata

While recording operations, `DisplayListBuilder` computes summary metadata that
renderers use to plan passes, allocate resources, and skip unnecessary work:

* **Bounds and spatial culling**: Overall drawing bounds and an optional RTree
  so callers can dispatch only the drawing operations intersecting a cull rect
  along with the state operations (attributes, clips, and transforms) they
  require.
* **Depth accounting**: Per-list and per-save content depth counts that
  renderers such as Impeller use to allocate depth-based clip budgets up front.
* **Root blend and backdrop hints**: Summary properties describing root-level
  blend modes, backdrop filters, and unbounded operations so renderers can
  decide upfront when offscreen passes are needed. Callers may also attach an
  optional per-layer backdrop group identifier that renderers can aggregate
  during dispatch to share backdrop textures.
* **Group opacity eligibility**: Whether opacity can be distributed to child
  draws without allocating an offscreen save layer.

## Renderer Execution

`//flutter/display_list` is intentionally renderer-independent and has no
concept of GPU render passes, depth buffers, or framebuffer attachments.
Execution lives in each renderer's dispatcher:

* **Impeller**: [`//impeller/display_list`](/engine/src/flutter/impeller/display_list/README.md)
  implements two-pass dispatch, `Canvas` render pass management, `FlipBackdrop`
  pass splitting, and clip replay.
* **Skia**: [`skia/`](/engine/src/flutter/display_list/skia) contains
  `DlSkCanvasDispatcher` and adapters for converting between `DisplayList` and
  `SkCanvas`.
