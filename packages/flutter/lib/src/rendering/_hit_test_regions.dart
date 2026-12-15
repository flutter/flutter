// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The internal hit-test region pass, which computes where Flutter content
/// that accepts pointer events paints on top of platform views.
///
/// This library is not exported from `package:flutter/rendering.dart`. The
/// pass only runs while the internal [isAutomaticPointerInterceptorsEnabled]
/// feature flag (in `package:flutter/src/foundation/_features.dart`) is on,
/// and only on the web (or in tests that enable
/// [debugEnableHitTestRegionsOnAllPlatforms]).
///
/// [PlatformViewRenderBox]es register themselves with the [PipelineOwner] they
/// are attached to through [registerAttachedPlatformView] and
/// [unregisterAttachedPlatformView], and [RenderView.compositeFrame] calls
/// [flushViewHitTestRegions] after building each view's scene. The render tree
/// of a pipeline owner without interceptable platform views attached is never
/// walked.
///
/// @docImport 'package:flutter/services.dart';
///
/// @docImport 'stack.dart';
library;

import 'dart:collection';
import 'dart:ui' as ui show Scene;

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math_64.dart';

import '../foundation/_features.dart';
import 'box.dart';
import 'debug.dart';
import 'object.dart';
import 'platform_view.dart';
import 'proxy_box.dart';
import 'view.dart';

/// Whether the hit-test region pass can run on the current platform.
///
/// True on the web, and on other platforms while
/// [debugEnableHitTestRegionsOnAllPlatforms] is true in debug builds. The debug
/// flag is only read inside an assert, so release builds do not depend on it.
@internal
bool get hitTestRegionsSupportedOnPlatform {
  bool supported = kIsWeb;
  assert(() {
    supported = supported || debugEnableHitTestRegionsOnAllPlatforms;
    return true;
  }());
  return supported;
}

const Object _finalizerToken = Object();

// The interceptable (non-transparent) platform views attached to each
// pipeline owner, not counting those attached to its child pipeline owners.
final Expando<Set<PlatformViewRenderBox>> _attachedPlatformViews =
    Expando<Set<PlatformViewRenderBox>>('attached platform views');

// Fast-path count of pipeline owners with non-empty registrations so
// [hasAttachedPlatformViews] avoids an Expando (JS WeakMap) lookup when no
// interceptable platform view is attached. Paired with a [Finalizer] so an
// owner collected without detaching its platform views does not leak the count.
int _attachedPlatformViewOwnerCount = 0;
final Finalizer<Object> _attachedPlatformViewsFinalizer = Finalizer<Object>((_) {
  if (_attachedPlatformViewOwnerCount > 0) {
    _attachedPlatformViewOwnerCount -= 1;
  }
});

// The payload computed by the most recent pass over each root render object
// (the RenderView in production), or null if it was cleared.
final Expando<Float64List> _lastHitTestRegions = Expando<Float64List>('hit-test regions');

// Fast-path count of cached non-null payloads so [_flushHitTestRegionsForRoot]
// and [clearHitTestRegionsForRoot] avoid touching the Expando (JS WeakMap) on
// every frame while the pass is disabled or idle. Paired with a [Finalizer] so
// a root collected without detaching does not leak the count.
int _cachedHitTestRegionCount = 0;
final Finalizer<Object> _lastHitTestRegionsFinalizer = Finalizer<Object>((_) {
  if (_cachedHitTestRegionCount > 0) {
    _cachedHitTestRegionCount -= 1;
  }
});

/// Records that [platformView], which is not
/// [PlatformViewHitTestBehavior.transparent], is attached to [owner].
///
/// Called by [PlatformViewRenderBox] when it is attached, or when it stops
/// being transparent while attached. It must not already be registered.
@internal
void registerAttachedPlatformView(PipelineOwner owner, PlatformViewRenderBox platformView) {
  Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  if (platformViews == null) {
    platformViews = HashSet<PlatformViewRenderBox>.identity();
    _attachedPlatformViews[owner] = platformViews;
    _attachedPlatformViewOwnerCount += 1;
    _attachedPlatformViewsFinalizer.attach(owner, _finalizerToken, detach: owner);
  }
  final bool added = platformViews.add(platformView);
  assert(added, '$platformView is already registered with $owner.');
}

/// Records that [platformView] is no longer an interceptable platform view
/// attached to [owner].
///
/// Called by [PlatformViewRenderBox] before it is detached, or when it becomes
/// [PlatformViewHitTestBehavior.transparent] while attached. It must have been
/// registered with [registerAttachedPlatformView].
@internal
void unregisterAttachedPlatformView(PipelineOwner owner, PlatformViewRenderBox platformView) {
  final Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  final bool removed = platformViews?.remove(platformView) ?? false;
  assert(removed, '$platformView is not registered with $owner.');
  if (platformViews != null && platformViews.isEmpty) {
    _attachedPlatformViews[owner] = null;
    _attachedPlatformViewsFinalizer.detach(owner);
    _attachedPlatformViewOwnerCount -= 1;
  }
}

/// Whether any interceptable (non-transparent) platform view is attached to
/// [owner] (not counting those attached to its child pipeline owners).
@internal
bool hasAttachedPlatformViews(PipelineOwner? owner) {
  if (owner == null || _attachedPlatformViewOwnerCount == 0) {
    return false;
  }
  return _attachedPlatformViews[owner]?.isNotEmpty ?? false;
}

/// Requests a visual update on [owner] so the hit-test regions over platform
/// views are recomputed on the next frame.
///
/// Called when a render object's hit-testing configuration changes in a way
/// that affects the hit-test regions computed over platform views without
/// otherwise needing a new frame (for example, toggling
/// [RenderIgnorePointer.ignoring] or [RenderAbsorbPointer.absorbing]).
///
/// Does nothing if the internal [isAutomaticPointerInterceptorsEnabled] feature
/// flag is off, if the hit-test region pass is not supported on the current
/// platform, or if no interceptable platform view is attached to [owner].
@internal
void requestHitTestRegionsUpdate(PipelineOwner? owner) {
  if (hitTestRegionsSupportedOnPlatform &&
      isAutomaticPointerInterceptorsEnabled &&
      hasAttachedPlatformViews(owner)) {
    owner!.requestVisualUpdate();
  }
}

/// The interceptable (non-transparent) platform views attached to [owner]
/// (not counting those attached to its child pipeline owners).
@visibleForTesting
Iterable<PlatformViewRenderBox> attachedPlatformViewsFor(PipelineOwner owner) {
  final Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  if (platformViews == null) {
    return const <PlatformViewRenderBox>[];
  }
  return UnmodifiableSetView<PlatformViewRenderBox>(platformViews);
}

/// Clears any cached hit-test regions for [root].
///
/// Called by [RenderView.detach] so unmounted or reused views do not retain
/// stale payloads or prevent the idle fast path from short-circuiting.
@internal
void clearHitTestRegionsForRoot(RenderObject root) {
  if (_cachedHitTestRegionCount > 0 && _lastHitTestRegions[root] != null) {
    _lastHitTestRegions[root] = null;
    _lastHitTestRegionsFinalizer.detach(root);
    _cachedHitTestRegionCount -= 1;
  }
}

// Recomputes (or clears) the cached payload for [root], which belongs to
// [owner].
void _flushHitTestRegionsForRoot(PipelineOwner owner, RenderObject? root) {
  if (root == null) {
    return;
  }
  Float64List? regions;
  if (isAutomaticPointerInterceptorsEnabled && hasAttachedPlatformViews(owner)) {
    if (!kReleaseMode) {
      FlutterTimeline.startSync('HIT TEST REGIONS');
    }
    try {
      regions = computeHitTestRegions(root);
    } finally {
      if (!kReleaseMode) {
        FlutterTimeline.finishSync();
      }
    }
  }
  if (regions != null) {
    if (_lastHitTestRegions[root] == null) {
      _cachedHitTestRegionCount += 1;
      _lastHitTestRegionsFinalizer.attach(root, _finalizerToken, detach: root);
    }
    _lastHitTestRegions[root] = regions;
  } else {
    clearHitTestRegionsForRoot(root);
  }
}

/// Computes the hit-test regions that overlap the interceptable platform views
/// attached to [owner] in [view], and caches the encoded payload for [view].
///
/// Called by [RenderView.compositeFrame] immediately after building [scene]
/// and before rendering it, so that render objects whose paint depends on
/// layers resolved while building the scene (such as followers of a
/// `LayerLink`) are in their current-frame position. The [scene] is unused for
/// now; a follow-up change attaches the computed regions to it.
///
/// Clears the cached payload instead if the internal
/// [isAutomaticPointerInterceptorsEnabled] feature flag is off, if no
/// interceptable platform view is attached to [owner], or if
/// [computeHitTestRegions] returns null. Does nothing if [owner] is null, and
/// does not recurse into child pipeline owners (each view flushes its own).
@internal
void flushViewHitTestRegions(PipelineOwner? owner, RenderView view, ui.Scene scene) {
  if (owner == null) {
    return;
  }
  assert(view.owner == owner);
  _flushHitTestRegionsForRoot(owner, view);
}

/// Computes (or clears, as described in [flushViewHitTestRegions]) the cached
/// hit-test regions for the root render object of [owner] and, recursively, of
/// all of its child pipeline owners.
///
/// Child pipeline owners are always visited, since in a multi-view app the
/// root pipeline owner has no render tree of its own. During frame
/// production, [RenderView.compositeFrame] calls [flushViewHitTestRegions] for
/// each view instead.
@visibleForTesting
void flushHitTestRegions(PipelineOwner owner) {
  _flushHitTestRegionsForRoot(owner, owner.rootNode);
  owner.visitChildren(flushHitTestRegions);
}

/// The payload cached by the most recent pass over the root render object of
/// [owner], or null if there is none.
///
/// If no payload is cached for [owner]'s root render object (for example,
/// because [owner] is the root pipeline owner of a multi-view app and has no
/// render tree), this returns the first non-null payload of its child pipeline
/// owners, searched recursively.
///
/// See [computeHitTestRegions] for the encoding of the payload.
@visibleForTesting
Float64List? debugLastHitTestRegionsFor(PipelineOwner owner) {
  final RenderObject? root = owner.rootNode;
  Float64List? regions = root == null ? null : _lastHitTestRegions[root];
  if (regions == null) {
    owner.visitChildren((PipelineOwner child) {
      regions ??= debugLastHitTestRegionsFor(child);
    });
  }
  return regions;
}

/// The hit-test regions collected for a single [PlatformViewRenderBox].
///
/// One group is created for every non-empty, non-transparent platform view
/// encountered during the child-order walk in [computeHitTestRegions].
///
/// * `viewId` is the [PlatformViewController.viewId] of the platform view, so
///   the engine can tell which platform view the regions sit on top of.
/// * `platformViewRect` is the platform view's bounds in the root coordinate space,
///   intersected with any ancestor paint clip (but not ancestor [RenderBox]
///   hit-test bounds, since the browser still delivers pointer events to the
///   visible DOM element). It is used to decide whether a render object
///   painted later actually covers a platform view.
/// * `rects` are the bounds, in the root coordinate space, of the render
///   objects painted after this platform view (and before the next one) that
///   overlap a platform view and accept pointer events.
typedef _PlatformViewHitTestGroup = ({int viewId, Rect platformViewRect, List<Rect> rects});

// Whether pointer events can reach [node]'s children.
bool _hitTestsChildrenFor(RenderObject node) {
  return switch (node) {
    RenderIgnorePointer() => !node.ignoring,
    RenderAbsorbPointer() => !node.absorbing,
    _ => true,
  };
}

// Whether [node] overrides [RenderBox.hitTest] to hit-test its children
// without first checking `size.contains(position)`.
bool _hitTestsChildrenOutsideBoundsFor(RenderBox node) {
  return switch (node) {
    RenderTransform() || RenderFractionalTranslation() || RenderFollowerLayer() => true,
    _ => false,
  };
}

// Whether [transform] is finite and invertible both in 3D (matching
// RenderTransform.paint and Matrix4.zero() skip cases) and in its 2D
// perspective-removed projection (matching BoxHitTestResult.addWithPaintTransform).
bool _hasInvertiblePaintTransform(Matrix4 transform) {
  final double det = transform.determinant();
  if (det == 0.0 || !det.isFinite) {
    return false;
  }
  final Float64List s = transform.storage;
  final double det2d =
      s[0] * (s[5] * s[15] - s[13] * s[7]) -
      s[4] * (s[1] * s[15] - s[13] * s[3]) +
      s[12] * (s[1] * s[7] - s[5] * s[3]);
  return det2d != 0.0 && det2d.isFinite;
}

// Intersects [currentClip] with [localClip] transformed by [transform].
//
// Empty local rects short-circuit to [Rect.zero] before transforming: rotating
// a degenerate zero-width or zero-height rect (such as Size(0, 100)) yields a
// diagonal segment whose axis-aligned bounding box inflates into a non-empty
// rect.
Rect _intersectLocalClip(Rect? currentClip, Matrix4 transform, Rect localClip) {
  if (localClip.isEmpty) {
    return Rect.zero;
  }
  final Rect globalClip = MatrixUtils.transformRect(transform, localClip);
  return currentClip == null ? globalClip : currentClip.intersect(globalClip);
}

// Flattens [groups] into [viewId, rectCount, left0, top0, right0, bottom0, ...].
Float64List _encodeHitTestRegionGroups(List<_PlatformViewHitTestGroup> groups) {
  var totalFloats = 0;
  for (final group in groups) {
    totalFloats += 2 + group.rects.length * 4;
  }
  final payload = Float64List(totalFloats);
  var index = 0;
  for (final group in groups) {
    payload[index++] = group.viewId.toDouble();
    payload[index++] = group.rects.length.toDouble();
    for (final Rect rect in group.rects) {
      payload[index++] = rect.left;
      payload[index++] = rect.top;
      payload[index++] = rect.right;
      payload[index++] = rect.bottom;
    }
  }
  return payload;
}

/// Walks the render tree rooted at [root] in child order (an approximation of
/// paint order; see below) and encodes the bounding rectangles of render
/// objects that paint on top of one or more [PlatformViewRenderBox] instances
/// and claim pointer events.
///
/// The rectangles are in [root]'s coordinate space, which is physical pixels
/// when [root] is a [RenderView].
///
/// On the web, a platform view is a DOM element that sits on top of (or
/// between) Flutter's canvases, so the browser routes pointer events over it
/// to the platform view rather than to Flutter, even where Flutter paints a
/// widget (for example, a button or a dialog) over it. The regions returned
/// here tell the engine where Flutter content that wants pointer events covers
/// a platform view, so that the engine can claim those events for Flutter.
///
/// ## How the regions are collected
///
/// * The walk follows [RenderObject.visitChildren] and treats anything visited
///   after a platform view as painting on top of it. Child order matches paint
///   order for most render objects, but not all: for example, viewports may
///   paint their slivers in reverse order, and [RenderIndexedStack] lays out
///   (and so is visited for) children that it does not paint. Such render
///   objects are not handled specially yet, so regions under them may be
///   missing or spurious.
/// * Each child's transform is computed with [RenderObject.applyPaintTransform],
///   so the rectangles are in the same coordinate space as the root (physical
///   pixels when [root] is a [RenderView]). Two clips are tracked separately:
///   * A paint clip accumulated from [RenderObject.describeApproximatePaintClip],
///     which clips both platform views and claimed Flutter rectangles.
///   * A hit-test clip accumulated from each ancestor [RenderBox]'s bounds,
///     matching [RenderBox.hitTest]'s `size.contains(position)` check. This
///     clips claimed Flutter rectangles (so content overflowing a non-clipping
///     ancestor such as a [RenderStack] with [Clip.none] does not claim outside
///     the area that can actually receive pointer events), except for render
///     boxes that override [RenderBox.hitTest] to hit-test children outside
///     their own bounds ([RenderTransform], [RenderFractionalTranslation], and
///     [RenderFollowerLayer]). It does not clip platform views, because an
///     overflowing platform view DOM element still receives pointer events from
///     the browser unless visually clipped.
/// * Subtrees that cannot be painted or receive pointer events are skipped:
///   offstage subtrees ([RenderOffstage]), render boxes that have never been
///   laid out, and subtrees with singular or non-finite paint transforms are
///   not visited at all. For render objects handled by top-level dispatch that
///   block pointer events from reaching their children — an ignoring
///   [RenderIgnorePointer] or an absorbing [RenderAbsorbPointer] — no
///   descendant claims a region. Such a render object may still claim its own
///   bounds, and a platform view in its subtree still starts a group, because
///   the browser still delivers pointer events to the platform view.
/// * A render box claims its bounds if it is an absorbing
///   [RenderAbsorbPointer], or if [RenderBox.hitTestSelf] returns true at its
///   center. An absorbing [RenderAbsorbPointer] claims its bounds after its
///   subtree has been visited (its subtree is still visited, as described
///   above, so that platform views inside it start their own groups), so its
///   claim covers any platform view inside it. Boxes that only forward hits to
///   their children do not claim a region themselves; their children are
///   visited instead.
/// * A claimed rectangle is kept only if it is non-empty after clipping and
///   overlaps at least one platform view painted before it. It is attributed
///   to the most recently painted platform view (even if it only overlaps an
///   earlier one), because that is the platform view directly beneath it in
///   paint order.
/// * Platform views whose [PlatformViewRenderBox.hitTestSelf] returns false
///   (such as [PlatformViewHitTestBehavior.transparent] platform views) do not
///   receive pointer events, so they are skipped and do not start a group.
/// * Platform views themselves are leaves of the walk; their children (if any)
///   are not visited.
///
/// ## Encoding
///
/// The groups are flattened into a single [Float64List] so the payload can be
/// handed to the engine without allocating an object per rectangle. Groups
/// appear in the order the walk visits their platform views, and each group is
/// encoded as:
///
/// ```ascii
/// [viewId, rectCount, left0, top0, right0, bottom0, ..., leftN, topN, rightN, bottomN]
/// ```
///
/// That is, two values (the platform view ID and the number of rectangles
/// that follow) and then four values (left, top, right, bottom) per rectangle.
/// A group with `rectCount == 0` means the platform view is present but no
/// Flutter content claims pointer events on top of it.
///
/// Returns `null` if no non-transparent [PlatformViewRenderBox] with a
/// non-empty size is encountered during the walk.
@internal
Float64List? computeHitTestRegions(RenderObject root) {
  final groups = <_PlatformViewHitTestGroup>[];

  // Records [globalBounds] as a hit-test region if, after clipping, it covers
  // a platform view that has already been painted.
  void addClaimedRect(Rect globalBounds, Rect? paintClip, Rect? hitClip) {
    var claimedRect = globalBounds;
    if (paintClip != null) {
      claimedRect = claimedRect.intersect(paintClip);
    }
    if (hitClip != null) {
      claimedRect = claimedRect.intersect(hitClip);
    }
    if (!claimedRect.isFinite || claimedRect.isEmpty) {
      return;
    }
    // Only content that covers a platform view needs a region; everywhere
    // else Flutter already receives the pointer events.
    for (final group in groups) {
      final Rect platformViewRect = group.platformViewRect;
      if (platformViewRect.isFinite &&
          !platformViewRect.isEmpty &&
          claimedRect.overlaps(platformViewRect)) {
        // Attribute the region to the topmost platform view painted so far.
        groups.last.rects.add(claimedRect);
        return;
      }
    }
  }

  // Visits [node] and its descendants in child order (see above). [transform] maps
  // [node]'s local coordinates to the root's, [paintClip] is the accumulated
  // paint clip in root coordinates (or null if unclipped), [hitClip] is the
  // accumulated RenderBox hit-test bounds clip from ancestors in root
  // coordinates (or null if none), and [canClaim] is false when pointer events
  // cannot reach [node] because an ancestor blocks hits to its children (see
  // [_hitTestsChildrenFor]).
  void visit(
    RenderObject node,
    Matrix4 transform,
    Rect? paintClip,
    Rect? hitClip, {
    required bool canClaim,
  }) {
    // Offstage subtrees and boxes that have never been laid out are neither
    // painted nor hit tested, and computing clips or transforms may read size.
    if ((node is RenderOffstage && node.offstage) || (node is RenderBox && !node.hasSize)) {
      return;
    }

    if (!_hasInvertiblePaintTransform(transform)) {
      return;
    }

    // A non-transparent platform view starts a new group. Everything visited
    // after this point paints on top of it. Platform views that do not hit-test
    // themselves (such as PlatformViewHitTestBehavior.transparent views) do not
    // receive pointer events and are skipped.
    //
    // Only [paintClip] applies to platform views, not [hitClip]: a platform
    // view overflowing a non-clipping RenderBox ancestor (such as an
    // OverflowBox or Stack with Clip.none) is still visible as a DOM element
    // and receives browser pointer events outside that ancestor's bounds.
    if (node is PlatformViewRenderBox) {
      // ignore: invalid_use_of_protected_member
      if (!node.hitTestSelf(Offset.zero)) {
        return;
      }
      if (!node.size.isEmpty) {
        Rect platformViewRect = MatrixUtils.transformRect(transform, Offset.zero & node.size);
        if (!platformViewRect.isFinite || platformViewRect.isEmpty) {
          return;
        }
        if (paintClip != null) {
          platformViewRect = platformViewRect.intersect(paintClip);
        }
        groups.add((
          viewId: node.controller.viewId,
          platformViewRect: platformViewRect,
          rects: <Rect>[],
        ));
      }
      return;
    }

    // Nothing can cover a platform view until one has been painted, and
    // render objects that pointer events cannot reach never claim a region.
    // An absorbing AbsorbPointer claims its bounds after its subtree has been
    // visited (see below), so it is skipped here.
    Rect? globalBounds;
    if (groups.isNotEmpty &&
        canClaim &&
        node is RenderBox &&
        node is! RenderAbsorbPointer &&
        !node.size.isEmpty &&
        // ignore: invalid_use_of_protected_member
        node.hitTestSelf(node.size.center(Offset.zero))) {
      globalBounds = MatrixUtils.transformRect(transform, Offset.zero & node.size);
      addClaimedRect(globalBounds, paintClip, hitClip);
    }

    // Pointer events reach [node]'s children only if they reach [node] and
    // [node] passes them on. A render object that stops them from reaching its
    // children (an ignoring RenderIgnorePointer or an absorbing
    // RenderAbsorbPointer) may still claim its own bounds, but nothing in its
    // subtree does.
    final bool childrenCanClaim = canClaim && _hitTestsChildrenFor(node);
    var childHitClip = hitClip;
    bool computedChildHitClip = !childrenCanClaim;
    node.visitChildren((RenderObject child) {
      // Offstage subtrees and boxes that have never been laid out (for
      // example, an overlay entry that has been offstage since it was
      // inserted) are neither painted nor hit tested, and computing clips or
      // transforms may read size.
      if ((child is RenderOffstage && child.offstage) || (child is RenderBox && !child.hasSize)) {
        return;
      }
      if (!computedChildHitClip) {
        computedChildHitClip = true;
        // Standard RenderBox.hitTest checks size.contains(position) before
        // descending into children, so Flutter descendants cannot receive
        // pointer events outside this box's bounds unless this box overrides
        // hitTest to skip that check.
        if (node is RenderBox && !_hitTestsChildrenOutsideBoundsFor(node)) {
          if (node.size.isEmpty) {
            // Avoid transforming an empty size: rotating a degenerate rect such
            // as Size(0, 100) inflates into a non-empty axis-aligned bounding box.
            childHitClip = Rect.zero;
          } else if (globalBounds != null) {
            childHitClip = childHitClip == null
                ? globalBounds
                : childHitClip!.intersect(globalBounds);
          } else {
            childHitClip = _intersectLocalClip(childHitClip, transform, Offset.zero & node.size);
          }
        }
      }
      final Rect? localClip = node.describeApproximatePaintClip(child);
      final Rect? childPaintClip = localClip == null
          ? paintClip
          : _intersectLocalClip(paintClip, transform, localClip);
      final Matrix4 childTransform = transform.clone();
      node.applyPaintTransform(child, childTransform);
      visit(child, childTransform, childPaintClip, childHitClip, canClaim: childrenCanClaim);
    });

    // An absorbing AbsorbPointer absorbs pointer events over its whole bounds,
    // including over any platform view inside it, so it claims its bounds
    // after its subtree has been visited (its subtree claims nothing, because
    // _hitTestsChildrenFor returns false). That way the claim lands in the
    // group of the last platform view painted inside it, if any, and covers
    // that platform view too.
    if (groups.isNotEmpty &&
        canClaim &&
        node is RenderAbsorbPointer &&
        node.absorbing &&
        !node.size.isEmpty) {
      addClaimedRect(
        MatrixUtils.transformRect(transform, Offset.zero & node.size),
        paintClip,
        hitClip,
      );
    }
  }

  visit(root, Matrix4.identity(), null, null, canClaim: true);

  if (groups.isEmpty) {
    return null;
  }

  return _encodeHitTestRegionGroups(groups);
}
