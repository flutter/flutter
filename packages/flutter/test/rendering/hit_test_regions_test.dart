// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/rendering/hit_test_regions.dart';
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

RenderStack _stack(List<RenderBox> children) {
  return RenderStack(textDirection: TextDirection.ltr, children: children);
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

/// A proxy box whose [hitTestsChildren] is read from [childrenHitTestable],
/// so pointer events reach its child only while that is true.
///
/// It is not a render object type the framework knows about, so the
/// hit-test region pass can only learn about its children through
/// [hitTestsChildren].
class _RenderChildHitTestGate extends RenderProxyBoxWithHitTestBehavior {
  _RenderChildHitTestGate({required this.childrenHitTestable, super.behavior, super.child});

  bool childrenHitTestable;

  @override
  bool get hitTestsChildren => childrenHitTestable;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return childrenHitTestable && super.hitTestChildren(result, position: position);
  }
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

  setUp(() {
    initialConfiguration = binding.renderView.configuration;
    binding.renderView.configuration = _viewConfiguration();
    debugEnableHitTestRegionsOnAllPlatforms = true;
    binding.automaticPointerInterceptorsEnabled = true;
  });

  tearDown(() {
    binding.skipSuperDrawFrame = false;
    binding.phase = EnginePhase.composite;
    binding.automaticPointerInterceptorsEnabled = false;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    binding.renderView.configuration = initialConfiguration;
    // Detach this test's platform views from the root pipeline owner.
    binding.renderView.child = null;
  });

  /// Runs a full binding frame, which runs the hit-test region pass during
  /// drawFrame, and returns the payload computed for the root view.
  Float64List? regionsAfterFrame() {
    binding.pumpCompleteFrame();
    return binding.rootPipelineOwner.debugLastHitTestRegions;
  }

  Float64List? regionsFor(RenderBox root) {
    layout(root, phase: EnginePhase.composite);
    return binding.rootPipelineOwner.debugLastHitTestRegions;
  }

  var nextFakeViewId = 100;

  /// Creates a pipeline owner for a view showing [child] that records every
  /// payload it is sent in [updates], adopted by [parent] (if any) as in a
  /// multi-view app.
  PipelineOwner createViewOwner(
    RenderBox child,
    List<Float64List> updates, {
    PipelineOwner? parent,
    ValueSetter<Float64List>? onHitTestRegionsUpdate,
    void Function(ui.Scene scene)? onRender,
  }) {
    final owner = PipelineOwner(
      onHitTestRegionsUpdate: (Float64List regions) {
        updates.add(regions);
        onHitTestRegionsUpdate?.call(regions);
      },
    );
    parent?.adoptChild(owner);
    final registerWithBinding = parent == binding.rootPipelineOwner;
    final view = RenderView(
      configuration: _viewConfiguration(),
      view: registerWithBinding || onRender != null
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
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      binding.automaticPointerInterceptorsEnabled = false;
      expect(binding.shouldFlushHitTestRegions, isFalse);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(claim, _hitTarget()),
      ]);
      expect(regionsFor(root), isNull);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        binding.automaticPointerInterceptorsEnabled = true;
        expect(binding.shouldFlushHitTestRegions, isFalse);
        expect(regionsAfterFrame(), isNull);
        expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);
      }

      debugEnableHitTestRegionsOnAllPlatforms = true;
      binding.automaticPointerInterceptorsEnabled = true;
      expect(binding.shouldFlushHitTestRegions, isTrue);
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 1);
    });

    test(
      'runs in the composite phase of drawFrame, after compositing, and not in the paint phase',
      () {
        final link = LayerLink();
        const followerOffset = Offset(10, 15);
        const size = Size(80, 40);
        final RenderBox leader = _at(const Offset(40, 50) & size, RenderLeaderLayer(link: link));
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          leader,
          _at(
            Offset.zero & size,
            RenderFollowerLayer(link: link, offset: followerOffset, child: _hitTarget()),
          ),
        ]);

        // Stopping at paint computes no regions, even across a full frame
        // lifecycle.
        layout(root, phase: EnginePhase.paint);
        expect(binding.rootPipelineOwner.debugLastHitTestRegions, isNull);
        binding.pumpCompleteFrame();
        expect(binding.rootPipelineOwner.debugLastHitTestRegions, isNull);

        // Pumping through composite in drawFrame composites the follower layer
        // first and then computes regions using that frame's leader position.
        pumpFrame(phase: EnginePhase.composite);
        expect(
          binding.rootPipelineOwner.debugLastHitTestRegions,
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
          binding.rootPipelineOwner.debugLastHitTestRegions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
          ]),
        );

        pumpFrame(phase: EnginePhase.composite);
        expect(
          binding.rootPipelineOwner.debugLastHitTestRegions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
          ]),
        );
      },
    );

    test('a RendererBinding subclass whose drawFrame skips super.drawFrame still computes regions during compositeFrame', () {
      binding.skipSuperDrawFrame = true;
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      layout(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        phase: EnginePhase.composite,
      );
      binding.pumpCompleteFrame();
      expect(
        binding.rootPipelineOwner.debugLastHitTestRegions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );

      binding.automaticPointerInterceptorsEnabled = false;
      binding.pumpCompleteFrame();
      expect(binding.rootPipelineOwner.debugLastHitTestRegions, isNull);
    });

    test('RenderView.compositeFrame flushes hit-test regions after building the scene and before FlutterView.render', () {
      final events = <String>[];
      final updates = <Float64List>[];
      final link = LayerLink();
      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final RenderBox leader = _at(const Offset(40, 50) & size, RenderLeaderLayer(link: link));
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        leader,
        _at(
          Offset.zero & size,
          RenderFollowerLayer(link: link, offset: followerOffset, child: _hitTarget()),
        ),
      ]);
      final PipelineOwner owner = createViewOwner(
        root,
        updates,
        onHitTestRegionsUpdate: (_) => events.add('hitTestRegions'),
        onRender: (_) => events.add('render'),
      );
      final view = owner.rootNode! as RenderView;

      void composite() {
        owner.flushLayout();
        owner.flushCompositingBits();
        owner.flushPaint();
        view.compositeFrame();
      }

      composite();
      // Flush runs after layer!.buildScene(builder) (so RenderFollowerLayer
      // already has the leader's current-frame transform) and before
      // FlutterView.render(scene).
      expect(events, <String>['hitTestRegions', 'render']);
      final Float64List firstExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
      ]);
      expect(updates, <Float64List>[firstExpected]);
      expect(owner.debugLastHitTestRegions, firstExpected);

      (leader.parentData! as StackParentData)
        ..left = 120
        ..top = 140;
      root.markNeedsLayout();
      composite();
      expect(events, <String>['hitTestRegions', 'render', 'hitTestRegions', 'render']);
      final Float64List secondExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
      ]);
      expect(updates, <Float64List>[firstExpected, secondExpected]);
      expect(owner.debugLastHitTestRegions, secondExpected);

      // Turning the flag off suppresses flushing inside compositeFrame.
      binding.automaticPointerInterceptorsEnabled = false;
      owner.clearHitTestRegions();
      updates.clear();
      events.clear();
      composite();
      expect(events, <String>['render']);
      expect(updates, isEmpty);
      expect(owner.debugLastHitTestRegions, isNull);
    });

    test('flushViewHitTestRegions flushes only the given view and sends one empty payload after detach', () {
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

      final updates = <Float64List>[];
      final childUpdates = <Float64List>[];
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox platformView = _platformView(3);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), platformView),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root, updates);
      final PipelineOwner childOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(4)),
          _at(claim, _hitTarget()),
        ]),
        childUpdates,
        parent: owner,
      );
      final view = owner.rootNode! as RenderView;

      void flushView() {
        owner.flushLayout();
        owner.flushCompositingBits();
        owner.flushPaint();
        final ui.Scene scene = view.debugLayer!.buildScene(binding.createSceneBuilder());
        try {
          owner.flushViewHitTestRegions(view, scene);
        } finally {
          scene.dispose();
        }
      }

      FlutterTimeline.debugReset();
      flushView();
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (3, <Rect>[claim]),
      ]);
      expect(owner.debugLastHitTestRegions, expected);
      expect(updates, <Float64List>[expected]);
      expect(childUpdates, isEmpty);
      expect(childOwner.debugLastHitTestRegions, isNull);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 1);

      root.remove(platformView);
      FlutterTimeline.debugReset();
      flushView();
      flushView();
      expect(owner.debugLastHitTestRegions, isNull);
      expect(updates, <Float64List>[expected, Float64List(0)]);
      expect(childUpdates, isEmpty);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);
    });

    test(
      'sends regions while a platform view is attached, then one empty payload after it detaches',
      () {
        final updates = <Float64List>[];
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root, updates);
        void flush() {
          owner.flushLayout();
          owner.flushHitTestRegions();
        }

        flush();
        expect(owner.debugLastHitTestRegions, isNull);
        expect(updates, isEmpty);

        // Insert a platform view below the hit target.
        final PlatformViewRenderBox platformView = _platformView(7);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), platformView));
        flush();
        // [viewId, rectCount, left, top, right, bottom]
        final expected = Float64List.fromList(<double>[7, 1, 10, 20, 110, 70]);
        expect(owner.debugLastHitTestRegions, expected);
        expect(updates, <Float64List>[expected]);

        // The empty payload tells the engine to drop its regions, but is only
        // sent once.
        root.remove(platformView);
        flush();
        flush();
        expect(owner.debugLastHitTestRegions, isNull);
        expect(updates, <Float64List>[expected, Float64List(0)]);
      },
    );

    test(
      'flushHitTestRegions and clearHitTestRegions recurse from an owner without a render tree',
      () {
        // In a multi-view app the root pipeline owner has no render tree; each
        // view's child owner tracks its own platform views.
        final root = PipelineOwner();
        addTearDown(root.dispose);
        final updates1 = <Float64List>[];
        final updates2 = <Float64List>[];
        const claim1 = Rect.fromLTWH(10, 20, 50, 40);
        const claim2 = Rect.fromLTWH(30, 40, 70, 60);
        final PipelineOwner owner1 = createViewOwner(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
            _at(claim1, _hitTarget()),
          ]),
          updates1,
          parent: root,
        );
        final PipelineOwner owner2 = createViewOwner(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
            _at(claim2, _hitTarget()),
          ]),
          updates2,
          parent: root,
        );

        root.flushLayout();
        root.flushHitTestRegions();
        expect(updates1, <Float64List>[
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[claim1]),
          ]),
        ]);
        expect(updates2, <Float64List>[
          _payload(<(int, List<Rect>)>[
            (2, <Rect>[claim2]),
          ]),
        ]);

        root.clearHitTestRegions();
        expect(owner1.debugLastHitTestRegions, isNull);
        expect(owner2.debugLastHitTestRegions, isNull);
        expect(updates1.last, isEmpty);
        expect(updates2.last, isEmpty);
      },
    );

    test('turning the flag off immediately sends every view an empty payload', () {
      final updates = <Float64List>[];
      final PipelineOwner owner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(const Rect.fromLTWH(5, 15, 40, 30), _hitTarget()),
        ]),
        updates,
        parent: binding.rootPipelineOwner,
      );
      binding.pumpCompleteFrame();
      expect(updates.single, isNotEmpty);

      // No frame is pumped: the setter itself clears the regions.
      binding.automaticPointerInterceptorsEnabled = false;
      expect(owner.debugLastHitTestRegions, isNull);
      expect(updates, hasLength(2));
      expect(updates.last, isEmpty);
    });

    test(
      'toggling the flag sends nothing on a platform where the pass never runs',
      () {
        final updates = <Float64List>[];
        createViewOwner(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
            _at(const Rect.fromLTWH(5, 15, 40, 30), _hitTarget()),
          ]),
          updates,
          parent: binding.rootPipelineOwner,
        );

        debugEnableHitTestRegionsOnAllPlatforms = false;
        binding.automaticPointerInterceptorsEnabled = false;
        binding.automaticPointerInterceptorsEnabled = true;
        binding.pumpCompleteFrame();
        binding.automaticPointerInterceptorsEnabled = false;
        expect(updates, isEmpty);
      },
      skip: kIsWeb, // [intended] On the web, the pass always runs.
    );

    test('skips layout and compositingBits phases, and flushes during composite before semantics in later phases', () {
      final SemanticsHandle semantics = binding.ensureSemantics();
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        semantics.dispose();
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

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
      expect(binding.rootPipelineOwner.debugLastHitTestRegions, isNull);

      pumpFrame(phase: EnginePhase.compositingBits);
      binding.pumpCompleteFrame();
      expect(binding.rootPipelineOwner.debugLastHitTestRegions, isNull);

      void expectHitTestInsideCompositeBeforeSemantics() {
        const tracked = <String>{'COMPOSITING', 'HIT TEST REGIONS (root)', 'SEMANTICS (root)'};
        final trackedBlocks = <TimedBlock>[
          for (final TimedBlock block in FlutterTimeline.debugCollect().timedBlocks)
            if (tracked.contains(block.name)) block,
        ];
        // FlutterTimeline records blocks in finishSync() order, so a block
        // nested inside COMPOSITING finishes before COMPOSITING does.
        expect(trackedBlocks.map((TimedBlock block) => block.name).toList(), <String>[
          'HIT TEST REGIONS (root)',
          'COMPOSITING',
          'SEMANTICS (root)',
        ]);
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
        binding.rootPipelineOwner.debugLastHitTestRegions,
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
        binding.rootPipelineOwner.debugLastHitTestRegions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[secondClaim]),
        ]),
      );
      expectHitTestInsideCompositeBeforeSemantics();
    });

    test('transparent platform views are excluded from attachedPlatformViews and skip the pass; '
        'translucent views are included', () {
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox transparentPv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      expect(transparentPv.platformViewHitTestBehavior, PlatformViewHitTestBehavior.transparent);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), transparentPv),
        _at(claim, _hitTarget()),
      ]);
      FlutterTimeline.debugReset();
      expect(regionsFor(root), isNull);
      expect(binding.rootPipelineOwner.attachedPlatformViews, isEmpty);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);

      final PlatformViewRenderBox translucentPv = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      expect(translucentPv.platformViewHitTestBehavior, PlatformViewHitTestBehavior.translucent);
      root.insert(_at(const Rect.fromLTWH(0, 0, 400, 400), translucentPv));
      expect(binding.rootPipelineOwner.attachedPlatformViews, <PlatformViewRenderBox>[
        translucentPv,
      ]);
      FlutterTimeline.debugReset();
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[claim]),
        ]),
      );
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 1);

      // Detaching a transparent view leaves the translucent view registered.
      root.remove(transparentPv);
      expect(binding.rootPipelineOwner.attachedPlatformViews, <PlatformViewRenderBox>[
        translucentPv,
      ]);

      root.remove(translucentPv);
      expect(binding.rootPipelineOwner.attachedPlatformViews, isEmpty);
    });

    test('toggling PlatformViewRenderBox.hitTestBehavior dynamically updates attachedPlatformViews and regions', () {
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

      final updates = <Float64List>[];
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root, updates);

      void flush() {
        owner.flushLayout();
        owner.flushHitTestRegions();
      }

      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      expect(pv1.platformViewHitTestBehavior, PlatformViewHitTestBehavior.opaque);
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv1]);
      FlutterTimeline.debugReset();
      flush();
      expect(owner.debugLastHitTestRegions, expected1);
      expect(updates, <Float64List>[expected1]);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 1);

      // Switching to transparent unregisters the view, sends one empty
      // payload, and skips the walk on this and subsequent flushes.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(pv1.platformViewHitTestBehavior, PlatformViewHitTestBehavior.transparent);
      expect(owner.attachedPlatformViews, isEmpty);
      FlutterTimeline.debugReset();
      flush();
      flush();
      expect(owner.debugLastHitTestRegions, isNull);
      expect(updates, <Float64List>[expected1, Float64List(0)]);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);

      // Switching back to opaque re-registers the view and resumes the walk.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(pv1.platformViewHitTestBehavior, PlatformViewHitTestBehavior.opaque);
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv1]);
      FlutterTimeline.debugReset();
      flush();
      expect(owner.debugLastHitTestRegions, expected1);
      expect(updates, <Float64List>[expected1, Float64List(0), expected1]);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 1);

      // Switching between opaque and translucent (and setting the same value)
      // keeps the view registered once.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expect(pv1.platformViewHitTestBehavior, PlatformViewHitTestBehavior.translucent);
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv1]);
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(pv1.platformViewHitTestBehavior, PlatformViewHitTestBehavior.opaque);
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv1]);

      // Multiple attached views are tracked independently by identity.
      final PlatformViewRenderBox pv2 = _platformView(2);
      root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv2));
      expect(owner.attachedPlatformViews.toSet(), <PlatformViewRenderBox>{pv1, pv2});

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv2]);
      root.remove(pv1);
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv2]);

      // Mutating hitTestBehavior while detached does not re-register or throw.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[pv2]);

      root.remove(pv2);
      expect(owner.attachedPlatformViews, isEmpty);
    });

    test('detaching, mutating hitTestBehavior, and reattaching across pipeline owners keeps attachedPlatformViews accurate', () {
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

      final updates1 = <Float64List>[];
      final updates2 = <Float64List>[];
      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(5);
      final RenderStack root1 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv),
        _at(claim, _hitTarget()),
      ]);
      final RenderStack root2 = _stack(<RenderBox>[_at(claim, _hitTarget())]);
      final PipelineOwner owner1 = createViewOwner(root1, updates1);
      final PipelineOwner owner2 = createViewOwner(root2, updates2);

      void flush(PipelineOwner owner) {
        owner.flushLayout();
        owner.flushHitTestRegions();
      }

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (5, <Rect>[claim]),
      ]);
      expect(owner1.attachedPlatformViews, <PlatformViewRenderBox>[pv]);
      expect(owner2.attachedPlatformViews, isEmpty);
      flush(owner1);
      expect(updates1, <Float64List>[expected]);

      // Opaque -> detach -> mutate to transparent while detached -> attach to owner2.
      root1.remove(pv);
      expect(owner1.attachedPlatformViews, isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(owner1.attachedPlatformViews, isEmpty);
      expect(owner2.attachedPlatformViews, isEmpty);

      FlutterTimeline.debugReset();
      flush(owner1);
      flush(owner2);
      expect(updates1, <Float64List>[expected, Float64List(0)]);
      expect(updates2, isEmpty);
      expect(owner2.debugLastHitTestRegions, isNull);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);

      // Transparent -> detach -> mutate to opaque while detached -> reattach to owner1.
      root2.remove(pv);
      expect(owner2.attachedPlatformViews, isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      root1.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(owner1.attachedPlatformViews, <PlatformViewRenderBox>[pv]);
      expect(owner2.attachedPlatformViews, isEmpty);

      flush(owner1);
      flush(owner2);
      expect(updates1, <Float64List>[expected, Float64List(0), expected]);
      expect(updates2, isEmpty);

      // Direct reparenting while opaque transfers tracking from owner1 to owner2.
      root1.remove(pv);
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(owner1.attachedPlatformViews, isEmpty);
      expect(owner2.attachedPlatformViews, <PlatformViewRenderBox>[pv]);

      flush(owner1);
      flush(owner2);
      expect(updates1, <Float64List>[expected, Float64List(0), expected, Float64List(0)]);
      expect(updates2, <Float64List>[expected]);
    });

    test('RenderAndroidView tracks attachedPlatformViews and hit-test regions across construction and behavior toggles', () {
      FlutterTimeline.debugCollectionEnabled = true;
      addTearDown(() {
        FlutterTimeline.debugReset();
        FlutterTimeline.debugCollectionEnabled = false;
      });

      final updates = <Float64List>[];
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

      expect(transparentView.platformViewHitTestBehavior, PlatformViewHitTestBehavior.transparent);
      expect(opaqueView.platformViewHitTestBehavior, PlatformViewHitTestBehavior.opaque);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), transparentView),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root, updates);

      void flush() {
        owner.flushLayout();
        owner.flushHitTestRegions();
      }

      // Constructed transparent (despite RenderAndroidView setting
      // hitTestBehavior twice before attach): excluded on attach and skips walk.
      expect(owner.attachedPlatformViews, isEmpty);
      FlutterTimeline.debugReset();
      flush();
      expect(owner.debugLastHitTestRegions, isNull);
      expect(updates, isEmpty);
      expect(FlutterTimeline.debugCollect().getAggregated('HIT TEST REGIONS (root)').count, 0);

      // Toggle transparent -> opaque -> translucent -> transparent while attached.
      transparentView.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[transparentView]);
      final Float64List expected11 = _payload(<(int, List<Rect>)>[
        (11, <Rect>[claim]),
      ]);
      flush();
      expect(owner.debugLastHitTestRegions, expected11);
      expect(updates, <Float64List>[expected11]);

      transparentView.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[transparentView]);
      flush();
      expect(owner.debugLastHitTestRegions, expected11);

      transparentView.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(owner.attachedPlatformViews, isEmpty);
      flush();
      expect(owner.debugLastHitTestRegions, isNull);
      expect(updates.last, isEmpty);

      // Detaching while transparent does not assert; attaching an opaque
      // RenderAndroidView registers it once and computes its regions.
      root.remove(transparentView);
      root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), opaqueView));
      expect(owner.attachedPlatformViews, <PlatformViewRenderBox>[opaqueView]);
      final Float64List expected12 = _payload(<(int, List<Rect>)>[
        (12, <Rect>[claim]),
      ]);
      flush();
      expect(owner.debugLastHitTestRegions, expected12);

      root.remove(opaqueView);
      expect(owner.attachedPlatformViews, isEmpty);
    });

    test('PipelineOwner enforces view ownership and platform view registration invariants and clears hit-test state on dispose', () {
      final updates1 = <Float64List>[];
      final updates2 = <Float64List>[];
      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim, _hitTarget()),
        ]),
        updates1,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim, _hitTarget()),
        ]),
        updates2,
      );
      final view2 = owner2.rootNode! as RenderView;
      owner2.flushLayout();
      owner2.flushCompositingBits();
      owner2.flushPaint();

      // flushViewHitTestRegions rejects a RenderView owned by a different owner.
      final ui.Scene scene2 = view2.debugLayer!.buildScene(binding.createSceneBuilder());
      try {
        expect(() => owner1.flushViewHitTestRegions(view2, scene2), throwsAssertionError);
      } finally {
        scene2.dispose();
      }

      // Duplicate attach and unmatched detach fail assertions.
      expect(() => owner1.didAttachPlatformView(pv1), throwsAssertionError);
      expect(() => owner1.didDetachPlatformView(pv2), throwsAssertionError);

      // Standalone owner: verify detached RenderView assertions, compositeFrame
      // with null owner, and PipelineOwner.dispose() state cleanup.
      final standaloneUpdates = <Float64List>[];
      var detachedRenders = 0;
      final standaloneOwner = PipelineOwner(onHitTestRegionsUpdate: standaloneUpdates.add);
      final standaloneView = RenderView(
        configuration: _viewConfiguration(),
        view: _FakeFlutterView(viewId: nextFakeViewId++, onRender: (_) => detachedRenders += 1),
      );
      var standaloneDisposed = false;
      addTearDown(() {
        if (!standaloneDisposed) {
          standaloneView.child = null;
          standaloneOwner.rootNode = null;
          standaloneView.dispose();
          standaloneOwner.dispose();
        }
      });
      final PlatformViewRenderBox standalonePv = _platformView(9);
      standaloneOwner.rootNode = standaloneView;
      standaloneView.prepareInitialFrame();
      standaloneView.child = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), standalonePv),
        _at(claim, _hitTarget()),
      ]);
      standaloneOwner.flushLayout();
      standaloneOwner.flushCompositingBits();
      standaloneOwner.flushPaint();
      standaloneView.compositeFrame();
      expect(standaloneOwner.debugLastHitTestRegions, isNotNull);
      expect(standaloneUpdates, hasLength(1));
      expect(detachedRenders, 1);

      // Detach the RenderView from standaloneOwner.
      standaloneView.child = null;
      standaloneOwner.rootNode = null;

      // flushViewHitTestRegions rejects a detached RenderView (owner == null).
      final ui.Scene detachedScene = standaloneView.debugLayer!.buildScene(
        binding.createSceneBuilder(),
      );
      try {
        expect(
          () => standaloneOwner.flushViewHitTestRegions(standaloneView, detachedScene),
          throwsAssertionError,
        );
      } finally {
        detachedScene.dispose();
      }

      // compositeFrame on a detached RenderView skips flushing cleanly via owner?.
      standaloneView.compositeFrame();
      expect(detachedRenders, 2);
      expect(standaloneUpdates, hasLength(1));

      // dispose() clears attachedPlatformViews and cached regions without
      // emitting another onHitTestRegionsUpdate callback.
      standaloneOwner.didAttachPlatformView(standalonePv);
      expect(standaloneOwner.attachedPlatformViews, <PlatformViewRenderBox>[standalonePv]);
      expect(standaloneOwner.debugLastHitTestRegions, isNotNull);

      standaloneOwner.dispose();
      standaloneView.dispose();
      standaloneDisposed = true;
      expect(standaloneOwner.attachedPlatformViews, isEmpty);
      expect(standaloneOwner.debugLastHitTestRegions, isNull);
      expect(standaloneUpdates, hasLength(1));
    });

    test('multi-view compositeFrame flushes each view independently when platform views toggle between transparent and opaque', () {
      final updates1 = <Float64List>[];
      final updates2 = <Float64List>[];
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
        updates1,
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim2, _hitTarget()),
        ]),
        updates2,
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
      expect(updates1, isEmpty);
      expect(owner1.debugLastHitTestRegions, isNull);
      expect(updates2, <Float64List>[expected2]);
      expect(owner2.debugLastHitTestRegions, expected2);

      // Swap behaviors between the two views in the same frame: view1 starts
      // reporting while view2 sends exactly one empty payload.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      binding.pumpCompleteFrame();
      expect(updates1, <Float64List>[expected1]);
      expect(owner1.debugLastHitTestRegions, expected1);
      expect(updates2, <Float64List>[expected2, Float64List(0)]);
      expect(owner2.debugLastHitTestRegions, isNull);

      // Next frame: view1 continues reporting; view2 sends no second empty payload.
      binding.pumpCompleteFrame();
      expect(updates1, <Float64List>[expected1, expected1]);
      expect(updates2, <Float64List>[expected2, Float64List(0)]);
    });

    test('rapidly toggling the flag schedules frames only on changes and avoids duplicate empty payloads', () {
      final updates1 = <Float64List>[];
      final updates2 = <Float64List>[];
      const claim1 = Rect.fromLTWH(10, 20, 50, 40);
      const claim2 = Rect.fromLTWH(30, 40, 70, 60);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final RenderStack root2 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
        _at(claim2, _hitTarget()),
      ]);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim1, _hitTarget()),
        ]),
        updates1,
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        root2,
        updates2,
        parent: binding.rootPipelineOwner,
      );

      binding.pumpCompleteFrame();
      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);
      expect(updates1, <Float64List>[expected1]);
      expect(updates2, <Float64List>[expected2]);
      expect(binding.hasScheduledFrame, isFalse);

      // Setting the flag to its current value is a no-op.
      binding.automaticPointerInterceptorsEnabled = true;
      expect(binding.hasScheduledFrame, isFalse);
      expect(owner1.debugLastHitTestRegions, expected1);
      expect(updates1, hasLength(1));

      // Flipping false -> false -> true within the same frame clears once,
      // schedules a frame, and resets each owner's non-empty tracking so a
      // platform view detached before the next frame sends no second empty
      // payload.
      binding.automaticPointerInterceptorsEnabled = false;
      binding.automaticPointerInterceptorsEnabled = false;
      binding.automaticPointerInterceptorsEnabled = true;
      expect(binding.hasScheduledFrame, isTrue);
      expect(owner1.debugLastHitTestRegions, isNull);
      expect(owner2.debugLastHitTestRegions, isNull);
      expect(updates1, <Float64List>[expected1, Float64List(0)]);
      expect(updates2, <Float64List>[expected2, Float64List(0)]);

      root2.remove(pv2);
      binding.phase = EnginePhase.paint;
      binding.pumpCompleteFrame();
      expect(updates1, hasLength(2));
      expect(updates2, hasLength(2));

      binding.phase = EnginePhase.composite;
      binding.pumpCompleteFrame();
      expect(updates1, <Float64List>[expected1, Float64List(0), expected1]);
      expect(updates2, <Float64List>[expected2, Float64List(0)]);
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
      unlaidOutOwner.flushHitTestRegions();
      expect(unlaidOutOwner.debugLastHitTestRegions, isNull);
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
    });

    test('a platform view inside an absorbing AbsorbPointer still starts a group', () {
      const absorber = Rect.fromLTWH(100, 100, 200, 200);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            absorber,
            RenderAbsorbPointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
                _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()), // Absorbed.
              ]),
            ),
          ),
          _at(barrier, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[absorber]),
          (2, <Rect>[barrier]),
        ]),
      );
    });

    test('descendants of a render object whose hitTestsChildren is false claim nothing, '
        'but platform views among them still start groups', () {
      const opaqueOverPv1 = Rect.fromLTWH(60, 60, 60, 40);
      const nestedOverPv2 = Rect.fromLTWH(160, 160, 40, 40);
      const overlay = Rect.fromLTWH(250, 250, 100, 100);
      final gate = _RenderChildHitTestGate(
        childrenHitTestable: false,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 10, 60, 40), _hitTarget()),
          _at(const Rect.fromLTWH(100, 100, 150, 150), _platformView(2)),
          // Its own hitTestsChildren is true, but its ancestor's is not.
          _at(
            const Rect.fromLTWH(110, 110, 40, 40),
            _RenderChildHitTestGate(childrenHitTestable: true, child: _hitTarget()),
          ),
        ]),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(const Rect.fromLTWH(50, 50, 300, 300), gate),
        _at(overlay, _hitTarget()),
      ]);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[overlay]),
        ]),
      );

      // Changing hitTestsChildren marks nothing as needing layout or paint;
      // the next frame's pass still sees the new value.
      gate.childrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[opaqueOverPv1]),
          (2, <Rect>[nestedOverPv2, overlay]),
        ]),
      );
    });

    test('a render object whose hitTestsChildren is false still claims its own bounds', () {
      const gateRect = Rect.fromLTWH(20, 30, 200, 150);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            gateRect,
            _RenderChildHitTestGate(
              childrenHitTestable: false,
              behavior: HitTestBehavior.opaque,
              child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 15, 60, 40), _hitTarget())]),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[gateRect]),
        ]),
      );
    });

    test('a render object under an ignoring IgnorePointer does not claim its own bounds', () {
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 300, 300),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(10, 10, 100, 100),
                  RenderAbsorbPointer(child: _hitTarget()),
                ),
                _at(
                  const Rect.fromLTWH(150, 150, 100, 100),
                  _RenderChildHitTestGate(
                    childrenHitTestable: false,
                    behavior: HitTestBehavior.opaque,
                    child: _hitTarget(),
                  ),
                ),
              ]),
            ),
          ),
        ]),
      );
      expect(regions, _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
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
      expect(binding.rootPipelineOwner.attachedPlatformViews.toSet(), <PlatformViewRenderBox>{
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
  });
}
