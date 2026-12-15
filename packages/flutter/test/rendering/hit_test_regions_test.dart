// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/_hit_test_regions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'rendering_tester.dart';

/// Gives [child] the stack parent data that places it exactly at [rect].
RenderBox _at(Rect rect, RenderBox child) {
  child.parentData = StackParentData()
    ..left = rect.left
    ..top = rect.top
    ..width = rect.width
    ..height = rect.height;
  return child;
}

RenderStack _stack(List<RenderBox> children, {Clip clipBehavior = Clip.hardEdge}) {
  return RenderStack(
    textDirection: TextDirection.ltr,
    clipBehavior: clipBehavior,
    children: children,
  );
}

RenderConstrainedOverflowBox _overflowBox(Size childSize, RenderBox child) {
  return RenderConstrainedOverflowBox(
    alignment: Alignment.topLeft,
    minWidth: childSize.width,
    maxWidth: childSize.width,
    minHeight: childSize.height,
    maxHeight: childSize.height,
    child: child,
  );
}

PlatformViewRenderBox _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
}) {
  return PlatformViewRenderBox(
    controller: FakePlatformViewController(viewId),
    hitTestBehavior: hitTestBehavior,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

/// A box that fills its (tight) constraints and, when opaque, accepts pointer
/// events everywhere, so it claims its bounds wherever it covers a platform
/// view.
RenderBox _hitTarget({HitTestBehavior behavior = HitTestBehavior.opaque}) {
  return RenderPointerListener(behavior: behavior);
}

/// The payload expected for [groups], given in paint order as
/// `(platformViewId, claimedRects)`: for each group, the ID, the number of
/// rects, and then each rect's left, top, right and bottom multiplied by
/// [scale] (the device pixel ratio).
Float64List _payload(List<(int, List<Rect>)> groups, {double scale = 1.0}) {
  return Float64List.fromList(<double>[
    for (final (int viewId, List<Rect> rects) in groups) ...<double>[
      viewId.toDouble(),
      rects.length.toDouble(),
      for (final Rect rect in rects) ...<double>[
        rect.left * scale,
        rect.top * scale,
        rect.right * scale,
        rect.bottom * scale,
      ],
    ],
  ]);
}

/// A [PlatformViewRenderBox] constructed with [PlatformViewHitTestBehavior.opaque]
/// whose [hitTestSelf] returns false, to verify [computeHitTestRegions] checks
/// [hitTestSelf] rather than a behavior getter.
class _NonHitTestablePlatformViewRenderBox extends PlatformViewRenderBox {
  _NonHitTestablePlatformViewRenderBox({required super.controller})
    : super(
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      );

  @override
  bool hitTestSelf(Offset position) => false;
}

ViewConfiguration _viewConfiguration({double devicePixelRatio = 1.0}) {
  final logicalConstraints = BoxConstraints.tight(const Size(800.0, 600.0));
  return ViewConfiguration(
    logicalConstraints: logicalConstraints,
    physicalConstraints: logicalConstraints * devicePixelRatio,
    devicePixelRatio: devicePixelRatio,
  );
}

class _FakeFlutterView extends Fake implements ui.FlutterView {
  _FakeFlutterView({required this.viewId, this.onRender});

  @override
  final int viewId;

  @override
  ui.PlatformDispatcher get platformDispatcher => ui.PlatformDispatcher.instance;

  @override
  double get devicePixelRatio => 1.0;

  @override
  Size get physicalSize => const Size(800, 600);

  @override
  ui.ViewConstraints get physicalConstraints => ui.ViewConstraints.tight(physicalSize);

  @override
  ui.ViewPadding get padding => FakeViewPadding.zero;

  final void Function(ui.Scene scene)? onRender;

  @override
  void render(ui.Scene scene, {Size? size}) {
    onRender?.call(scene);
  }
}

/// A [TestRenderingFlutterBinding] whose [drawFrame] can skip calling
/// `super.drawFrame()` and drive [RenderView.compositeFrame] directly, to
/// verify that the hit-test region pass runs inside [RenderView.compositeFrame].
class _TestRenderingBinding extends TestRenderingFlutterBinding {
  bool skipSuperDrawFrame = false;

  @override
  void drawFrame() {
    if (skipSuperDrawFrame) {
      rootPipelineOwner.flushLayout();
      rootPipelineOwner.flushCompositingBits();
      rootPipelineOwner.flushPaint();
      for (final RenderView renderView in renderViews) {
        renderView.compositeFrame();
      }
      return;
    }
    super.drawFrame();
  }
}

void main() {
  final binding = _TestRenderingBinding();
  late ViewConfiguration initialConfiguration;
  late bool initialInterceptorsEnabled;

  setUp(() {
    initialInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
    initialConfiguration = binding.renderView.configuration;
    binding.renderView.configuration = _viewConfiguration();
    debugEnableHitTestRegionsOnAllPlatforms = true;
    isAutomaticPointerInterceptorsEnabled = true;
  });

  tearDown(() {
    binding.skipSuperDrawFrame = false;
    binding.phase = EnginePhase.composite;
    // Detach this test's platform views from the root pipeline owner and drop
    // the root view's cached regions.
    binding.renderView.child = null;
    flushHitTestRegions(binding.rootPipelineOwner);
    isAutomaticPointerInterceptorsEnabled = initialInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    binding.renderView.configuration = initialConfiguration;
  });

  /// The payload cached for the root view by the most recent pass.
  Float64List? rootRegions() => debugLastHitTestRegionsFor(binding.rootPipelineOwner);

  /// Runs a full binding frame, which runs the hit-test region pass during
  /// [RenderView.compositeFrame], and returns the payload computed for the root
  /// view.
  Float64List? regionsAfterFrame() {
    binding.pumpCompleteFrame();
    return rootRegions();
  }

  Float64List? regionsFor(RenderBox root) {
    layout(root, phase: EnginePhase.composite);
    return rootRegions();
  }

  void enableTimelineCollection() {
    FlutterTimeline.debugCollectionEnabled = true;
    addTearDown(() {
      FlutterTimeline.debugReset();
      FlutterTimeline.debugCollectionEnabled = false;
    });
  }

  bool isHitTestRegionBlock(TimedBlock block) => block.name.startsWith('HIT TEST REGIONS');

  int hitTestRegionTimelineCount() =>
      FlutterTimeline.debugCollect().timedBlocks.where(isHitTestRegionBlock).length;

  void flushOwner(PipelineOwner owner) {
    owner.flushLayout();
    flushHitTestRegions(owner);
  }

  ({RenderStack root, RenderBox leader}) followerOverPlatformView({
    required Offset leaderOffset,
    required Offset followerOffset,
    required Size size,
  }) {
    final link = LayerLink();
    final RenderBox leader = _at(leaderOffset & size, RenderLeaderLayer(link: link));
    final RenderStack root = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      leader,
      _at(
        Offset.zero & size,
        RenderFollowerLayer(link: link, offset: followerOffset, child: _hitTarget()),
      ),
    ]);
    return (root: root, leader: leader);
  }

  var nextFakeViewId = 100;

  void flushPipeline(PipelineOwner owner) {
    owner.flushLayout();
    owner.flushCompositingBits();
    owner.flushPaint();
  }

  /// Creates a pipeline owner for a view showing [child], adopted by [parent]
  /// (if any) as in a multi-view app.
  PipelineOwner createViewOwner(
    RenderBox child, {
    PipelineOwner? parent,
    VoidCallback? onNeedVisualUpdate,
    void Function(ui.Scene scene)? onRender,
  }) {
    final owner = PipelineOwner(onNeedVisualUpdate: onNeedVisualUpdate);
    parent?.adoptChild(owner);
    final registerWithBinding = parent == binding.rootPipelineOwner;
    final view = RenderView(
      configuration: _viewConfiguration(),
      view: registerWithBinding || onRender != null || onNeedVisualUpdate != null
          ? _FakeFlutterView(viewId: nextFakeViewId++, onRender: onRender)
          : binding.platformDispatcher.views.single,
    );
    owner.rootNode = view;
    if (registerWithBinding) {
      binding.addRenderView(view);
    }
    view.prepareInitialFrame();
    view.child = child;
    addTearDown(() {
      if (registerWithBinding) {
        binding.removeRenderView(view);
      }
      view.child = null;
      owner.rootNode = null;
      view.dispose();
      parent?.dropChild(owner);
      owner.dispose();
    });
    return owner;
  }

  group('gating and delivery', () {
    test('the pass does not run while the flag is off, nor off the web without the debug flag', () {
      enableTimelineCollection();
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      isAutomaticPointerInterceptorsEnabled = false;
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(claim, _hitTarget()),
      ]);
      expect(regionsFor(root), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        isAutomaticPointerInterceptorsEnabled = true;
        expect(regionsAfterFrame(), isNull);
        expect(hitTestRegionTimelineCount(), 0);
      }

      debugEnableHitTestRegionsOnAllPlatforms = true;
      isAutomaticPointerInterceptorsEnabled = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );
      expect(hitTestRegionTimelineCount(), 1);
    });

    test(
      'debugAssertAllRenderVarsUnset reports debugEnableHitTestRegionsOnAllPlatforms left on',
      () {
        debugEnableHitTestRegionsOnAllPlatforms = true;
        expect(
          () => debugAssertAllRenderVarsUnset(
            'leaked',
            debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
          ),
          throwsFlutterError,
        );
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expect(
          debugAssertAllRenderVarsUnset(
            'leaked',
            debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
          ),
          isTrue,
        );
      },
    );

    test('runs during compositeFrame, after building the scene, and not in the paint phase', () {
      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView(
        leaderOffset: const Offset(40, 50),
        followerOffset: followerOffset,
        size: size,
      );

      // Stopping at paint computes no regions, even across a full frame
      // lifecycle.
      layout(root, phase: EnginePhase.paint);
      expect(rootRegions(), isNull);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      // Pumping through composite builds the scene first inside
      // RenderView.compositeFrame (updating the follower layer) and then
      // flushes hit-test regions using that frame's leader position.
      pumpFrame(phase: EnginePhase.composite);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
        ]),
      );

      // Moving the leader and stopping at paint leaves the previous composite
      // payload untouched until composite runs again.
      (leader.parentData! as StackParentData)
        ..left = 120
        ..top = 140;
      root.markNeedsLayout();
      pumpFrame(phase: EnginePhase.paint);
      binding.pumpCompleteFrame();
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
        ]),
      );

      pumpFrame(phase: EnginePhase.composite);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
        ]),
      );
    });

    test('a RendererBinding subclass whose drawFrame skips super.drawFrame still computes regions '
        'during compositeFrame, and the flag takes effect on the next composited frame', () {
      binding.skipSuperDrawFrame = true;
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      layout(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        phase: EnginePhase.composite,
      );
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);

      // Flipping the flag off by itself changes nothing; the next composited
      // frame clears the cached regions.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(rootRegions(), expected);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      // Flipping it back on by itself changes nothing either; the next
      // composited frame computes the regions again.
      isAutomaticPointerInterceptorsEnabled = true;
      expect(rootRegions(), isNull);
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);
    });

    test('RenderView.compositeFrame computes hit-test regions after building the scene and before FlutterView.render', () {
      final regionsAtRender = <Float64List?>[];
      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView(
        leaderOffset: const Offset(40, 50),
        followerOffset: followerOffset,
        size: size,
      );
      late final PipelineOwner owner;
      owner = createViewOwner(
        root,
        onRender: (_) => regionsAtRender.add(debugLastHitTestRegionsFor(owner)),
      );
      final view = owner.rootNode! as RenderView;

      void composite() {
        flushPipeline(owner);
        view.compositeFrame();
      }

      composite();
      // The regions are computed after layer!.buildScene(builder) (so
      // RenderFollowerLayer already has the leader's current-frame transform)
      // and before FlutterView.render(scene).
      final Float64List firstExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
      ]);
      expect(regionsAtRender, <Float64List?>[firstExpected]);
      expect(debugLastHitTestRegionsFor(owner), firstExpected);

      (leader.parentData! as StackParentData)
        ..left = 120
        ..top = 140;
      root.markNeedsLayout();
      composite();
      final Float64List secondExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
      ]);
      expect(regionsAtRender, <Float64List?>[firstExpected, secondExpected]);
      expect(debugLastHitTestRegionsFor(owner), secondExpected);

      // With the flag off, compositeFrame clears the regions before rendering.
      isAutomaticPointerInterceptorsEnabled = false;
      composite();
      expect(regionsAtRender, <Float64List?>[firstExpected, secondExpected, null]);
      expect(debugLastHitTestRegionsFor(owner), isNull);
    });

    test('flushViewHitTestRegions computes only the given view and clears it once its last platform view detaches', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox platformView = _platformView(3);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), platformView),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root);
      final PipelineOwner childOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(4)),
          _at(claim, _hitTarget()),
        ]),
        parent: owner,
      );
      final view = owner.rootNode! as RenderView;

      void flushView() {
        flushPipeline(owner);
        final ui.Scene scene = view.debugLayer!.buildScene(binding.createSceneBuilder());
        try {
          flushViewHitTestRegions(owner, view, scene);
        } finally {
          scene.dispose();
        }
      }

      FlutterTimeline.debugReset();
      flushView();
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (3, <Rect>[claim]),
      ]);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 1);

      root.remove(platformView);
      FlutterTimeline.debugReset();
      flushView();
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test(
      'computes regions while a platform view is attached and clears them after it detaches',
      () {
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);

        // Insert a platform view below the hit target.
        final PlatformViewRenderBox platformView = _platformView(7);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), platformView));
        flushOwner(owner);
        // [viewId, rectCount, left, top, right, bottom]
        expect(
          debugLastHitTestRegionsFor(owner),
          Float64List.fromList(<double>[7, 1, 10, 20, 110, 70]),
        );

        root.remove(platformView);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
      },
    );

    test('flushHitTestRegions recurses from an owner without a render tree', () {
      // In a multi-view app the root pipeline owner has no render tree; each
      // view's child owner tracks its own platform views.
      final root = PipelineOwner();
      addTearDown(root.dispose);
      const claim1 = Rect.fromLTWH(10, 20, 50, 40);
      const claim2 = Rect.fromLTWH(30, 40, 70, 60);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim1, _hitTarget()),
        ]),
        parent: root,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          _at(claim2, _hitTarget()),
        ]),
        parent: root,
      );
      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);
      expect(hasAttachedPlatformViews(root), isFalse);

      root.flushLayout();
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);
      // An owner without a render tree reports its first child's regions.
      expect(debugLastHitTestRegionsFor(root), expected1);

      // With the flag off, the next flush clears every child owner.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
      expect(debugLastHitTestRegionsFor(root), isNull);
    });

    test('flushHitTestRegions and debugLastHitTestRegionsFor reach views two owners down', () {
      final root = PipelineOwner();
      addTearDown(root.dispose);
      final middle = PipelineOwner();
      root.adoptChild(middle);
      addTearDown(() {
        root.dropChild(middle);
        middle.dispose();
      });
      const claim = Rect.fromLTWH(10, 20, 50, 40);
      final PipelineOwner leaf = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        parent: middle,
      );
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      expect(hasAttachedPlatformViews(root), isFalse);
      expect(hasAttachedPlatformViews(middle), isFalse);
      expect(hasAttachedPlatformViews(leaf), isTrue);

      root.flushLayout();
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(leaf), expected);
      expect(debugLastHitTestRegionsFor(middle), expected);
      expect(debugLastHitTestRegionsFor(root), expected);

      isAutomaticPointerInterceptorsEnabled = false;
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(leaf), isNull);
      expect(debugLastHitTestRegionsFor(root), isNull);
    });

    test('IgnorePointer and AbsorbPointer request visual updates only from the owner their '
        'platform views are attached to, and not while detached', () {
      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final parentIgnorer = RenderIgnorePointer(ignoring: false);
      final parentAbsorber = RenderAbsorbPointer(absorbing: false);
      final childIgnorer = RenderIgnorePointer(ignoring: false);
      final childAbsorber = RenderAbsorbPointer(absorbing: false);
      parent.rootNode = _stack(<RenderBox>[parentIgnorer, parentAbsorber]);
      child.rootNode = _stack(<RenderBox>[_platformView(1), childIgnorer, childAbsorber]);
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isTrue);

      // The parent owner's platform views are all in its child owner, so
      // nothing it owns can cover one.
      parentUpdates = 0;
      childUpdates = 0;
      parentIgnorer.ignoring = true;
      parentAbsorber.absorbing = true;
      expect((parentUpdates, childUpdates), (0, 0));

      childIgnorer.ignoring = true;
      childAbsorber.absorbing = true;
      expect((parentUpdates, childUpdates), (0, 2));

      // Moved out of the child owner, the same render objects request nothing.
      final childStack = child.rootNode! as RenderStack;
      childStack.remove(childIgnorer);
      childStack.remove(childAbsorber);
      expect(childIgnorer.owner, isNull);
      childUpdates = 0;
      childIgnorer.ignoring = false;
      childAbsorber.absorbing = false;
      expect((parentUpdates, childUpdates), (0, 0));
    });

    test('changing IgnorePointer.ignoring or AbsorbPointer.absorbing requests a visual update '
        'only while the pass can run', () {
      var visualUpdates = 0;
      final owner = PipelineOwner(onNeedVisualUpdate: () => visualUpdates += 1);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final PlatformViewRenderBox platformView = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[platformView, ignorer, absorber]);
      owner.rootNode = root;
      addTearDown(() {
        owner.rootNode = null;
        owner.dispose();
      });
      // Without semantics, nothing else asks for a frame when these change.
      expect(owner.semanticsOwner, isNull);
      expect(hasAttachedPlatformViews(owner), isTrue);

      void toggleBoth() {
        ignorer.ignoring = !ignorer.ignoring;
        absorber.absorbing = !absorber.absorbing;
      }

      visualUpdates = 0;
      toggleBoth();
      expect(visualUpdates, 2);
      toggleBoth();
      expect(visualUpdates, 4);

      // Setting the current values again requests nothing.
      visualUpdates = 0;
      expect(ignorer.ignoring, isFalse);
      expect(absorber.absorbing, isFalse);
      ignorer.ignoring = false;
      absorber.absorbing = false;
      expect(visualUpdates, 0);

      // Not while the flag is off.
      isAutomaticPointerInterceptorsEnabled = false;
      toggleBoth();
      expect(visualUpdates, 0);
      isAutomaticPointerInterceptorsEnabled = true;

      // Not off the web without the debug flag.
      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        toggleBoth();
        expect(visualUpdates, 0);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      // Not while the only platform view is transparent.
      platformView.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(hasAttachedPlatformViews(owner), isFalse);
      visualUpdates = 0;
      toggleBoth();
      expect(visualUpdates, 0);

      platformView.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      visualUpdates = 0;
      toggleBoth();
      expect(visualUpdates, 2);
    });

    test('requestHitTestRegionsUpdate requests a visual update only when enabled, supported, '
        'and owner has attached platform views', () {
      expect(() => requestHitTestRegionsUpdate(null), returnsNormally);

      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final PlatformViewRenderBox pv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final RenderStack childRoot = _stack(<RenderBox>[pv]);
      parent.rootNode = _stack(<RenderBox>[]);
      child.rootNode = childRoot;
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });

      int callAndCount(PipelineOwner target, {required bool isParent}) {
        parentUpdates = 0;
        childUpdates = 0;
        requestHitTestRegionsUpdate(target);
        return isParent ? parentUpdates : childUpdates;
      }

      // Neither owner has an interceptable platform view (parent has none,
      // child only has a transparent one).
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isFalse);
      expect(callAndCount(parent, isParent: true), 0);
      expect(callAndCount(child, isParent: false), 0);

      // Once the child's platform view becomes opaque, only the child owner
      // receives visual updates (parent still has none attached directly).
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isTrue);
      expect(callAndCount(parent, isParent: true), 0);
      expect(childUpdates, 0);
      expect(callAndCount(child, isParent: false), 1);
      expect(parentUpdates, 0);

      // Translucent platform views also count as attached.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expect(callAndCount(child, isParent: false), 1);

      // Feature flag off suppresses visual updates.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(callAndCount(child, isParent: false), 0);
      isAutomaticPointerInterceptorsEnabled = true;

      // Off the web without the debug flag suppresses visual updates.
      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expect(callAndCount(child, isParent: false), 0);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      // Re-enabling everything resumes visual updates.
      expect(callAndCount(child, isParent: false), 1);

      // Switching back to transparent or detaching stops visual updates.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(callAndCount(child, isParent: false), 0);

      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(callAndCount(child, isParent: false), 1);
      childRoot.remove(pv);
      expect(hasAttachedPlatformViews(child), isFalse);
      expect(callAndCount(child, isParent: false), 0);
    });

    test('requestHitTestRegionsUpdate and pointer toggles handle null callbacks, disposed owners, '
        'and re-entrant detaches', () {
      // Owner with onNeedVisualUpdate == null and no manifold.
      final silentOwner = PipelineOwner();
      final silentIgnorer = RenderIgnorePointer(ignoring: false);
      final silentAbsorber = RenderAbsorbPointer(absorbing: false);
      silentOwner.rootNode = _stack(<RenderBox>[_platformView(1), silentIgnorer, silentAbsorber]);
      expect(hasAttachedPlatformViews(silentOwner), isTrue);
      expect(() => requestHitTestRegionsUpdate(silentOwner), returnsNormally);
      expect(() => silentIgnorer.ignoring = true, returnsNormally);
      expect(() => silentAbsorber.absorbing = true, returnsNormally);
      silentOwner.rootNode = null;
      silentOwner.dispose();

      // Rootless and disposed owners never invoke visual updates or throw.
      var disposedUpdates = 0;
      final disposedOwner = PipelineOwner(onNeedVisualUpdate: () => disposedUpdates += 1);
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);
      disposedOwner.dispose();
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);

      // Re-entrant onNeedVisualUpdate during hitTestBehavior transitions sees
      // updated tracking and can safely detach the platform view.
      var reentrantUpdates = 0;
      late final PipelineOwner reentrantOwner;
      final PlatformViewRenderBox pv = _platformView(2);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), pv),
        ignorer,
        absorber,
      ]);
      void Function()? onUpdate;
      reentrantOwner = createViewOwner(
        root,
        onNeedVisualUpdate: () {
          reentrantUpdates += 1;
          onUpdate?.call();
        },
      );
      addTearDown(() => onUpdate = null);

      void flushClean() => flushPipeline(reentrantOwner);

      flushClean();
      bool? trackedDuringTransparentCallback;
      onUpdate = () {
        onUpdate = null;
        trackedDuringTransparentCallback = hasAttachedPlatformViews(reentrantOwner);
        root.remove(pv);
      };
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(trackedDuringTransparentCallback, isFalse);
      expect(attachedPlatformViewsFor(reentrantOwner), isEmpty);

      // Reattach as transparent, flush clean, transition to opaque, and detach
      // re-entrantly inside onNeedVisualUpdate.
      root.insert(_at(const Rect.fromLTWH(0, 0, 200, 200), pv));
      flushClean();
      expect(hasAttachedPlatformViews(reentrantOwner), isFalse);
      bool? trackedDuringOpaqueCallback;
      onUpdate = () {
        onUpdate = null;
        trackedDuringOpaqueCallback = hasAttachedPlatformViews(reentrantOwner);
        root.remove(pv);
      };
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(trackedDuringOpaqueCallback, isTrue);
      expect(attachedPlatformViewsFor(reentrantOwner), isEmpty);

      // Reattach opaque; detaching inside onNeedVisualUpdate from an
      // IgnorePointer toggle suppresses a re-entrant AbsorbPointer toggle.
      root.insert(_at(const Rect.fromLTWH(0, 0, 200, 200), pv));
      flushClean();
      var ignorerCallbackRan = false;
      int? updatesFromAbsorber;
      onUpdate = () {
        onUpdate = null;
        ignorerCallbackRan = true;
        root.remove(pv);
        final beforeAbsorber = reentrantUpdates;
        absorber.absorbing = true;
        updatesFromAbsorber = reentrantUpdates - beforeAbsorber;
      };
      ignorer.ignoring = true;
      expect(ignorerCallbackRan, isTrue);
      expect(updatesFromAbsorber, 0);
      expect(hasAttachedPlatformViews(reentrantOwner), isFalse);
    });

    test('skips layout and compositingBits phases, and flushes during composite before semantics in later phases', () {
      final SemanticsHandle semantics = binding.ensureSemantics();
      addTearDown(semantics.dispose);
      enableTimelineCollection();

      const firstClaim = Rect.fromLTWH(10, 20, 100, 50);
      const secondClaim = Rect.fromLTWH(40, 60, 100, 50);
      final RenderBox annotatedTarget = _at(
        firstClaim,
        RenderSemanticsAnnotations(
          properties: const SemanticsProperties(label: 'tap', button: true),
          container: true,
          textDirection: TextDirection.ltr,
          child: _hitTarget(),
        ),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        annotatedTarget,
      ]);

      // layout() defaults to EnginePhase.layout.
      layout(root);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      pumpFrame(phase: EnginePhase.compositingBits);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      void expectHitTestInsideCompositeBeforeSemantics() {
        final trackedBlocks = <TimedBlock>[
          for (final TimedBlock block in FlutterTimeline.debugCollect().timedBlocks)
            if (isHitTestRegionBlock(block) ||
                block.name == 'COMPOSITING' ||
                block.name == 'SEMANTICS (root)')
              block,
        ];
        // FlutterTimeline records blocks in finishSync() order, so a block
        // nested inside COMPOSITING finishes before COMPOSITING does.
        expect(
          trackedBlocks
              .map(
                (TimedBlock block) => isHitTestRegionBlock(block) ? 'HIT TEST REGIONS' : block.name,
              )
              .toList(),
          <String>['HIT TEST REGIONS', 'COMPOSITING', 'SEMANTICS (root)'],
        );
        final TimedBlock hitTest = trackedBlocks[0];
        final TimedBlock compositing = trackedBlocks[1];
        final TimedBlock semanticsBlock = trackedBlocks[2];
        expect(hitTest.start, greaterThanOrEqualTo(compositing.start));
        expect(hitTest.end, lessThanOrEqualTo(compositing.end));
        expect(semanticsBlock.start, greaterThanOrEqualTo(compositing.end));
      }

      FlutterTimeline.debugReset();
      pumpFrame(phase: EnginePhase.flushSemantics);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[firstClaim]),
        ]),
      );
      expectHitTestInsideCompositeBeforeSemantics();

      (annotatedTarget.parentData! as StackParentData)
        ..left = secondClaim.left
        ..top = secondClaim.top;
      root.markNeedsLayout();
      FlutterTimeline.debugReset();
      pumpFrame(phase: EnginePhase.sendSemanticsUpdate);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[secondClaim]),
        ]),
      );
      expectHitTestInsideCompositeBeforeSemantics();
    });

    test('transparent platform views are not tracked and skip the pass; '
        'translucent views are tracked', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox transparentPv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), transparentPv),
        _at(claim, _hitTarget()),
      ]);
      FlutterTimeline.debugReset();
      expect(regionsFor(root), isNull);
      expect(transparentPv.hitTest(BoxHitTestResult(), position: Offset.zero), isFalse);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), isEmpty);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isFalse);
      expect(hitTestRegionTimelineCount(), 0);

      final PlatformViewRenderBox translucentPv = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      root.insert(_at(const Rect.fromLTWH(0, 0, 400, 400), translucentPv));
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), <PlatformViewRenderBox>[
        translucentPv,
      ]);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isTrue);
      FlutterTimeline.debugReset();
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[claim]),
        ]),
      );
      final translucentResult = BoxHitTestResult();
      expect(translucentPv.hitTest(translucentResult, position: Offset.zero), isFalse);
      expect(translucentResult.path.map((HitTestEntry entry) => entry.target), <HitTestTarget>[
        translucentPv,
      ]);
      expect(hitTestRegionTimelineCount(), 1);

      // Detaching a transparent view leaves the translucent view registered.
      root.remove(transparentPv);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), <PlatformViewRenderBox>[
        translucentPv,
      ]);

      root.remove(translucentPv);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), isEmpty);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isFalse);
    });

    test(
      'toggling PlatformViewRenderBox.hitTestBehavior dynamically updates tracking and regions',
      () {
        enableTimelineCollection();

        const claim = Rect.fromLTWH(10, 20, 100, 50);
        final PlatformViewRenderBox pv1 = _platformView(1);
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim, _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        final Float64List expected1 = _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(debugLastHitTestRegionsFor(owner), expected1);
        expect(hitTestRegionTimelineCount(), 1);

        // Switching to transparent unregisters the view, clears the regions, and
        // skips the walk on this and subsequent flushes.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        final transparentResult = BoxHitTestResult();
        expect(pv1.hitTest(transparentResult, position: Offset.zero), isFalse);
        expect(transparentResult.path, isEmpty);
        expect(attachedPlatformViewsFor(owner), isEmpty);
        expect(hasAttachedPlatformViews(owner), isFalse);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
        expect(hitTestRegionTimelineCount(), 0);

        // Switching back to opaque re-registers the view and resumes the walk.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        expect(hasAttachedPlatformViews(owner), isTrue);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected1);
        expect(hitTestRegionTimelineCount(), 1);

        // Switching between opaque and translucent (and setting the same value)
        // keeps the view registered once.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
        final translucentResult = BoxHitTestResult();
        expect(pv1.hitTest(translucentResult, position: Offset.zero), isFalse);
        expect(translucentResult.path.map((HitTestEntry entry) => entry.target), <HitTestTarget>[
          pv1,
        ]);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);

        // Multiple attached views are tracked independently by identity.
        final PlatformViewRenderBox pv2 = _platformView(2);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv2));
        expect(attachedPlatformViewsFor(owner).toSet(), <PlatformViewRenderBox>{pv1, pv2});

        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);
        root.remove(pv1);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);

        // Mutating hitTestBehavior while detached does not re-register or throw.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);

        root.remove(pv2);
        expect(attachedPlatformViewsFor(owner), isEmpty);
        expect(hasAttachedPlatformViews(owner), isFalse);
      },
    );

    test('detaching, mutating hitTestBehavior, and reattaching across pipeline owners keeps tracking accurate', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(5);
      final RenderStack root1 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv),
        _at(claim, _hitTarget()),
      ]);
      final RenderStack root2 = _stack(<RenderBox>[_at(claim, _hitTarget())]);
      final PipelineOwner owner1 = createViewOwner(root1);
      final PipelineOwner owner2 = createViewOwner(root2);

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (5, <Rect>[claim]),
      ]);
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv]);
      expect(attachedPlatformViewsFor(owner2), isEmpty);
      expect(hasAttachedPlatformViews(owner1), isTrue);
      expect(hasAttachedPlatformViews(owner2), isFalse);
      flushOwner(owner1);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      // Opaque -> detach -> mutate to transparent while detached -> attach to owner2.
      root1.remove(pv);
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      expect(attachedPlatformViewsFor(owner2), isEmpty);

      FlutterTimeline.debugReset();
      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Transparent -> detach -> mutate to opaque while detached -> reattach to owner1.
      root2.remove(pv);
      expect(attachedPlatformViewsFor(owner2), isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      root1.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv]);
      expect(attachedPlatformViewsFor(owner2), isEmpty);

      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), expected);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      // Direct reparenting while opaque transfers tracking from owner1 to owner2.
      root1.remove(pv);
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      expect(attachedPlatformViewsFor(owner2), <PlatformViewRenderBox>[pv]);
      expect(hasAttachedPlatformViews(owner1), isFalse);
      expect(hasAttachedPlatformViews(owner2), isTrue);

      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected);
    });

    test(
      'RenderAndroidView tracking and hit-test regions follow construction and behavior toggles',
      () {
        enableTimelineCollection();

        const claim = Rect.fromLTWH(10, 20, 100, 50);
        final transparentView = RenderAndroidView(
          viewController: FakeAndroidViewController(11),
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
        final opaqueView = RenderAndroidView(
          viewController: FakeAndroidViewController(12),
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
        addTearDown(() {
          transparentView.dispose();
          opaqueView.dispose();
        });

        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), transparentView),
          _at(claim, _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        // Constructed transparent (despite RenderAndroidView setting
        // hitTestBehavior twice before attach): excluded on attach and skips walk.
        expect(attachedPlatformViewsFor(owner), isEmpty);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
        expect(hitTestRegionTimelineCount(), 0);

        // Toggle transparent -> opaque -> translucent -> transparent while attached.
        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[transparentView]);
        final Float64List expected11 = _payload(<(int, List<Rect>)>[
          (11, <Rect>[claim]),
        ]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected11);

        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[transparentView]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected11);

        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), isEmpty);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);

        // Detaching while transparent does not assert; attaching an opaque
        // RenderAndroidView registers it once and computes its regions.
        root.remove(transparentView);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), opaqueView));
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[opaqueView]);
        final Float64List expected12 = _payload(<(int, List<Rect>)>[
          (12, <Rect>[claim]),
        ]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected12);

        root.remove(opaqueView);
        expect(attachedPlatformViewsFor(owner), isEmpty);
      },
    );

    test('platform view registration and flushViewHitTestRegions enforce their invariants, '
        'and a view without an owner is skipped', () {
      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim, _hitTarget()),
        ]),
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim, _hitTarget()),
        ]),
      );
      final view2 = owner2.rootNode! as RenderView;
      flushPipeline(owner2);

      expect(hasAttachedPlatformViews(null), isFalse);

      // flushViewHitTestRegions rejects a RenderView owned by a different owner.
      final ui.Scene scene2 = view2.debugLayer!.buildScene(binding.createSceneBuilder());
      try {
        expect(() => flushViewHitTestRegions(owner1, view2, scene2), throwsAssertionError);
      } finally {
        scene2.dispose();
      }

      // Duplicate registration and unmatched unregistration fail assertions and
      // leave each owner's tracking as it was.
      expect(() => registerAttachedPlatformView(owner1, pv1), throwsAssertionError);
      expect(() => unregisterAttachedPlatformView(owner1, pv2), throwsAssertionError);
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv1]);
      expect(attachedPlatformViewsFor(owner2), <PlatformViewRenderBox>[pv2]);

      // A standalone view that is later detached from its owner.
      var standaloneRenders = 0;
      final PlatformViewRenderBox standalonePv = _platformView(9);
      final PipelineOwner standaloneOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), standalonePv),
          _at(claim, _hitTarget()),
        ]),
        onRender: (_) => standaloneRenders += 1,
      );
      final standaloneView = standaloneOwner.rootNode! as RenderView;
      flushPipeline(standaloneOwner);
      standaloneView.compositeFrame();
      expect(
        debugLastHitTestRegionsFor(standaloneOwner),
        _payload(<(int, List<Rect>)>[
          (9, <Rect>[claim]),
        ]),
      );
      expect(standaloneRenders, 1);

      // Detach the RenderView (and its platform view) from standaloneOwner.
      standaloneView.child = null;
      standaloneOwner.rootNode = null;
      expect(attachedPlatformViewsFor(standaloneOwner), isEmpty);
      expect(standaloneView.owner, isNull);

      // Flushing a view without an owner does nothing.
      final ui.Scene detachedScene = standaloneView.debugLayer!.buildScene(
        binding.createSceneBuilder(),
      );
      try {
        expect(() => flushViewHitTestRegions(null, standaloneView, detachedScene), returnsNormally);
      } finally {
        detachedScene.dispose();
      }

      // compositeFrame on a detached RenderView still renders.
      standaloneView.compositeFrame();
      expect(standaloneRenders, 2);
    });

    test('multi-view compositeFrame flushes each view independently when platform views toggle between transparent and opaque', () {
      const claim1 = Rect.fromLTWH(10, 20, 60, 40);
      const claim2 = Rect.fromLTWH(30, 50, 70, 50);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim1, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );

      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);

      // Frame 1: view1 is transparent (skipped), view2 is opaque (flushed).
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // Swap behaviors between the two views in the same frame: view1 starts
      // reporting while view2 is cleared.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
    });
  });

  group('when the flag is already on before setUp', () {
    late bool initialGroupInterceptorsEnabled;

    setUpAll(() {
      initialGroupInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });

    tearDownAll(() {
      final bool restored = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = initialGroupInterceptorsEnabled;
      // tearDown restored the value the test started with, not a hardcoded
      // false.
      expect(restored, isTrue);
    });

    test('toggling the flag clears and restores every view on the next composited frame', () {
      const claim1 = Rect.fromLTWH(10, 20, 50, 40);
      const claim2 = Rect.fromLTWH(30, 40, 70, 60);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim1, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);

      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // true -> false: nothing changes until a frame is composited.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      // false -> true: a frame that stops at paint does not compute them.
      isAutomaticPointerInterceptorsEnabled = true;
      binding.phase = EnginePhase.paint;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      binding.phase = EnginePhase.composite;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // Leave the flag off so that tearDown has something to restore.
      isAutomaticPointerInterceptorsEnabled = false;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
    });
  });

  group('geometry', () {
    test('only content painted after and over a platform view claims, in physical pixels', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      const overPlatformView = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 20, 80, 40), _hitTarget()), // Painted below it.
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(overPlatformView, _hitTarget()),
          _at(const Rect.fromLTWH(400, 400, 50, 50), _hitTarget()), // Beside it.
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overPlatformView]),
        ], scale: 2.0),
      );
    });

    test(
      'claims are transformed and clipped by ancestors, but not clipped to the platform view',
      () {
        // Sent whole even though it overhangs the platform view; the engine may
        // clip it.
        const overhangingClaim = Rect.fromLTWH(0, 0, 300, 300);
        final Float64List? regions = regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(100, 100, 50, 50), _platformView(1)),
            _at(overhangingClaim, _hitTarget()),
            // A 60x60 clip at (100, 100) around a 60x60 box translated by
            // (30, 30): only (130, 130)-(160, 160) remains visible.
            _at(
              const Rect.fromLTWH(100, 100, 60, 60),
              RenderClipRect(
                child: RenderTransform(
                  transform: Matrix4.translationValues(30, 30, 0),
                  child: _hitTarget(),
                ),
              ),
            ),
          ]),
        );
        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[overhangingClaim, const Rect.fromLTRB(130, 130, 160, 160)]),
          ]),
        );
      },
    );

    test('content clipped away entirely neither claims nor counts as a covered platform view', () {
      // Translates [child] out of its parent's bounds and clips it away.
      RenderBox clippedAway(RenderBox child) => RenderClipRect(
        child: RenderTransform(transform: Matrix4.translationValues(200, 200, 0), child: child),
      );
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          // Would be at (200, 200)-(250, 250) without the clip.
          _at(const Rect.fromLTWH(0, 0, 50, 50), clippedAway(_platformView(1))),
          _at(const Rect.fromLTWH(210, 210, 50, 50), _hitTarget()),
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          // Would be at (210, 210)-(260, 260), over platform view 2, without
          // the clip.
          _at(const Rect.fromLTWH(10, 10, 50, 50), clippedAway(_hitTarget())),
        ]),
      );
      expect(regions, _payload(<(int, List<Rect>)>[(1, <Rect>[]), (2, <Rect>[])]));
    });

    test('empty platform views start no group and empty boxes claim nothing', () {
      final RenderStack root = _stack(<RenderBox>[
        _at(Rect.zero, _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 100, 50), _hitTarget()),
      ]);
      expect(regionsFor(root), isNull);

      root
        ..add(_at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)))
        ..add(_at(const Rect.fromLTWH(50, 50, 0, 0), _hitTarget()));
      expect(regionsAfterFrame(), _payload(<(int, List<Rect>)>[(2, <Rect>[])]));
    });

    test('boxes scaled to zero or only touching a platform view edge claim nothing', () {
      const pvRect = Rect.fromLTRB(100, 100, 300, 300);
      const claim = Rect.fromLTWH(120, 120, 80, 40);
      final RenderStack root = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        // Non-empty boxes over the platform view collapsed by zero-scale or
        // singular 2D transforms.
        _at(
          claim,
          RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _hitTarget()),
        ),
        _at(
          claim,
          RenderTransform(transform: Matrix4.diagonal3Values(1, 0, 1), child: _hitTarget()),
        ),
        _at(
          claim,
          RenderTransform(
            transform: Matrix4(1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1),
            child: _hitTarget(),
          ),
        ),
        _at(
          claim,
          RenderTransform(
            transform: Matrix4(0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 0, 1),
            child: _hitTarget(),
          ),
        ),
        // Boxes sharing an exact edge or corner with pvRect, without interior overlap.
        _at(const Rect.fromLTRB(50, 100, 100, 300), _hitTarget()),
        _at(const Rect.fromLTRB(100, 50, 300, 100), _hitTarget()),
        _at(const Rect.fromLTRB(300, 100, 350, 300), _hitTarget()),
        _at(const Rect.fromLTRB(100, 300, 300, 350), _hitTarget()),
        _at(const Rect.fromLTRB(300, 300, 350, 350), _hitTarget()),
      ]);
      expect(regionsFor(root), _payload(<(int, List<Rect>)>[(1, <Rect>[])]));

      const onePixelOverlap = Rect.fromLTRB(299, 299, 350, 350);
      root.add(_at(onePixelOverlap, _hitTarget()));
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[onePixelOverlap]),
        ]),
      );

      // Zero-scaled or Matrix4.zero() platform views alone start no group.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              pvRect,
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _platformView(1)),
            ),
            _at(pvRect, RenderTransform(transform: Matrix4.zero(), child: _platformView(2))),
          ]),
        ),
        isNull,
      );

      // A zero-scaled platform view between PV1 and a later overlapping box
      // starts no group, so the box remains attributed to PV1.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(pvRect, _platformView(1)),
            _at(
              pvRect,
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _platformView(2)),
            ),
            _at(claim, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );

      // An unlaid-out root RenderClipRect returns null without throwing inside
      // describeApproximatePaintClip.
      final PlatformViewRenderBox laidOutPv = _platformView(1);
      layout(laidOutPv);
      binding.renderView.child = null;
      final unlaidOutRoot = RenderClipRect(child: laidOutPv);
      final unlaidOutOwner = PipelineOwner()..rootNode = unlaidOutRoot;
      addTearDown(() {
        unlaidOutOwner.rootNode = null;
        unlaidOutRoot.child = null;
        unlaidOutOwner.dispose();
      });
      flushHitTestRegions(unlaidOutOwner);
      expect(debugLastHitTestRegionsFor(unlaidOutOwner), isNull);
    });

    test('claims are grouped under the platform view painted most recently before them', () {
      // Platform view 1 under a modal barrier and a dialog that contains
      // platform view 2.
      const buttonOverPv1 = Rect.fromLTWH(20, 30, 80, 40);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      const dialogHeader = Rect.fromLTWH(100, 100, 200, 40);
      const buttonOverPv2 = Rect.fromLTWH(120, 160, 50, 30);
      // Painted after platform view 2 but only overlaps platform view 1; it is
      // still grouped under platform view 2, which is directly beneath it in
      // paint order.
      const onlyOverPv1 = Rect.fromLTWH(320, 20, 40, 40);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(buttonOverPv1, _hitTarget()),
          _at(barrier, _hitTarget()),
          _at(dialogHeader, _hitTarget()),
          _at(const Rect.fromLTWH(100, 140, 200, 200), _platformView(2)),
          _at(buttonOverPv2, _hitTarget()),
          _at(onlyOverPv1, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[buttonOverPv1, barrier, dialogHeader]),
          (2, <Rect>[buttonOverPv2, onlyOverPv1]),
        ]),
      );
    });

    test('claims are clipped to ancestor RenderBox hit bounds even without a paint clip', () {
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          // Non-clipping stack at (20, 20)-(120, 120): partial overflows clip
          // to the stack's bounds; children completely outside claim nothing.
          _at(
            const Rect.fromLTWH(20, 20, 100, 100),
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(60, 10, 100, 40), _hitTarget()),
              _at(const Rect.fromLTWH(130, 10, 50, 40), _hitTarget()),
              _at(const Rect.fromLTWH(50, 60, 100, 80), RenderAbsorbPointer()),
              _at(const Rect.fromLTWH(130, 60, 50, 40), RenderAbsorbPointer()),
            ], clipBehavior: Clip.none),
          ),
          // OverflowBox at (20, 200)-(100, 280) with a 160x80 child.
          _at(
            const Rect.fromLTWH(20, 200, 80, 80),
            _overflowBox(const Size(160, 80), _hitTarget()),
          ),
          // OverflowBox at (20, 300)-(100, 360) with a 160x60 AbsorbPointer.
          _at(
            const Rect.fromLTWH(20, 300, 80, 60),
            _overflowBox(const Size(160, 60), RenderAbsorbPointer()),
          ),
          // OverflowBox at (220, 200)-(280, 260) whose child is shifted
          // completely outside the box at (320, 200)-(370, 260).
          _at(
            const Rect.fromLTWH(220, 200, 60, 60),
            _overflowBox(
              const Size(150, 60),
              RenderPadding(padding: const EdgeInsets.only(left: 100), child: _hitTarget()),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (
            1,
            <Rect>[
              const Rect.fromLTRB(80, 30, 120, 70),
              const Rect.fromLTRB(70, 80, 120, 120),
              const Rect.fromLTRB(20, 200, 100, 280),
              const Rect.fromLTRB(20, 300, 100, 360),
            ],
          ),
        ]),
      );
    });

    test('platform views are clipped only by paint clips, not ancestor RenderBox hit bounds', () {
      const overOverflowingStackPv = Rect.fromLTWH(150, 20, 60, 40);
      const overOverflowingBoxPv = Rect.fromLTWH(150, 170, 60, 40);
      const overVisibleHardClipPv = Rect.fromLTWH(20, 320, 40, 40);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          // Non-clipping stack at (0, 0)-(100, 100): its overflowing platform
          // view is not hit-clipped, while its overflowing Flutter child is.
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 250, 100), _platformView(1)),
              _at(const Rect.fromLTWH(50, 20, 120, 40), _hitTarget()),
            ], clipBehavior: Clip.none),
          ),
          _at(overOverflowingStackPv, _hitTarget()),
          // OverflowBox at (0, 150)-(100, 250): its overflowing platform view
          // is not hit-clipped, so a sibling over the overflow still claims.
          _at(
            const Rect.fromLTWH(0, 150, 100, 100),
            _overflowBox(const Size(250, 100), _platformView(2)),
          ),
          _at(overOverflowingBoxPv, _hitTarget()),
          // Hard-clipped stack at (0, 300)-(100, 400): produces a paint clip,
          // so only the visible portion of the platform view accepts claims.
          _at(
            const Rect.fromLTWH(0, 300, 100, 100),
            _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 250, 100), _platformView(3))]),
          ),
          _at(const Rect.fromLTWH(150, 320, 60, 40), _hitTarget()),
          _at(overVisibleHardClipPv, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(50, 20, 100, 60), overOverflowingStackPv]),
          (2, <Rect>[overOverflowingBoxPv]),
          (3, <Rect>[overVisibleHardClipPv]),
        ]),
      );
    });

    test('RenderTransform, RenderFractionalTranslation, and RenderFollowerLayer do not clip hits '
        'to their own bounds, while enclosing RenderBoxes still do', () {
      final link = LayerLink();
      final RenderBox directTransformTarget = _hitTarget();
      final RenderBox wrappedTransformTarget = _hitTarget();
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
        // Translated outside its own (10, 10)-(60, 50) bounds to (110, 10)-(160, 50).
        _at(
          const Rect.fromLTWH(10, 10, 50, 40),
          RenderTransform(
            transform: Matrix4.translationValues(100, 0, 0),
            child: directTransformTarget,
          ),
        ),
        // Translated by 2x width outside (10, 80)-(60, 120) to (110, 80)-(160, 120).
        _at(
          const Rect.fromLTWH(10, 80, 50, 40),
          RenderFractionalTranslation(translation: const Offset(2.0, 0.0), child: _hitTarget()),
        ),
        // Follower placed at (10, 150)-(60, 190) follows leader at (110, 150) + (20, 10).
        _at(const Rect.fromLTWH(110, 150, 50, 40), RenderLeaderLayer(link: link)),
        _at(
          const Rect.fromLTWH(10, 150, 50, 40),
          RenderFollowerLayer(link: link, offset: const Offset(20, 10), child: _hitTarget()),
        ),
        // Wrapping RenderTransform in a tighter regular RenderBox clips hits
        // to the outer box's bounds, matching RenderBox.hitTest.
        _at(
          const Rect.fromLTWH(10, 230, 60, 40),
          RenderConstrainedBox(
            additionalConstraints: const BoxConstraints.tightFor(width: 60, height: 40),
            child: RenderTransform(
              transform: Matrix4.translationValues(100, 0, 0),
              child: wrappedTransformTarget,
            ),
          ),
        ),
        _at(
          const Rect.fromLTWH(10, 300, 60, 40),
          RenderConstrainedBox(
            additionalConstraints: const BoxConstraints.tightFor(width: 60, height: 40),
            child: RenderTransform(
              transform: Matrix4.translationValues(30, 0, 0),
              child: _hitTarget(),
            ),
          ),
        ),
      ]);

      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (
            1,
            <Rect>[
              const Rect.fromLTWH(110, 10, 50, 40),
              const Rect.fromLTWH(110, 80, 50, 40),
              const Rect.fromLTWH(130, 160, 50, 40),
              const Rect.fromLTRB(40, 300, 70, 340),
            ],
          ),
        ]),
      );

      final directHit = BoxHitTestResult();
      root.hitTest(directHit, position: const Offset(130, 30));
      expect(
        directHit.path.map((HitTestEntry entry) => entry.target),
        contains(directTransformTarget),
      );
      final wrappedHit = BoxHitTestResult();
      root.hitTest(wrappedHit, position: const Offset(130, 250));
      expect(
        wrappedHit.path.map((HitTestEntry entry) => entry.target),
        isNot(contains(wrappedTransformTarget)),
      );
    });

    test('zero-sized RenderBox ancestors block Flutter claims even under rotation, '
        'without clipping overflowing platform views', () {
      // Overflowing Flutter targets under Size.zero and 45-degree rotated
      // Size(0, 100) ancestors cannot be hit-tested and claim nothing.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(const Rect.fromLTWH(50, 50, 0, 0), _overflowBox(const Size(80, 80), _hitTarget())),
            _at(
              const Rect.fromLTWH(50, 150, 0, 0),
              _overflowBox(const Size(80, 80), RenderAbsorbPointer()),
            ),
            _at(
              const Rect.fromLTWH(200, 100, 0, 100),
              RenderTransform(
                transform: Matrix4.rotationZ(math.pi / 4),
                child: RenderConstrainedBox(
                  additionalConstraints: const BoxConstraints.tightFor(width: 0, height: 100),
                  child: _overflowBox(const Size(100, 100), _hitTarget()),
                ),
              ),
            ),
          ]),
        ),
        _payload(<(int, List<Rect>)>[(1, <Rect>[])]),
      );

      // Overflowing platform views under Size.zero and rotated Size(0, 100)
      // ancestors keep their unclipped platformViewRects (only paint clips apply).
      const overZeroBoxPv = Rect.fromLTWH(40, 30, 50, 40);
      const overRotatedZeroWidthPv = Rect.fromLTWH(210, 290, 40, 40);
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(20, 20, 0, 0),
              _overflowBox(const Size(120, 80), _platformView(2)),
            ),
            _at(overZeroBoxPv, _hitTarget()),
            _at(
              const Rect.fromLTWH(200, 200, 0, 100),
              RenderTransform(
                transform: Matrix4.rotationZ(math.pi / 4),
                child: RenderConstrainedBox(
                  additionalConstraints: const BoxConstraints.tightFor(width: 0, height: 100),
                  child: _overflowBox(const Size(120, 120), _platformView(3)),
                ),
              ),
            ),
            _at(overRotatedZeroWidthPv, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[overZeroBoxPv]),
          (3, <Rect>[overRotatedZeroWidthPv]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer wrapping an overflowing platform view clips its own claim '
        'to ancestor hit bounds without clipping the platform view', () {
      const overStackOverflowPv = Rect.fromLTWH(130, 20, 60, 40);
      const overOverflowBoxPv = Rect.fromLTWH(130, 170, 60, 40);
      const overAbsorberChildOverflowPv = Rect.fromLTWH(130, 320, 60, 40);
      final RenderBox outerTargetOverStackPv = _hitTarget();
      final RenderStack root = _stack(<RenderBox>[
        // Non-clipping stack at (0, 0)-(100, 100) containing an overflowing
        // 220x100 AbsorbPointer wrapping PV1.
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 220, 100), RenderAbsorbPointer(child: _platformView(1))),
          ], clipBehavior: Clip.none),
        ),
        _at(overStackOverflowPv, outerTargetOverStackPv),
        // OverflowBox at (0, 150)-(100, 250) containing an overflowing
        // 220x100 AbsorbPointer wrapping PV2.
        _at(
          const Rect.fromLTWH(0, 150, 100, 100),
          _overflowBox(const Size(220, 100), RenderAbsorbPointer(child: _platformView(2))),
        ),
        _at(overOverflowBoxPv, _hitTarget()),
        // 100x100 AbsorbPointer at (0, 300)-(100, 400) wrapping an
        // OverflowBox whose child PV3 overflows to (0, 300)-(220, 400).
        _at(
          const Rect.fromLTWH(0, 300, 100, 100),
          RenderAbsorbPointer(child: _overflowBox(const Size(220, 100), _platformView(3))),
        ),
        _at(overAbsorberChildOverflowPv, _hitTarget()),
      ]);

      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(0, 0, 100, 100), overStackOverflowPv]),
          (2, <Rect>[const Rect.fromLTRB(0, 150, 100, 250), overOverflowBoxPv]),
          (3, <Rect>[const Rect.fromLTRB(0, 300, 100, 400), overAbsorberChildOverflowPv]),
        ]),
      );

      // Matches RenderBox.hitTest: inside (0, 0)-(100, 100) the absorber
      // swallows the hit; over the overflowing PV portion outside the stack,
      // the outer sibling wins, and an uncovered overflow point is not hit.
      expect(root.hitTest(BoxHitTestResult(), position: const Offset(50, 50)), isTrue);
      final outerHit = BoxHitTestResult();
      root.hitTest(outerHit, position: const Offset(150, 40));
      expect(
        outerHit.path.map((HitTestEntry entry) => entry.target),
        contains(outerTargetOverStackPv),
      );
      expect(root.hitTest(BoxHitTestResult(), position: const Offset(150, 80)), isFalse);
    });

    test('RenderClipRect with Clip.none clips Flutter claims to its hit bounds without '
        'paint-clipping platform views', () {
      const overClipNonePv = Rect.fromLTWH(110, 20, 40, 40);
      const overLeftOverflowWithinPaintClip = Rect.fromLTWH(25, 170, 20, 20);
      final RenderBox clipNoneTarget = _hitTarget();
      final RenderStack root = _stack(<RenderBox>[
        // RenderClipRect(Clip.none) at (0, 0)-(100, 100) returns null from
        // describeApproximatePaintClip, so PV1 shifted to (60, 0)-(160, 100)
        // is not paint-clipped, while the identically shifted Flutter target
        // is hit-clipped to (60, 0)-(100, 100).
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          RenderClipRect(
            clipBehavior: Clip.none,
            child: RenderTransform(
              transform: Matrix4.translationValues(60, 0, 0),
              child: _platformView(1),
            ),
          ),
        ),
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          RenderClipRect(
            clipBehavior: Clip.none,
            child: RenderTransform(
              transform: Matrix4.translationValues(60, 0, 0),
              child: clipNoneTarget,
            ),
          ),
        ),
        _at(overClipNonePv, _hitTarget()),
        // Outer hard-clipped RenderClipRect at (0, 150)-(150, 250) sets
        // paintClip on the right (x <= 150); inner Clip.none RenderClipRect
        // shifted to (50, 150)-(200, 250) tightens hitClip on the left
        // (x >= 50). PV2 at (20, 150)-(170, 250) keeps (20, 150)-(150, 250),
        // while the inner Flutter target clips on both sides to (50, 150)-(150, 250).
        _at(
          const Rect.fromLTWH(0, 150, 150, 100),
          RenderClipRect(
            child: RenderTransform(
              transform: Matrix4.translationValues(50, 0, 0),
              child: RenderClipRect(
                clipBehavior: Clip.none,
                child: RenderTransform(
                  transform: Matrix4.translationValues(-30, 0, 0),
                  child: _stack(<RenderBox>[
                    _at(const Rect.fromLTWH(0, 0, 150, 100), _platformView(2)),
                    _at(const Rect.fromLTWH(0, 0, 150, 100), _hitTarget()),
                  ], clipBehavior: Clip.none),
                ),
              ),
            ),
          ),
        ),
        _at(overLeftOverflowWithinPaintClip, _hitTarget()),
        // Outside the outer hard-edge paintClip (x > 150): claims nothing.
        _at(const Rect.fromLTWH(155, 170, 20, 20), _hitTarget()),
      ]);

      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(60, 0, 100, 100), overClipNonePv]),
          (2, <Rect>[const Rect.fromLTRB(50, 150, 150, 250), overLeftOverflowWithinPaintClip]),
        ]),
      );

      final insideClipNoneHit = BoxHitTestResult();
      root.hitTest(insideClipNoneHit, position: const Offset(80, 80));
      expect(
        insideClipNoneHit.path.map((HitTestEntry entry) => entry.target),
        contains(clipNoneTarget),
      );
      final outsideClipNoneHit = BoxHitTestResult();
      root.hitTest(outsideClipNoneHit, position: const Offset(120, 80));
      expect(
        outsideClipNoneHit.path.map((HitTestEntry entry) => entry.target),
        isNot(contains(clipNoneTarget)),
      );
    });

    test(
      'separate paint clips and RenderBox hit bounds scale consistently with devicePixelRatio',
      () {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
        const overOverflowingPv = Rect.fromLTWH(150, 30, 60, 50);
        const overVisibleHardClipPv = Rect.fromLTWH(40, 220, 50, 40);
        final Float64List? regions = regionsFor(
          _stack(<RenderBox>[
            // Non-clipping stack at logical (20, 20)-(120, 120): PV1 overflows to
            // (20, 20)-(240, 120) unclipped, while its overflowing Flutter
            // children clip to (20, 20)-(120, 120).
            _at(
              const Rect.fromLTWH(20, 20, 100, 100),
              _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 220, 100), _platformView(1)),
                _at(const Rect.fromLTWH(60, 10, 100, 40), _hitTarget()),
                _at(const Rect.fromLTWH(50, 60, 100, 60), RenderAbsorbPointer()),
              ], clipBehavior: Clip.none),
            ),
            _at(overOverflowingPv, _hitTarget()),
            // RenderTransform translates a target outside its own logical bounds
            // (20, 40)-(70, 80) onto PV1's overflowing region (140, 40)-(190, 80).
            _at(
              const Rect.fromLTWH(20, 40, 50, 40),
              RenderTransform(transform: Matrix4.translationValues(120, 0, 0), child: _hitTarget()),
            ),
            // Hard-clipped stack at logical (20, 200)-(120, 300): PV2's overflow
            // is paint-clipped, so only the visible sibling claims.
            _at(
              const Rect.fromLTWH(20, 200, 100, 100),
              _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 220, 100), _platformView(2))]),
            ),
            _at(const Rect.fromLTWH(150, 220, 60, 40), _hitTarget()),
            _at(overVisibleHardClipPv, _hitTarget()),
          ]),
        );

        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (
              1,
              <Rect>[
                const Rect.fromLTRB(80, 30, 120, 70),
                const Rect.fromLTRB(70, 80, 120, 120),
                overOverflowingPv,
                const Rect.fromLTWH(140, 40, 50, 40),
              ],
            ),
            (2, <Rect>[overVisibleHardClipPv]),
          ], scale: 2.0),
        );
      },
    );

    test(
      'negative scales preserve RenderBox hit bounds and non-finite transforms skip subtrees',
      () {
        const overMirroredOverflowPv = Rect.fromLTWH(50, 190, 40, 40);
        final RenderBox mirroredTarget = _hitTarget();
        final RenderStack mirroredRoot = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 500, 150), _platformView(1)),
          // Horizontal mirror around local x = 0 at (200, 20)-(300, 120): the
          // inner 100x100 stack maps to (100, 20)-(200, 120) outside the
          // RenderTransform's own layout box, and its overflowing child at local
          // (60, 10)-(160, 50) maps to (40, 30)-(140, 70), hit-clipped to
          // (100, 30)-(140, 70).
          _at(
            const Rect.fromLTWH(200, 20, 100, 100),
            RenderTransform(
              transform: Matrix4.diagonal3Values(-1, 1, 1),
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(60, 10, 100, 40), mirroredTarget),
              ], clipBehavior: Clip.none),
            ),
          ),
          // Mirrored overflowing platform view maps to (40, 180)-(200, 260) while
          // its non-clipping stack maps to (100, 180)-(200, 280); the sibling
          // over the mirrored overflow still claims.
          _at(
            const Rect.fromLTWH(200, 180, 100, 100),
            RenderTransform(
              transform: Matrix4.diagonal3Values(-1, 1, 1),
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 160, 80), _platformView(2)),
              ], clipBehavior: Clip.none),
            ),
          ),
          _at(overMirroredOverflowPv, _hitTarget()),
        ]);

        expect(
          regionsFor(mirroredRoot),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[const Rect.fromLTRB(100, 30, 140, 70)]),
            (2, <Rect>[overMirroredOverflowPv]),
          ]),
        );

        final insideMirroredHit = BoxHitTestResult();
        mirroredRoot.hitTest(insideMirroredHit, position: const Offset(120, 50));
        expect(
          insideMirroredHit.path.map((HitTestEntry entry) => entry.target),
          contains(mirroredTarget),
        );
        final overflowMirroredHit = BoxHitTestResult();
        mirroredRoot.hitTest(overflowMirroredHit, position: const Offset(70, 50));
        expect(
          overflowMirroredHit.path.map((HitTestEntry entry) => entry.target),
          isNot(contains(mirroredTarget)),
        );

        // Non-finite translations skip their subtrees cleanly without producing
        // groups or non-finite claims.
        final RenderStack nonFiniteRoot = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(20, 20, 80, 80),
            RenderTransform(
              transform: Matrix4.translationValues(double.infinity, 0, 0),
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 80, 80), _platformView(2)),
                _at(const Rect.fromLTWH(0, 0, 80, 80), _hitTarget()),
              ], clipBehavior: Clip.none),
            ),
          ),
          _at(
            const Rect.fromLTWH(120, 20, 80, 80),
            RenderTransform(
              transform: Matrix4.translationValues(double.nan, 0, 0),
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 80, 80), _platformView(3)),
                _at(const Rect.fromLTWH(0, 0, 80, 80), _hitTarget()),
              ], clipBehavior: Clip.none),
            ),
          ),
        ]);
        layout(nonFiniteRoot);
        expect(computeHitTestRegions(nonFiniteRoot), _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
      },
    );
  });

  group('claim rules', () {
    test('ignored, translucent and offstage content claims nothing', () {
      const overlay = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(overlay, RenderIgnorePointer(child: _hitTarget())),
          _at(overlay, _hitTarget(behavior: HitTestBehavior.translucent)),
          _at(overlay, RenderOffstage(child: _hitTarget())),
          // Offstage platform views are not painted, so they start no group.
          _at(overlay, RenderOffstage(child: _platformView(2))),
        ]),
      );
      expect(regions, _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
    });

    test(
      'an AbsorbPointer claims its own bounds, instead of its children, only while absorbing',
      () {
        const absorberRect = Rect.fromLTWH(20, 30, 200, 150);
        final absorber = RenderAbsorbPointer(
          absorbing: false,
          child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 15, 60, 40), _hitTarget())]),
        );
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(absorberRect, absorber),
        ]);
        expect(
          regionsFor(root),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[const Rect.fromLTWH(30, 45, 60, 40)]),
          ]),
        );

        // Toggling absorbing marks nothing as needing layout or paint; the next
        // frame's pass still sees the new value.
        absorber.absorbing = true;
        expect(
          regionsAfterFrame(),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[absorberRect]),
          ]),
        );
      },
    );

    test('a platform view inside an ignoring IgnorePointer still starts a group', () {
      // The browser still sends it pointer events, so content painted over it
      // must claim them.
      const overlay = Rect.fromLTWH(25, 35, 100, 60);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 300, 300),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
                _at(const Rect.fromLTWH(10, 10, 80, 80), _hitTarget()), // Ignored.
              ]),
            ),
          ),
          _at(overlay, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlay]),
        ]),
      );

      // A second platform view inside an ignoring IgnorePointer over PV1 still
      // starts group 2; toggling ignoring to false re-enables claims on both.
      const ignoredBeforePv2 = Rect.fromLTWH(60, 60, 60, 40);
      const ignoredOverPv2 = Rect.fromLTWH(160, 160, 40, 40);
      const outerOverlay = Rect.fromLTWH(250, 250, 100, 100);
      final ignorer = RenderIgnorePointer(
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 10, 60, 40), _hitTarget()),
          _at(const Rect.fromLTWH(100, 100, 150, 150), _platformView(2)),
          // Its own ignoring is false, but its ancestor's is true.
          _at(
            const Rect.fromLTWH(110, 110, 40, 40),
            RenderIgnorePointer(ignoring: false, child: _hitTarget()),
          ),
        ]),
      );
      final RenderStack nested = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(const Rect.fromLTWH(50, 50, 300, 300), ignorer),
        _at(outerOverlay, _hitTarget()),
      ]);
      expect(
        regionsFor(nested),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerOverlay]),
        ]),
      );

      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[ignoredBeforePv2]),
          (2, <Rect>[ignoredOverPv2, outerOverlay]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer claims after its descendants, so a platform view inside it '
        'starts a group that holds the claim', () {
      const absorber = Rect.fromLTWH(100, 100, 200, 200);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      RenderAbsorbPointer absorbingOver(int viewId) => RenderAbsorbPointer(
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(viewId)),
          _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()), // Absorbed.
        ]),
      );

      // PV2 inside the AbsorbPointer, over PV1: the AbsorbPointer's claim
      // covers PV2, so it lands in PV2's group rather than PV1's.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(absorber, absorbingOver(2)),
            _at(barrier, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[absorber, barrier]),
        ]),
      );

      // With no platform view painted before it, the AbsorbPointer still
      // covers the platform view inside it.
      expect(
        regionsFor(_stack(<RenderBox>[_at(absorber, absorbingOver(3))])),
        _payload(<(int, List<Rect>)>[
          (3, <Rect>[absorber]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer claims its own clipped and transformed bounds after a '
        'scaled subtree', () {
      // The clip is the 200x200 box at (50, 50). The AbsorbPointer is shifted
      // by (20, 30) inside it, and the platform view inside the AbsorbPointer
      // is scaled down by half.
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 200, 200),
          RenderClipRect(
            child: RenderTransform(
              transform: Matrix4.translationValues(20, 30, 0),
              child: RenderAbsorbPointer(
                child: RenderTransform(
                  transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
                  child: _stack(<RenderBox>[
                    _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ]);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          // (70, 80, 270, 280) clipped to (50, 50, 250, 250), not the
          // platform view's scaled-down (70, 80, 170, 180).
          (2, <Rect>[const Rect.fromLTRB(70, 80, 250, 250)]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer under an ignoring IgnorePointer or absorbing AbsorbPointer '
        'does not claim its own bounds', () {
      const outerAbsorber = Rect.fromLTWH(200, 200, 150, 150);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 200, 200),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(10, 10, 100, 100),
                  RenderAbsorbPointer(child: _hitTarget()),
                ),
                _at(
                  const Rect.fromLTWH(120, 10, 60, 60),
                  RenderAbsorbPointer(child: _platformView(2)),
                ),
              ]),
            ),
          ),
          _at(
            outerAbsorber,
            RenderAbsorbPointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
              ]),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerAbsorber]),
        ]),
      );
    });

    test('a non-ignoring IgnorePointer or non-absorbing AbsorbPointer under an ignoring '
        'IgnorePointer does not let content claim', () {
      const overlay = Rect.fromLTWH(250, 250, 100, 100);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 300, 300),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(10, 10, 50, 50),
                  RenderAbsorbPointer(absorbing: false, child: _hitTarget()),
                ),
                _at(
                  const Rect.fromLTWH(70, 70, 50, 50),
                  RenderIgnorePointer(ignoring: false, child: _hitTarget()),
                ),
                // Painted after both, but still under the ignoring IgnorePointer.
                _at(const Rect.fromLTWH(130, 130, 50, 50), _hitTarget()),
              ]),
            ),
          ),
          _at(overlay, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlay]),
        ]),
      );
    });

    test('toggling an IgnorePointer between frames toggles whether its child claims', () {
      const button = Rect.fromLTWH(40, 50, 60, 30);
      const sibling = Rect.fromLTWH(200, 200, 50, 50);
      final ignorer = RenderIgnorePointer(child: _hitTarget());
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(button, RenderAbsorbPointer(absorbing: false, child: ignorer)),
        _at(sibling, _hitTarget()),
      ]);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[sibling]),
        ]),
      );

      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[button, sibling]),
        ]),
      );

      ignorer.ignoring = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[sibling]),
        ]),
      );
    });

    test('transparent platform views do not start a group or absorb claims from earlier platform views', () {
      const claimOverPv1AndPv2 = Rect.fromLTWH(120, 10, 50, 50);
      const claimOnlyOverPv2 = Rect.fromLTWH(250, 10, 50, 50);
      const claimOverPv3 = Rect.fromLTWH(10, 310, 50, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv3 = _platformView(
        3,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), pv1),
          _at(const Rect.fromLTWH(100, 0, 300, 200), pv2),
          _at(claimOverPv1AndPv2, _hitTarget()),
          _at(claimOnlyOverPv2, _hitTarget()),
          _at(const Rect.fromLTWH(0, 300, 200, 200), pv3),
          _at(claimOverPv3, _hitTarget()),
        ]),
      );
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner).toSet(), <PlatformViewRenderBox>{
        pv1,
        pv3,
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claimOverPv1AndPv2]),
          (3, <Rect>[claimOverPv3]),
        ]),
      );
    });

    test('computeHitTestRegions skips transparent platform views as root and inside IgnorePointer or AbsorbPointer', () {
      // Direct call on a transparent platform view root returns null, while an
      // opaque root starts an empty group.
      final PlatformViewRenderBox transparentRoot = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      layout(transparentRoot);
      expect(computeHitTestRegions(transparentRoot), isNull);

      final PlatformViewRenderBox opaqueRoot = _platformView(2);
      layout(opaqueRoot);
      expect(computeHitTestRegions(opaqueRoot), _payload(<(int, List<Rect>)>[(2, <Rect>[])]));

      // Transparent platform view alone inside IgnorePointer returns null even
      // when computeHitTestRegions is called directly (bypassing PipelineOwner).
      final RenderStack onlyTransparent = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 300, 300),
          RenderIgnorePointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 300, 300),
                _platformView(3, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
            ]),
          ),
        ),
        _at(const Rect.fromLTWH(20, 20, 80, 40), _hitTarget()),
      ]);
      layout(onlyTransparent);
      expect(computeHitTestRegions(onlyTransparent), isNull);

      // Transparent platform views inside an absorbing AbsorbPointer or
      // ignoring IgnorePointer after PV1 do not start a group or claim on PV1,
      // so later content remains attributed to PV1.
      const absorberRect = Rect.fromLTWH(100, 100, 200, 200);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      final RenderStack mixed = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          absorberRect,
          RenderAbsorbPointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 200, 200),
                _platformView(4, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
              _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()),
            ]),
          ),
        ),
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderIgnorePointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 200, 200),
                _platformView(5, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
            ]),
          ),
        ),
        // Direct transparent platform view over PV1 neither starts a group nor
        // claims a rect on PV1.
        _at(
          const Rect.fromLTWH(10, 10, 50, 50),
          _platformView(6, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
        ),
        _at(barrier, _hitTarget()),
      ]);
      layout(mixed);
      expect(
        computeHitTestRegions(mixed),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[absorberRect, barrier]),
        ]),
      );
    });

    test('computeHitTestRegions skips a PlatformViewRenderBox whose hitTestSelf returns false', () {
      final nonHitTestableRoot = _NonHitTestablePlatformViewRenderBox(
        controller: FakePlatformViewController(1),
      );
      layout(nonHitTestableRoot);
      expect(computeHitTestRegions(nonHitTestableRoot), isNull);

      const claimOverPv1AndPv2 = Rect.fromLTWH(120, 10, 50, 50);
      const claimOnlyOverPv2 = Rect.fromLTWH(250, 10, 50, 50);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(
          const Rect.fromLTWH(100, 0, 300, 200),
          _NonHitTestablePlatformViewRenderBox(controller: FakePlatformViewController(2)),
        ),
        _at(claimOverPv1AndPv2, _hitTarget()),
        _at(claimOnlyOverPv2, _hitTarget()),
      ]);
      layout(root);
      expect(
        computeHitTestRegions(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claimOverPv1AndPv2]),
        ]),
      );
    });

    test(
      'empty, zero-sized, and unlaid-out IgnorePointer and AbsorbPointer handle boundaries cleanly',
      () {
        // Unlaid-out pointers passed directly return null without throwing.
        final unlaidOutAbsorber = RenderAbsorbPointer();
        final unlaidOutIgnorer = RenderIgnorePointer();
        addTearDown(() {
          unlaidOutAbsorber.dispose();
          unlaidOutIgnorer.dispose();
        });
        expect(computeHitTestRegions(unlaidOutAbsorber), isNull);
        expect(computeHitTestRegions(unlaidOutIgnorer), isNull);

        const childlessAbsorberRect = Rect.fromLTWH(20, 20, 80, 40);
        final Float64List? regions = regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
            // Zero-sized absorbing AbsorbPointer claims nothing.
            _at(const Rect.fromLTWH(50, 50, 0, 0), RenderAbsorbPointer()),
            // Childless absorbing AbsorbPointer with non-zero size still claims.
            _at(childlessAbsorberRect, RenderAbsorbPointer()),
            // Childless non-absorbing AbsorbPointer and IgnorePointers claim nothing.
            _at(const Rect.fromLTWH(120, 20, 80, 40), RenderAbsorbPointer(absorbing: false)),
            _at(const Rect.fromLTWH(120, 80, 80, 40), RenderIgnorePointer()),
            _at(const Rect.fromLTWH(120, 140, 80, 40), RenderIgnorePointer(ignoring: false)),
          ]),
        );
        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[childlessAbsorberRect]),
          ]),
        );
      },
    );

    test('an absorbing AbsorbPointer inside a non-absorbing AbsorbPointer claims its bounds until '
        'the outer absorbs', () {
      const outerRect = Rect.fromLTWH(10, 10, 300, 300);
      const innerAbsorber1Local = Rect.fromLTWH(10, 10, 80, 40);
      const innerAbsorber1Global = Rect.fromLTWH(20, 20, 80, 40);
      const innerAbsorber2Local = Rect.fromLTWH(100, 100, 120, 120);
      const innerAbsorber2Global = Rect.fromLTWH(110, 110, 120, 120);

      final outer = RenderAbsorbPointer(
        absorbing: false,
        child: _stack(<RenderBox>[
          _at(innerAbsorber1Local, RenderAbsorbPointer(child: _hitTarget())),
          _at(innerAbsorber2Local, RenderAbsorbPointer(child: _platformView(2))),
        ]),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(outerRect, outer),
      ]);

      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[innerAbsorber1Global]),
          (2, <Rect>[innerAbsorber2Global]),
        ]),
      );

      outer.absorbing = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerRect]),
        ]),
      );

      outer.absorbing = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[innerAbsorber1Global]),
          (2, <Rect>[innerAbsorber2Global]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer over only a transparent or non-hit-testable platform view '
        'claims nothing', () {
      // Transparent platform view alone inside an absorbing AbsorbPointer.
      final RenderStack onlyTransparent = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderAbsorbPointer(
            child: _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
          ),
        ),
      ]);
      layout(onlyTransparent);
      expect(computeHitTestRegions(onlyTransparent), isNull);

      // Non-hit-testable platform view alone inside an absorbing AbsorbPointer,
      // both via direct computeHitTestRegions and through a full composited frame.
      final RenderStack onlyNonHitTestable = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderAbsorbPointer(
            child: _NonHitTestablePlatformViewRenderBox(controller: FakePlatformViewController(2)),
          ),
        ),
      ]);
      expect(regionsFor(onlyNonHitTestable), isNull);
      expect(computeHitTestRegions(onlyNonHitTestable), isNull);

      // With an earlier PV1, a disjoint AbsorbPointer over a non-hit-testable
      // PV2 claims nothing, while an overlapping one attributes its claim to PV1.
      const overlappingAbsorber = Rect.fromLTWH(50, 0, 100, 100);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(
            const Rect.fromLTWH(200, 0, 100, 100),
            RenderAbsorbPointer(
              child: _NonHitTestablePlatformViewRenderBox(
                controller: FakePlatformViewController(2),
              ),
            ),
          ),
          _at(
            overlappingAbsorber,
            RenderAbsorbPointer(
              child: _NonHitTestablePlatformViewRenderBox(
                controller: FakePlatformViewController(3),
              ),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlappingAbsorber]),
        ]),
      );
    });
  });
}
