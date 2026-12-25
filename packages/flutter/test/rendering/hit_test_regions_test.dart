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

Rect _ltwh(double l, double t, double w, double h) => Rect.fromLTWH(l, t, w, h);
Rect _ltrb(double l, double t, double r, double b) => Rect.fromLTRB(l, t, r, b);

/// Places [child] at [rect] inside a [RenderStack].
RenderBox _at(Rect rect, RenderBox child) {
  child.parentData = StackParentData()
    ..left = rect.left
    ..top = rect.top
    ..width = rect.width
    ..height = rect.height;
  return child;
}

RenderBox _targetAt(Rect rect, {HitTestBehavior behavior = HitTestBehavior.opaque}) =>
    _at(rect, _hitTarget(behavior: behavior));

RenderBox _pvAt(
  Rect rect,
  int viewId, {
  PlatformViewHitTestBehavior behavior = PlatformViewHitTestBehavior.opaque,
}) => _at(rect, _platformView(viewId, hitTestBehavior: behavior));

RenderStack _stack(List<RenderBox> children, {Clip clipBehavior = Clip.hardEdge}) =>
    RenderStack(textDirection: TextDirection.ltr, clipBehavior: clipBehavior, children: children);

RenderStack _pvStack(int viewId, List<RenderBox> overlays, {double size = 400}) =>
    _stack([_pvAt(_ltwh(0, 0, size, size), viewId), ...overlays]);

RenderBox _translated(double dx, double dy, RenderBox child) =>
    RenderTransform(transform: Matrix4.translationValues(dx, dy, 0), child: child);

RenderConstrainedOverflowBox _overflowBox(double w, double h, RenderBox child) =>
    RenderConstrainedOverflowBox(
      alignment: Alignment.topLeft,
      minWidth: w,
      maxWidth: w,
      minHeight: h,
      maxHeight: h,
      child: child,
    );

PlatformViewRenderBox _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
}) => PlatformViewRenderBox(
  controller: FakePlatformViewController(viewId),
  hitTestBehavior: hitTestBehavior,
  gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
);

RenderBox _hitTarget({HitTestBehavior behavior = HitTestBehavior.opaque}) =>
    RenderPointerListener(behavior: behavior);

Iterable<HitTestTarget> _hitTargetsAt(RenderBox box, Offset position) {
  final result = BoxHitTestResult();
  box.hitTest(result, position: position);
  return result.path.map((HitTestEntry entry) => entry.target);
}

/// Encodes [groups] in paint order as `[viewId, rectCount, l, t, r, b, ...]`,
/// scaled by [scale] (the device pixel ratio).
Float64List _payload(Map<int, List<Rect>> groups, {double scale = 1.0}) => Float64List.fromList([
  for (final MapEntry<int, List<Rect>> entry in groups.entries) ...[
    entry.key.toDouble(),
    entry.value.length.toDouble(),
    for (final Rect r in entry.value) ...[
      r.left * scale,
      r.top * scale,
      r.right * scale,
      r.bottom * scale,
    ],
  ],
]);

Float64List _oneGroup(int viewId, List<Rect> rects, {double scale = 1.0}) =>
    _payload({viewId: rects}, scale: scale);

/// A [PlatformViewRenderBox] constructed with [PlatformViewHitTestBehavior.opaque]
/// whose [hitTestSelf] returns false, verifying [computeHitTestRegions] checks
/// [hitTestSelf] rather than a behavior getter.
class _NonHitTestablePlatformViewRenderBox extends PlatformViewRenderBox {
  _NonHitTestablePlatformViewRenderBox(int viewId)
    : super(
        controller: FakePlatformViewController(viewId),
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      );

  @override
  bool hitTestSelf(Offset position) => false;
}

ViewConfiguration _viewConfiguration({double devicePixelRatio = 1.0}) {
  final logical = BoxConstraints.tight(const Size(800.0, 600.0));
  return ViewConfiguration(
    logicalConstraints: logical,
    physicalConstraints: logical * devicePixelRatio,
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
  void render(ui.Scene scene, {Size? size}) => onRender?.call(scene);
}

/// A [TestRenderingFlutterBinding] whose [drawFrame] can skip `super.drawFrame`
/// and drive [RenderView.compositeFrame] directly.
class _TestRenderingBinding extends TestRenderingFlutterBinding {
  bool skipSuperDrawFrame = false;

  @override
  void drawFrame() {
    if (skipSuperDrawFrame) {
      rootPipelineOwner
        ..flushLayout()
        ..flushCompositingBits()
        ..flushPaint();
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
    binding
      ..skipSuperDrawFrame = false
      ..phase = EnginePhase.composite;
    binding.renderView
      ..child = null
      ..configuration = initialConfiguration;
    flushHitTestRegions(binding.rootPipelineOwner);
    isAutomaticPointerInterceptorsEnabled = initialInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = false;
  });

  Float64List? rootRegions() => debugLastHitTestRegionsFor(binding.rootPipelineOwner);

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

  bool isHitTestRegionBlock(TimedBlock b) => b.name.startsWith('HIT TEST REGIONS');

  int hitTestRegionTimelineCount() =>
      FlutterTimeline.debugCollect().timedBlocks.where(isHitTestRegionBlock).length;

  void layoutAndFlushRegions(PipelineOwner owner) {
    owner.flushLayout();
    flushHitTestRegions(owner);
  }

  void flushToPaint(PipelineOwner owner) {
    owner
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
  }

  ({RenderStack root, RenderBox leader}) followerOverPlatformView() {
    final link = LayerLink();
    final RenderBox leader = _at(
      const Offset(40, 50) & const Size(80, 40),
      RenderLeaderLayer(link: link),
    );
    return (
      root: _pvStack(1, [
        leader,
        _at(
          Offset.zero & const Size(80, 40),
          RenderFollowerLayer(link: link, offset: const Offset(10, 15), child: _hitTarget()),
        ),
      ]),
      leader: leader,
    );
  }

  void withScene(RenderView view, void Function(ui.Scene scene) fn) {
    final ui.Scene scene = view.debugLayer!.buildScene(binding.createSceneBuilder());
    try {
      fn(scene);
    } finally {
      scene.dispose();
    }
  }

  var nextFakeViewId = 100;

  /// Creates a [PipelineOwner] and [RenderView] showing [child], adopted by
  /// [parent] (if any) as in a multi-view app.
  PipelineOwner createViewOwner(
    RenderBox child, {
    PipelineOwner? parent,
    bool registerWithBinding = false,
    VoidCallback? onNeedVisualUpdate,
    void Function(ui.Scene scene)? onRender,
  }) {
    final owner = PipelineOwner(onNeedVisualUpdate: onNeedVisualUpdate);
    parent?.adoptChild(owner);
    final view = RenderView(
      configuration: _viewConfiguration(),
      view: _FakeFlutterView(viewId: nextFakeViewId++, onRender: onRender),
    );
    owner.rootNode = view;
    if (registerWithBinding) {
      binding.addRenderView(view);
    }
    view
      ..prepareInitialFrame()
      ..child = child;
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

  PipelineOwner createPvView(
    int viewId,
    Rect claim, {
    PipelineOwner? parent,
    bool registerWithBinding = false,
    PlatformViewRenderBox? pv,
    void Function(ui.Scene scene)? onRender,
  }) => createViewOwner(
    _stack([_at(_ltwh(0, 0, 300, 300), pv ?? _platformView(viewId)), _targetAt(claim)]),
    parent: parent,
    registerWithBinding: registerWithBinding,
    onRender: onRender,
  );

  List<Float64List?> regionsOf(List<PipelineOwner> owners) => [
    for (final o in owners) debugLastHitTestRegionsFor(o),
  ];

  List<List<PlatformViewRenderBox>> trackedOf(List<PipelineOwner> owners) => [
    for (final o in owners) attachedPlatformViewsFor(o).toList(),
  ];

  void moveInStack(RenderBox child, RenderStack parent, double left, double top) {
    (child.parentData! as StackParentData)
      ..left = left
      ..top = top;
    parent.markNeedsLayout();
  }

  group('gating and delivery', () {
    test('pass is gated by feature and platform flags, and debugAssertAllRenderVarsUnset '
        'catches leaked debug flag', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 100, 50);
      isAutomaticPointerInterceptorsEnabled = false;
      expect(regionsFor(_pvStack(1, [_targetAt(claim)])), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        isAutomaticPointerInterceptorsEnabled = true;
        expect(regionsAfterFrame(), isNull);
        expect(hitTestRegionTimelineCount(), 0);
      }

      debugEnableHitTestRegionsOnAllPlatforms = true;
      isAutomaticPointerInterceptorsEnabled = true;
      expect(regionsAfterFrame(), _oneGroup(1, [claim]));
      expect(hitTestRegionTimelineCount(), 1);

      bool checkUnset() => debugAssertAllRenderVarsUnset(
        'leaked',
        debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
      );
      expect(checkUnset, throwsFlutterError);
      debugEnableHitTestRegionsOnAllPlatforms = false;
      expect(checkUnset(), isTrue);
    });

    test('runs inside compositeFrame after buildScene and before FlutterView.render and semantics, '
        'skipping earlier phases', () {
      final SemanticsHandle semantics = binding.ensureSemantics();
      addTearDown(semantics.dispose);
      enableTimelineCollection();

      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final Rect extra = _ltwh(10, 20, 40, 20);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView();
      root.add(
        _at(
          extra,
          RenderSemanticsAnnotations(
            properties: const SemanticsProperties(label: 'tap', button: true),
            container: true,
            textDirection: TextDirection.ltr,
            child: _hitTarget(),
          ),
        ),
      );

      for (final phase in const <EnginePhase>[
        EnginePhase.layout,
        EnginePhase.compositingBits,
        EnginePhase.paint,
      ]) {
        phase == EnginePhase.layout ? layout(root) : pumpFrame(phase: phase);
        binding.pumpCompleteFrame();
        expect(rootRegions(), isNull, reason: 'should skip $phase');
      }

      final Float64List first = _oneGroup(1, [
        (const Offset(40, 50) + followerOffset) & size,
        extra,
      ]);
      pumpFrame(phase: EnginePhase.composite);
      expect(rootRegions(), first);

      moveInStack(leader, root, 120, 140);
      pumpFrame(phase: EnginePhase.paint);
      binding.pumpCompleteFrame();
      expect(rootRegions(), first);

      final Float64List second = _oneGroup(1, [
        (const Offset(120, 140) + followerOffset) & size,
        extra,
      ]);
      for (final phase in const <EnginePhase>[
        EnginePhase.flushSemantics,
        EnginePhase.sendSemanticsUpdate,
      ]) {
        root.markNeedsLayout();
        FlutterTimeline.debugReset();
        pumpFrame(phase: phase);
        expect(rootRegions(), second);
        final tracked = <TimedBlock>[
          for (final TimedBlock b in FlutterTimeline.debugCollect().timedBlocks)
            if (isHitTestRegionBlock(b) || b.name == 'COMPOSITING' || b.name == 'SEMANTICS (root)')
              b,
        ];
        // FlutterTimeline records blocks in finishSync() order.
        expect(
          tracked.map((TimedBlock b) => isHitTestRegionBlock(b) ? 'HIT TEST REGIONS' : b.name),
          ['HIT TEST REGIONS', 'COMPOSITING', 'SEMANTICS (root)'],
        );
        expect(tracked[0].start, greaterThanOrEqualTo(tracked[1].start));
        expect(tracked[0].end, lessThanOrEqualTo(tracked[1].end));
        expect(tracked[2].start, greaterThanOrEqualTo(tracked[1].end));
      }

      // Direct RenderView.compositeFrame flushes after buildScene and before FlutterView.render.
      final regionsAtRender = <Float64List?>[];
      final (root: RenderStack viewRoot, leader: RenderBox viewLeader) = followerOverPlatformView();
      late final PipelineOwner owner;
      owner = createViewOwner(
        viewRoot,
        onRender: (_) => regionsAtRender.add(debugLastHitTestRegionsFor(owner)),
      );
      void composite() {
        flushToPaint(owner);
        (owner.rootNode! as RenderView).compositeFrame();
      }

      composite();
      moveInStack(viewLeader, viewRoot, 120, 140);
      composite();
      isAutomaticPointerInterceptorsEnabled = false;
      composite();
      expect(regionsAtRender, [
        _oneGroup(1, [(const Offset(40, 50) + followerOffset) & size]),
        _oneGroup(1, [(const Offset(120, 140) + followerOffset) & size]),
        null,
      ]);
      expect(debugLastHitTestRegionsFor(owner), isNull);
    });

    test('custom drawFrame skipping super.drawFrame still flushes in compositeFrame', () {
      binding.skipSuperDrawFrame = true;
      final Rect claim = _ltwh(10, 20, 100, 50);
      final Float64List expected = _oneGroup(1, [claim]);
      layout(_pvStack(1, [_targetAt(claim)]), phase: EnginePhase.composite);
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);

      isAutomaticPointerInterceptorsEnabled = false;
      expect(rootRegions(), expected);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);
    });

    test('flushViewHitTestRegions scopes to one view, flushHitTestRegions recurses across nested '
        'owners, and detaching the last platform view clears cached regions', () {
      enableTimelineCollection();
      final Rect claim1 = _ltwh(10, 20, 100, 50);
      final Rect claim2 = _ltwh(30, 40, 70, 60);

      // Attach/detach lifecycle, raw payload encoding, and single-view scoping.
      final RenderStack parentRoot = _stack([_targetAt(claim1)]);
      final PipelineOwner parentOwner = createViewOwner(parentRoot);
      final PipelineOwner childOwner = createPvView(4, claim1, parent: parentOwner);
      void flushParentView() {
        final view = parentOwner.rootNode! as RenderView;
        flushToPaint(parentOwner);
        withScene(view, (ui.Scene scene) => flushViewHitTestRegions(parentOwner, view, scene));
      }

      flushParentView();
      expect(debugLastHitTestRegionsFor(parentOwner), isNull);

      final PlatformViewRenderBox pv7 = _platformView(7);
      parentRoot.insert(_at(_ltwh(0, 0, 300, 300), pv7));
      FlutterTimeline.debugReset();
      flushParentView();
      expect(
        debugLastHitTestRegionsFor(parentOwner),
        Float64List.fromList([7, 1, 10, 20, 110, 70]),
      );
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 1);

      parentRoot.remove(pv7);
      FlutterTimeline.debugReset();
      flushParentView();
      expect(debugLastHitTestRegionsFor(parentOwner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Rootless multi-level owner tree: root -> owner1 and root -> middle -> leaf.
      final root = PipelineOwner();
      addTearDown(root.dispose);
      final PipelineOwner owner1 = createPvView(1, claim1, parent: root);
      final middle = PipelineOwner();
      root.adoptChild(middle);
      addTearDown(() {
        root.dropChild(middle);
        middle.dispose();
      });
      final PipelineOwner leaf = createPvView(2, claim2, parent: middle);
      final Float64List expected1 = _oneGroup(1, [claim1]);
      final Float64List expected2 = _oneGroup(2, [claim2]);
      expect(
        [
          hasAttachedPlatformViews(root),
          hasAttachedPlatformViews(middle),
          hasAttachedPlatformViews(leaf),
        ],
        [false, false, true],
      );

      root.flushLayout();
      flushHitTestRegions(root);
      expect(regionsOf([owner1, leaf, middle, root]), [expected1, expected2, expected2, expected1]);

      isAutomaticPointerInterceptorsEnabled = false;
      flushHitTestRegions(root);
      expect(regionsOf([owner1, leaf, root]), [null, null, null]);
    });

    test('requestHitTestRegionsUpdate and pointer toggles request visual updates only when '
        'enabled, supported, and attached to an owner with an interceptable platform view', () {
      expect(() => requestHitTestRegionsUpdate(null), returnsNormally);

      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final pIgnorer = RenderIgnorePointer(ignoring: false);
      final pAbsorber = RenderAbsorbPointer(absorbing: false);
      final cIgnorer = RenderIgnorePointer(ignoring: false);
      final cAbsorber = RenderAbsorbPointer(absorbing: false);
      final PlatformViewRenderBox pv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final RenderStack childRoot = _stack([pv, cIgnorer, cAbsorber]);
      parent.rootNode = _stack([pIgnorer, pAbsorber]);
      child.rootNode = childRoot;
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });
      expect(child.semanticsOwner, isNull);

      void expectUpdates(void Function() action, int expectedChild) {
        parentUpdates = 0;
        childUpdates = 0;
        action();
        expect((parentUpdates, childUpdates), (0, expectedChild));
      }

      void setChildPointers(bool value) {
        cIgnorer.ignoring = value;
        cAbsorber.absorbing = value;
      }

      void probeChild(bool value) {
        requestHitTestRegionsUpdate(child);
        setChildPointers(value);
      }

      expectUpdates(() => probeChild(true), 0);

      // Opaque PV on child enables updates only on child; same-value sets are no-ops.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expectUpdates(() {
        pIgnorer.ignoring = true;
        pAbsorber.absorbing = true;
        requestHitTestRegionsUpdate(parent);
      }, 0);
      expectUpdates(() => probeChild(false), 3);
      expectUpdates(() => setChildPointers(false), 0);

      pv.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expectUpdates(() => requestHitTestRegionsUpdate(child), 1);

      isAutomaticPointerInterceptorsEnabled = false;
      expectUpdates(() => probeChild(true), 0);
      isAutomaticPointerInterceptorsEnabled = true;

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expectUpdates(() => probeChild(false), 0);
        // Restore state while disabled so subsequent assertions see identical
        // state on both VM and Web.
        setChildPointers(true);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expectUpdates(() => probeChild(false), 0);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      childRoot
        ..remove(cIgnorer)
        ..remove(cAbsorber);
      expectUpdates(() => setChildPointers(true), 0);
      childRoot.remove(pv);
      expectUpdates(() => requestHitTestRegionsUpdate(child), 0);
    });

    test('requestHitTestRegionsUpdate and pointer toggles handle null callbacks, disposed owners, '
        'and re-entrant detaches', () {
      final silentIgnorer = RenderIgnorePointer(ignoring: false);
      final silentAbsorber = RenderAbsorbPointer(absorbing: false);
      final silentOwner = PipelineOwner()
        ..rootNode = _stack([_platformView(1), silentIgnorer, silentAbsorber]);
      expect(() {
        requestHitTestRegionsUpdate(silentOwner);
        silentIgnorer.ignoring = true;
        silentAbsorber.absorbing = true;
      }, returnsNormally);
      silentOwner
        ..rootNode = null
        ..dispose();

      var disposedUpdates = 0;
      final disposedOwner = PipelineOwner(onNeedVisualUpdate: () => disposedUpdates += 1)
        ..dispose();
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);

      var reentrantUpdates = 0;
      void Function()? onUpdate;
      final PlatformViewRenderBox pv = _platformView(2);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final RenderStack root = _stack([_at(_ltwh(0, 0, 200, 200), pv), ignorer, absorber]);
      final PipelineOwner owner = createViewOwner(
        root,
        onNeedVisualUpdate: () {
          reentrantUpdates += 1;
          onUpdate?.call();
        },
      );
      addTearDown(() => onUpdate = null);

      for (final (next, expectedTracked) in [
        (PlatformViewHitTestBehavior.transparent, false),
        (PlatformViewHitTestBehavior.opaque, true),
      ]) {
        if (!pv.attached) {
          root.insert(_at(_ltwh(0, 0, 200, 200), pv));
        }
        flushToPaint(owner);
        bool? tracked;
        onUpdate = () {
          onUpdate = null;
          tracked = hasAttachedPlatformViews(owner);
          root.remove(pv);
        };
        pv.hitTestBehavior = next;
        expect(tracked, expectedTracked);
        expect(attachedPlatformViewsFor(owner), isEmpty);
      }

      root.insert(_at(_ltwh(0, 0, 200, 200), pv));
      flushToPaint(owner);
      int? updatesFromAbsorber;
      onUpdate = () {
        onUpdate = null;
        root.remove(pv);
        final before = reentrantUpdates;
        absorber.absorbing = true;
        updatesFromAbsorber = reentrantUpdates - before;
      };
      ignorer.ignoring = true;
      expect(updatesFromAbsorber, 0);
      expect(hasAttachedPlatformViews(owner), isFalse);
    });

    test('transparent platform views are excluded from tracking and the pass, while opaque and '
        'translucent views are tracked dynamically', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 100, 50);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final RenderStack root = _stack([_at(_ltwh(0, 0, 300, 300), pv1), _targetAt(claim)]);
      final PipelineOwner owner = createViewOwner(root);
      final Float64List expected1 = _oneGroup(1, [claim]);

      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), isEmpty);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
      expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isFalse);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), [pv1]);
      expect(debugLastHitTestRegionsFor(owner), expected1);
      expect(hitTestRegionTimelineCount(), 1);
      expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      final translucentResult = BoxHitTestResult();
      expect(pv1.hitTest(translucentResult, position: Offset.zero), isFalse);
      expect(translucentResult.path.map((HitTestEntry e) => e.target), [pv1]);
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), expected1);

      // Idempotent set keeps pv1 registered once; multiple PVs track by identity.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      final PlatformViewRenderBox pv2 = _platformView(2);
      root.insert(_at(_ltwh(0, 0, 300, 300), pv2));
      expect(attachedPlatformViewsFor(owner).toSet(), {pv1, pv2});

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root.remove(pv1);
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(attachedPlatformViewsFor(owner), [pv2]);

      root.remove(pv2);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), isEmpty);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test('detaching, mutating hitTestBehavior, and reparenting across pipeline owners keeps '
        'tracking accurate', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(5);
      final RenderStack root1 = _stack([_at(_ltwh(0, 0, 300, 300), pv), _targetAt(claim)]);
      final RenderStack root2 = _stack([_targetAt(claim)]);
      final PipelineOwner owner1 = createViewOwner(root1);
      final PipelineOwner owner2 = createViewOwner(root2);
      final Float64List expected = _oneGroup(5, [claim]);

      layoutAndFlushRegions(owner1);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      // Opaque -> detach -> transparent -> attach to owner2.
      root1.remove(pv);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root2.insert(_at(_ltwh(0, 0, 300, 300), pv));
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner1);
      layoutAndFlushRegions(owner2);
      expect(trackedOf([owner1, owner2]), [<PlatformViewRenderBox>[], <PlatformViewRenderBox>[]]);
      expect(regionsOf([owner1, owner2]), [null, null]);
      expect(hitTestRegionTimelineCount(), 0);

      // Transparent -> detach -> opaque -> reattach to owner1; direct reparenting to owner2.
      root2.remove(pv);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      root1.insert(_at(_ltwh(0, 0, 300, 300), pv));
      layoutAndFlushRegions(owner1);
      expect(attachedPlatformViewsFor(owner1), [pv]);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      root1.remove(pv);
      root2.insert(_at(_ltwh(0, 0, 300, 300), pv));
      layoutAndFlushRegions(owner1);
      layoutAndFlushRegions(owner2);
      expect(trackedOf([owner1, owner2]), [
        <PlatformViewRenderBox>[],
        [pv],
      ]);
      expect(regionsOf([owner1, owner2]), [null, expected]);
    });

    test('registration, RenderView.detach, and flushViewHitTestRegions enforce invariants', () {
      final Rect claim = _ltwh(10, 20, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createPvView(1, claim, pv: pv1);
      final PipelineOwner owner2 = createPvView(2, claim, pv: pv2);
      final view2 = owner2.rootNode! as RenderView;
      flushToPaint(owner2);
      expect(hasAttachedPlatformViews(null), isFalse);

      withScene(view2, (ui.Scene scene) {
        expect(() => flushViewHitTestRegions(owner1, view2, scene), throwsAssertionError);
      });
      expect(() => registerAttachedPlatformView(owner1, pv1), throwsAssertionError);
      expect(() => unregisterAttachedPlatformView(owner1, pv2), throwsAssertionError);
      expect(trackedOf([owner1, owner2]), [
        [pv1],
        [pv2],
      ]);

      // Detaching a RenderView clears cached regions even when the debug flag
      // is already off, so reattaching never exposes stale regions.
      var standaloneRenders = 0;
      final PipelineOwner standaloneOwner = createPvView(
        9,
        claim,
        onRender: (_) => standaloneRenders += 1,
      );
      final standaloneView = standaloneOwner.rootNode! as RenderView;
      flushToPaint(standaloneOwner);
      standaloneView.compositeFrame();
      expect(debugLastHitTestRegionsFor(standaloneOwner), _oneGroup(9, [claim]));

      debugEnableHitTestRegionsOnAllPlatforms = false;
      standaloneView.child = null;
      standaloneOwner.rootNode = null;
      debugEnableHitTestRegionsOnAllPlatforms = true;

      final reattachedOwner = PipelineOwner()..rootNode = standaloneView;
      expect(debugLastHitTestRegionsFor(reattachedOwner), isNull);
      reattachedOwner
        ..rootNode = null
        ..dispose();
      // Clearing an already-cleared root is a safe no-op.
      expect(() => clearHitTestRegionsForRoot(standaloneView), returnsNormally);

      withScene(standaloneView, (ui.Scene scene) {
        expect(() => flushViewHitTestRegions(null, standaloneView, scene), returnsNormally);
      });
      standaloneView.compositeFrame();
      expect(standaloneRenders, 2);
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
      // tearDown restored the value the test started with, not a hardcoded false.
      expect(restored, isTrue);
    });

    test('multi-view compositeFrame flushes independently on behavior swaps and flag toggles', () {
      final Rect claim1 = _ltwh(10, 20, 50, 40);
      final Rect claim2 = _ltwh(30, 40, 70, 60);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createPvView(
        1,
        claim1,
        pv: pv1,
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final PipelineOwner owner2 = createPvView(
        2,
        claim2,
        pv: pv2,
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final Float64List expected1 = _oneGroup(1, [claim1]);
      final Float64List expected2 = _oneGroup(2, [claim2]);

      final owners = [owner1, owner2];
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, expected2]);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [expected1, null]);

      isAutomaticPointerInterceptorsEnabled = false;
      expect(regionsOf(owners), [expected1, null]);
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);

      isAutomaticPointerInterceptorsEnabled = true;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      binding.phase = EnginePhase.paint;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);

      binding.phase = EnginePhase.composite;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [expected1, expected2]);

      // Leave the flag off so tearDown restoration is exercised.
      isAutomaticPointerInterceptorsEnabled = false;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);
    });
  });

  group('geometry', () {
    test('only content painted after and overlapping a platform view claims, grouped under the '
        'most recent platform view in physical pixels', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final Rect buttonOverPv1 = _ltwh(20, 30, 80, 40);
      final Rect overhangingClaim = _ltwh(0, 0, 800, 600);
      final Rect dialogHeader = _ltwh(100, 100, 200, 40);
      final Rect buttonOverPv2 = _ltwh(120, 160, 50, 30);
      // Painted after PV2 but only overlaps PV1: still attributed to PV2.
      final Rect onlyOverPv1 = _ltwh(320, 20, 40, 40);
      expect(
        regionsFor(
          _stack([
            _targetAt(_ltwh(10, 20, 80, 40)), // Below PV1.
            _pvAt(_ltwh(0, 0, 400, 400), 1),
            _targetAt(_ltwh(450, 450, 50, 50)), // Beside PV1.
            _targetAt(buttonOverPv1),
            _targetAt(overhangingClaim), // Sent whole, not clipped to PV1.
            _targetAt(dialogHeader),
            _pvAt(_ltwh(100, 140, 200, 200), 2),
            _targetAt(buttonOverPv2),
            _targetAt(onlyOverPv1),
          ]),
        ),
        _payload({
          1: [buttonOverPv1, overhangingClaim, dialogHeader],
          2: [buttonOverPv2, onlyOverPv1],
        }, scale: 2.0),
      );
    });

    test('paint clips, empty boxes, edge-touching boxes, singular/non-finite transforms, '
        'and unlaid-out roots are handled accurately', () {
      RenderBox clippedAway(RenderBox child) => RenderClipRect(child: _translated(200, 200, child));

      expect(
        regionsFor(
          _stack([
            _at(_ltwh(0, 0, 50, 50), clippedAway(_platformView(1))),
            _targetAt(_ltwh(210, 210, 50, 50)),
            _pvAt(_ltwh(0, 0, 300, 300), 2),
            _at(_ltwh(10, 10, 50, 50), clippedAway(_hitTarget())),
            _at(_ltwh(100, 100, 60, 60), RenderClipRect(child: _translated(30, 30, _hitTarget()))),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltrb(130, 130, 160, 160)],
        }),
      );

      final RenderStack emptyRoot = _stack([_pvAt(Rect.zero, 1), _targetAt(_ltwh(0, 0, 100, 50))]);
      expect(regionsFor(emptyRoot), isNull);
      emptyRoot
        ..add(_pvAt(_ltwh(0, 0, 300, 300), 2))
        ..add(_targetAt(_ltwh(50, 50, 0, 0)));
      expect(regionsAfterFrame(), _oneGroup(2, []));

      final Rect claim = _ltwh(120, 120, 80, 40);
      final Rect pvRect = _ltrb(100, 100, 300, 300);
      for (final (String label, Matrix4 matrix) in [
        ('zero X scale', Matrix4.diagonal3Values(0, 1, 1)),
        ('zero Y scale', Matrix4.diagonal3Values(1, 0, 1)),
        ('zero matrix', Matrix4.zero()),
        ('rank-deficient 2D shear', Matrix4(1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)),
        ('90-degree Y rotation', Matrix4(0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 0, 1)),
        ('infinite translation', Matrix4.translationValues(double.infinity, 0, 0)),
        ('NaN translation', Matrix4.translationValues(double.nan, 0, 0)),
      ]) {
        final RenderStack sole = _stack([
          _at(pvRect, RenderTransform(transform: matrix, child: _platformView(2))),
        ]);
        layout(sole);
        expect(computeHitTestRegions(sole), isNull, reason: label);

        final RenderStack between = _stack([
          _pvAt(pvRect, 1),
          _at(pvRect, RenderTransform(transform: matrix, child: _platformView(2))),
          _at(claim, RenderTransform(transform: matrix, child: _hitTarget())),
          _targetAt(claim),
        ]);
        layout(between);
        expect(computeHitTestRegions(between), _oneGroup(1, [claim]), reason: label);
      }

      // Edge- and corner-touching boxes do not overlap; 1px interior overlap does.
      final RenderStack edgeRoot = _stack([
        _pvAt(pvRect, 1),
        for (final r in [
          _ltrb(50, 100, 100, 300),
          _ltrb(100, 50, 300, 100),
          _ltrb(300, 100, 350, 300),
          _ltrb(100, 300, 300, 350),
          _ltrb(300, 300, 350, 350),
        ])
          _targetAt(r),
      ]);
      expect(regionsFor(edgeRoot), _oneGroup(1, []));
      final Rect onePixelOverlap = _ltrb(299, 299, 350, 350);
      edgeRoot.add(_targetAt(onePixelOverlap));
      expect(regionsAfterFrame(), _oneGroup(1, [onePixelOverlap]));

      // Unlaid-out root RenderClipRect returns null without throwing.
      final PlatformViewRenderBox laidOutPv = _platformView(1);
      layout(laidOutPv);
      binding.renderView.child = null;
      final unlaidOutRoot = RenderClipRect(child: laidOutPv);
      final unlaidOutOwner = PipelineOwner()..rootNode = unlaidOutRoot;
      flushHitTestRegions(unlaidOutOwner);
      expect(debugLastHitTestRegionsFor(unlaidOutOwner), isNull);
      unlaidOutOwner
        ..rootNode = null
        ..dispose();
      unlaidOutRoot.child = null;
    });

    test('RenderBox hit bounds clip Flutter claims without clipping overflowing platform views '
        'across containers, clip modes, and devicePixelRatios', () {
      RenderBox verifyCase(
        String label,
        RenderBox root,
        Map<int, List<Rect>> expected, {
        double dpr = 1.0,
      }) {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: dpr);
        expect(regionsFor(root), _payload(expected, scale: dpr), reason: label);
        return root;
      }

      verifyCase(
        'overflowing children across Clip.none Stack, OverflowBox, and hardEdge Stack at 2x DPR',
        _stack([
          _at(
            _ltwh(0, 0, 100, 100),
            _stack([
              _pvAt(_ltwh(0, 0, 250, 100), 1),
              _targetAt(_ltwh(50, 20, 120, 40)),
              _targetAt(_ltwh(130, 20, 50, 40)),
              _at(_ltwh(50, 60, 100, 60), RenderAbsorbPointer()),
            ], clipBehavior: Clip.none),
          ),
          _targetAt(_ltwh(150, 20, 60, 40)),
          _at(_ltwh(0, 150, 100, 100), _overflowBox(250, 100, _platformView(2))),
          _at(_ltwh(0, 150, 80, 60), _overflowBox(160, 60, _hitTarget())),
          _at(_ltwh(0, 210, 80, 40), _overflowBox(160, 40, RenderAbsorbPointer())),
          _at(
            _ltwh(150, 150, 40, 40),
            _overflowBox(
              150,
              40,
              RenderPadding(padding: const EdgeInsets.only(left: 100), child: _hitTarget()),
            ),
          ),
          _targetAt(_ltwh(150, 170, 60, 40)),
          _at(_ltwh(0, 300, 100, 100), _stack([_pvAt(_ltwh(0, 0, 250, 100), 3)])),
          _targetAt(_ltwh(150, 320, 60, 40)),
          _targetAt(_ltwh(20, 320, 40, 40)),
        ]),
        {
          1: [_ltrb(50, 20, 100, 60), _ltrb(50, 60, 100, 100), _ltwh(150, 20, 60, 40)],
          2: [_ltrb(0, 150, 80, 210), _ltrb(0, 210, 80, 250), _ltwh(150, 170, 60, 40)],
          3: [_ltwh(20, 320, 40, 40)],
        },
        dpr: 2.0,
      );

      final RenderBox absorbOverflowRoot = verifyCase(
        'AbsorbPointer wrapping overflowing platform views',
        _stack([
          _at(
            _ltwh(0, 0, 100, 100),
            _stack([
              _at(_ltwh(0, 0, 220, 100), RenderAbsorbPointer(child: _platformView(1))),
            ], clipBehavior: Clip.none),
          ),
          _targetAt(_ltwh(130, 20, 60, 40)),
          _at(
            _ltwh(0, 150, 100, 100),
            RenderAbsorbPointer(child: _overflowBox(220, 100, _platformView(2))),
          ),
          _targetAt(_ltwh(130, 170, 60, 40)),
        ]),
        {
          1: [_ltrb(0, 0, 100, 100), _ltwh(130, 20, 60, 40)],
          2: [_ltrb(0, 150, 100, 250), _ltwh(130, 170, 60, 40)],
        },
      );
      // Verify Flutter hit-testing matches: inside the absorber (50, 50) and
      // over the sibling target (150, 40) hit, while the overflowing PV area
      // outside the absorber's bounds (150, 80) misses.
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(50, 50)),
        isTrue,
      );
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(150, 40)),
        isTrue,
      );
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(150, 80)),
        isFalse,
      );

      RenderBox clipNone(RenderBox child) => RenderClipRect(clipBehavior: Clip.none, child: child);
      final RenderBox nestedClip = RenderClipRect(
        child: _translated(
          50,
          0,
          clipNone(
            _translated(
              -30,
              0,
              _stack([
                _pvAt(_ltwh(0, 0, 150, 100), 2),
                _targetAt(_ltwh(0, 0, 150, 100)),
              ], clipBehavior: Clip.none),
            ),
          ),
        ),
      );
      final RenderBox clipNoneRoot = verifyCase(
        'Clip.none RenderClipRect and nested RenderClipRect',
        _stack([
          _at(_ltwh(0, 0, 100, 100), clipNone(_translated(60, 0, _platformView(1)))),
          _at(_ltwh(0, 0, 100, 100), clipNone(_translated(60, 0, _hitTarget()))),
          _targetAt(_ltwh(110, 20, 40, 40)),
          _at(_ltwh(0, 150, 150, 100), nestedClip),
          _targetAt(_ltwh(25, 170, 20, 20)),
          _targetAt(_ltwh(155, 170, 20, 20)),
        ]),
        {
          1: [_ltrb(60, 0, 100, 100), _ltwh(110, 20, 40, 40)],
          2: [_ltrb(50, 150, 150, 250), _ltwh(25, 170, 20, 20)],
        },
      );
      // Inside the Clip.none RenderClipRect bounds (80, 80) hits; outside its
      // own RenderBox bounds (120, 80) misses even though painting is unclipped.
      expect(clipNoneRoot.hitTest(BoxHitTestResult(), position: const Offset(80, 80)), isTrue);
      expect(clipNoneRoot.hitTest(BoxHitTestResult(), position: const Offset(120, 80)), isFalse);
    });

    test('RenderTransform, RenderFractionalTranslation, and RenderFollowerLayer hit-test outside '
        'their own bounds (including negative scales), while enclosing RenderBoxes still clip', () {
      final link = LayerLink();
      final RenderBox directTarget = _hitTarget();
      final RenderBox wrappedTarget = _hitTarget();
      final RenderBox mirroredTarget = _hitTarget();
      RenderBox tight60x40(RenderBox child) => RenderConstrainedBox(
        additionalConstraints: const BoxConstraints.tightFor(width: 60, height: 40),
        child: child,
      );
      RenderBox mirrorX(RenderBox child) =>
          RenderTransform(transform: Matrix4.diagonal3Values(-1, 1, 1), child: child);

      final RenderStack root = _stack([
        _pvAt(_ltwh(0, 0, 500, 350), 1),
        _at(_ltwh(10, 10, 50, 40), _translated(100, 0, directTarget)),
        _at(
          _ltwh(10, 80, 50, 40),
          RenderFractionalTranslation(translation: const Offset(2, 0), child: _hitTarget()),
        ),
        _at(_ltwh(110, 150, 50, 40), RenderLeaderLayer(link: link)),
        _at(
          _ltwh(10, 150, 50, 40),
          RenderFollowerLayer(link: link, offset: const Offset(20, 10), child: _hitTarget()),
        ),
        _at(_ltwh(10, 220, 60, 40), tight60x40(_translated(100, 0, wrappedTarget))),
        _at(_ltwh(10, 270, 60, 40), tight60x40(_translated(30, 0, _hitTarget()))),
        // Mirroring around x=350 maps stack [0, 100] -> [250, 350] and child
        // [60, 160] -> [190, 290]; stack hit bounds clip the claim to [250, 290].
        _at(
          _ltwh(350, 20, 100, 100),
          mirrorX(_stack([_at(_ltwh(60, 10, 100, 40), mirroredTarget)], clipBehavior: Clip.none)),
        ),
        _at(
          _ltwh(200, 380, 100, 100),
          mirrorX(_stack([_pvAt(_ltwh(0, 0, 160, 80), 2)], clipBehavior: Clip.none)),
        ),
        _targetAt(_ltwh(50, 390, 40, 40)),
      ]);

      expect(
        regionsFor(root),
        _payload({
          1: [
            _ltwh(110, 10, 50, 40),
            _ltwh(110, 80, 50, 40),
            _ltwh(130, 160, 50, 40),
            _ltrb(40, 270, 70, 310),
            _ltrb(250, 30, 290, 70),
          ],
          2: [_ltwh(50, 390, 40, 40)],
        }),
      );
      expect(_hitTargetsAt(root, const Offset(130, 30)), contains(directTarget));
      expect(_hitTargetsAt(root, const Offset(130, 240)), isNot(contains(wrappedTarget)));
      expect(_hitTargetsAt(root, const Offset(270, 50)), contains(mirroredTarget));
      expect(_hitTargetsAt(root, const Offset(220, 50)), isNot(contains(mirroredTarget)));
    });

    test('zero-sized RenderBox ancestors block Flutter claims even under rotation, '
        'without clipping overflowing platform views', () {
      RenderBox rotatedZeroWidth(RenderBox child) => RenderTransform(
        transform: Matrix4.rotationZ(math.pi / 4),
        child: RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 0, height: 100),
          child: child,
        ),
      );

      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(50, 50, 0, 0), _overflowBox(80, 80, _hitTarget())),
            _at(_ltwh(50, 150, 0, 0), _overflowBox(80, 80, RenderAbsorbPointer())),
            _at(_ltwh(200, 100, 0, 100), rotatedZeroWidth(_overflowBox(100, 100, _hitTarget()))),
          ]),
        ),
        _oneGroup(1, []),
      );
      expect(
        regionsFor(
          _stack([
            _at(_ltwh(20, 20, 0, 0), _overflowBox(120, 80, _platformView(2))),
            _targetAt(_ltwh(40, 30, 50, 40)),
            _at(
              _ltwh(200, 200, 0, 100),
              rotatedZeroWidth(_overflowBox(120, 120, _platformView(3))),
            ),
            _targetAt(_ltwh(210, 290, 40, 40)),
          ]),
        ),
        _payload({
          2: [_ltwh(40, 30, 50, 40)],
          3: [_ltwh(210, 290, 40, 40)],
        }),
      );
    });
  });

  group('claim rules', () {
    test('ignored, translucent, offstage, empty, and unlaid-out content claims nothing', () {
      final unlaidOutAbsorber = RenderAbsorbPointer();
      final unlaidOutIgnorer = RenderIgnorePointer();
      addTearDown(() {
        unlaidOutAbsorber.dispose();
        unlaidOutIgnorer.dispose();
      });
      expect(computeHitTestRegions(unlaidOutAbsorber), isNull);
      expect(computeHitTestRegions(unlaidOutIgnorer), isNull);

      final Rect overlay = _ltwh(10, 20, 100, 50);
      final Rect childlessAbsorber = _ltwh(20, 90, 80, 40);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(overlay, RenderIgnorePointer(child: _hitTarget())),
            _targetAt(overlay, behavior: HitTestBehavior.translucent),
            _at(overlay, RenderOffstage(child: _hitTarget())),
            _at(overlay, RenderOffstage(child: _platformView(2))),
            _at(_ltwh(50, 50, 0, 0), RenderAbsorbPointer()),
            _at(childlessAbsorber, RenderAbsorbPointer()),
            _at(_ltwh(120, 20, 80, 40), RenderAbsorbPointer(absorbing: false)),
            _at(_ltwh(120, 80, 80, 40), RenderIgnorePointer()),
            _at(_ltwh(120, 140, 80, 40), RenderIgnorePointer(ignoring: false)),
          ]),
        ),
        _oneGroup(1, [childlessAbsorber]),
      );
    });

    test('IgnorePointer and AbsorbPointer nesting, post-order claims, and transforms', () {
      final Rect absorber = _ltwh(100, 100, 200, 200);
      final Rect barrier = _ltwh(0, 0, 800, 600);
      RenderAbsorbPointer absorbingOver(int viewId) => RenderAbsorbPointer(
        child: _stack([_pvAt(_ltwh(0, 0, 200, 200), viewId), _targetAt(_ltwh(10, 10, 40, 40))]),
      );

      // Absorbing AbsorbPointer over PV2/sole PV claims post-order; clipped/translated claims own bounds.
      expect(
        regionsFor(_pvStack(1, [_at(absorber, absorbingOver(2)), _targetAt(barrier)])),
        _payload({
          1: [],
          2: [absorber, barrier],
        }),
      );
      expect(regionsFor(_stack([_at(absorber, absorbingOver(3))])), _oneGroup(3, [absorber]));

      final RenderBox scaledPv = RenderTransform(
        transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
        child: _stack([_pvAt(_ltwh(0, 0, 200, 200), 2)]),
      );
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(50, 50, 200, 200),
              RenderClipRect(child: _translated(20, 30, RenderAbsorbPointer(child: scaledPv))),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltrb(70, 80, 250, 250)],
        }),
      );

      // PV inside ignoring IgnorePointer still starts a group; inner blocking/non-blocking children stay suppressed.
      expect(
        regionsFor(
          _stack([
            _at(
              _ltwh(0, 0, 300, 300),
              RenderIgnorePointer(
                child: _stack([
                  _pvAt(_ltwh(0, 0, 300, 300), 1),
                  _at(_ltwh(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
                  _at(
                    _ltwh(70, 10, 50, 50),
                    RenderAbsorbPointer(absorbing: false, child: _hitTarget()),
                  ),
                  _at(
                    _ltwh(130, 10, 50, 50),
                    RenderIgnorePointer(ignoring: false, child: _hitTarget()),
                  ),
                  _at(_ltwh(120, 80, 60, 60), RenderAbsorbPointer(child: _platformView(2))),
                ]),
              ),
            ),
            _at(
              _ltwh(200, 200, 150, 150),
              RenderAbsorbPointer(
                child: _stack([
                  _at(_ltwh(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
                ]),
              ),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltwh(200, 200, 150, 150)],
        }),
      );
    });

    test('toggling IgnorePointer.ignoring and AbsorbPointer.absorbing updates claims on the next '
        'frame', () {
      final Rect outerRect = _ltwh(10, 10, 300, 300);
      final outerAbsorber = RenderAbsorbPointer(
        absorbing: false,
        child: _stack([
          _at(_ltwh(10, 10, 80, 40), RenderAbsorbPointer(child: _hitTarget())),
          _at(_ltwh(100, 100, 120, 120), RenderAbsorbPointer(child: _platformView(2))),
        ]),
      );
      final Float64List innerExpected = _payload({
        1: [_ltwh(20, 20, 80, 40)],
        2: [_ltwh(110, 110, 120, 120)],
      });
      expect(regionsFor(_pvStack(1, [_at(outerRect, outerAbsorber)])), innerExpected);
      outerAbsorber.absorbing = true;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [],
          2: [outerRect],
        }),
      );
      outerAbsorber.absorbing = false;
      expect(regionsAfterFrame(), innerExpected);

      final Rect outerOverlay = _ltwh(250, 250, 100, 100);
      final ignorer = RenderIgnorePointer(
        child: _stack([
          _targetAt(_ltwh(10, 10, 60, 40)),
          _pvAt(_ltwh(100, 100, 150, 150), 2),
          _at(_ltwh(110, 110, 40, 40), RenderIgnorePointer(ignoring: false, child: _hitTarget())),
        ]),
      );
      final Float64List ignoredExpected = _payload({
        1: [],
        2: [outerOverlay],
      });
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(50, 50, 300, 300), RenderAbsorbPointer(absorbing: false, child: ignorer)),
            _targetAt(outerOverlay),
          ]),
        ),
        ignoredExpected,
      );
      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [_ltwh(60, 60, 60, 40)],
          2: [_ltwh(160, 160, 40, 40), outerOverlay],
        }),
      );
      ignorer.ignoring = true;
      expect(regionsAfterFrame(), ignoredExpected);
    });

    test('computeHitTestRegions skips transparent and non-hit-testable platform views as roots, '
        'siblings, and inside IgnorePointer or AbsorbPointer', () {
      PlatformViewRenderBox transparentPv(int id) =>
          _platformView(id, hitTestBehavior: PlatformViewHitTestBehavior.transparent);

      for (final (int id, bool nonHit) in [(1, false), (2, true)]) {
        PlatformViewRenderBox makePv() =>
            nonHit ? _NonHitTestablePlatformViewRenderBox(id) : transparentPv(id);
        final PlatformViewRenderBox directRoot = makePv();
        layout(directRoot);
        expect(computeHitTestRegions(directRoot), isNull);
        for (final sole in <RenderBox>[
          _stack([_at(_ltwh(0, 0, 200, 200), RenderAbsorbPointer(child: makePv()))]),
          _stack([
            _at(_ltwh(0, 0, 300, 300), RenderIgnorePointer(child: makePv())),
            _targetAt(_ltwh(20, 20, 80, 40)),
          ]),
        ]) {
          expect(regionsFor(sole), isNull);
          expect(computeHitTestRegions(sole), isNull);
        }
      }
      final PlatformViewRenderBox opaqueRoot = _platformView(3);
      layout(opaqueRoot);
      expect(computeHitTestRegions(opaqueRoot), _oneGroup(3, []));

      final Rect claimOverPv1 = _ltwh(120, 10, 50, 50);
      final Rect overlappingAbsorber = _ltwh(100, 100, 120, 80);
      final Rect claimOverPv3 = _ltwh(10, 310, 50, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv3 = _platformView(
        3,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      final nonHit7 = _NonHitTestablePlatformViewRenderBox(7);
      final nonHit8 = _NonHitTestablePlatformViewRenderBox(8);
      final Float64List? regions = regionsFor(
        _stack([
          _at(_ltwh(0, 0, 200, 200), pv1),
          _at(_ltwh(100, 0, 300, 200), transparentPv(2)),
          _at(_ltwh(100, 0, 300, 200), nonHit7),
          _targetAt(claimOverPv1),
          // Only over transparent/non-hit-testable PVs (outside pv1): no claim.
          _targetAt(_ltwh(250, 10, 50, 50)),
          _at(_ltwh(250, 100, 100, 80), RenderAbsorbPointer(child: nonHit8)),
          _at(
            overlappingAbsorber,
            RenderAbsorbPointer(
              child: _stack([
                _at(_ltwh(0, 0, 120, 80), transparentPv(9)),
                _targetAt(_ltwh(10, 10, 40, 40)),
              ]),
            ),
          ),
          _at(_ltwh(0, 0, 200, 200), RenderIgnorePointer(child: transparentPv(10))),
          _at(_ltwh(0, 300, 200, 200), pv3),
          _targetAt(claimOverPv3),
        ]),
      );
      // Transparent PVs are untracked; opaque non-hit-testable PVs are tracked
      // by behavior but skipped during computeHitTestRegions via hitTestSelf.
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner).toSet(), {
        pv1,
        pv3,
        nonHit7,
        nonHit8,
      });
      expect(
        regions,
        _payload({
          1: [claimOverPv1, overlappingAbsorber],
          3: [claimOverPv3],
        }),
      );
    });
  });
}
