# SelectableRegion web focus design

Issue: [flutter/flutter#198108](https://github.com/flutter/flutter/issues/198108)

## Problem

On the web, `SelectableRegion` handles an outside pointer-down by unconditionally
unfocusing its own focus node. A descendant `TextField` can own primary focus
while the region's node is still an ancestor in the focus tree. Unfocusing that
ancestor therefore removes the field's focus before an overlay option receives
the tap; `Autocomplete` then closes its options without invoking `onSelected`.

The issue has no comments; its description documents the reproduction and
diagnosis. The current callback in
`packages/flutter/lib/src/widgets/selectable_region.dart` still unfocuses
unconditionally on web. This behavior was introduced to dismiss selections on
outside taps by [#176843](https://github.com/flutter/flutter/pull/176843).

## Approved change

In the existing `TapRegion.onTapOutside` handler, call `_focusNode.unfocus()`
only when both `kIsWeb` and `_focusNode.hasPrimaryFocus` are true. This lets an
outside tap dismiss focus held by the selectable region itself, while leaving a
descendant's primary focus undisturbed. Preserve the existing tap-region
behavior and non-web behavior; add no API.

## Regression coverage

Add focused widget coverage in the existing framework test files:

1. In `packages/flutter/test/widgets/selectable_region_test.dart`, verify an
   outside tap removes primary focus when the `SelectableRegion` itself owns
   it. Keep the existing web test that verifies an outside tap dismisses text
   selection.
2. In the same file, focus a descendant `TextField`, tap outside the region,
   and verify the field remains the primary focus.
3. In `packages/flutter/test/widgets/autocomplete_test.dart`, wrap an
   `Autocomplete<String>` in `SelectionArea`, open its options, and tap the
   `banana` option. Verify `onSelected` receives `banana` and the autocomplete
   value updates to `banana`.

These regressions exercise the web-only callback; keep the tests targeted to
web behavior.

## Out of scope

- Changing `TapRegion` membership or overlay behavior.
- Changing native-platform focus behavior.
- Fixing the distinct tap-down focus issue tracked by #107327.

## Spec self-review

The proposed guard preserves the existing web selection-dismissal intent while
preventing an ancestor from clearing a descendant's primary focus. The three
tests cover the region-owned focus, descendant-owned focus, and reported
Autocomplete interaction. No API or unrelated focus behavior is included; no
open design decisions remain.
