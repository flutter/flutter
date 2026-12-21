# Flutter DisplayList

`//flutter/display_list` is Flutter's renderer-agnostic command recording and
dispatch library. It captures a persistent sequence of 2D rendering operations
and precomputed metadata that can be replayed into different renderers, such as
Impeller and Skia, or inspected by engine analysis utilities.

## Architecture

The library separates recording, storage, and execution into three main pieces:

* **`DlCanvas` and `DisplayListBuilder`** (`dl_canvas.h`, `dl_builder.h`)
  provide the paint-per-call (attribute-stateless) recording API used by the
  engine and `dart:ui` to build a `DisplayList`, while tracking transform, clip,
  and save state.
* **`DisplayList`** (`display_list.h`) holds the immutable stream of recorded
  operations along with precomputed properties and an optional RTree for spatial
  culling.
* **`DlOpReceiver`** (`dl_op_receiver.h`) is the pure virtual visitor interface
  that `DisplayList::Dispatch` invokes for each stored operation. Helper base
  classes and state trackers live in `utils/`.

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
