// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// These tests drive the hit-test region pass through real widgets (routes,
// showGeneralDialog and its barrier, overlays, and followers) and verify
// AutomatedTestWidgetsFlutterBinding frame-phase and deferFirstFrame
// integration. The geometry, claim rules and bookkeeping are covered in
// test/rendering/hit_test_regions_test.dart.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/_hit_test_regions.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';

// Widgets are positioned in logical pixels but regions are in physical
// pixels; a ratio other than 1 checks the conversion.
const double _devicePixelRatio = 2.0;

/// The regions computed by the last frame: for each platform view, in paint
/// order, the distinct rects claimed over it, in logical pixels.
///
/// Rects are deduplicated because some widgets, such as [ModalBarrier], are
/// built from several nested boxes that each claim the same rect.
Map<int, Set<Rect>> _lastRegions() {
  final Float64List payload = _lastPayload()!;
  double logicalAt(int i) => payload[i] / _devicePixelRatio;
  final regions = <int, Set<Rect>>{};
  for (var i = 0; i < payload.length;) {
    final Set<Rect> rects = regions[payload[i].toInt()] = <Rect>{};
    final int end = i + 2 + 4 * payload[i + 1].toInt();
    for (i += 2; i < end; i += 4) {
      rects.add(Rect.fromLTRB(logicalAt(i), logicalAt(i + 1), logicalAt(i + 2), logicalAt(i + 3)));
    }
  }
  return regions;
}

Float64List? _lastPayload() =>
    debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner);

Widget _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
  PlatformViewController? controller,
}) {
  assert(controller == null || controller.viewId == viewId);
  return PlatformViewSurface(
    controller: controller ?? FakePlatformViewController(viewId),
    hitTestBehavior: hitTestBehavior,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

Widget _positioned(Rect rect, Widget child) => Positioned.fromRect(rect: rect, child: child);

Widget _opaqueTarget(Rect rect) =>
    _positioned(rect, const Listener(behavior: HitTestBehavior.opaque));

Widget _stackOverPlatformView(List<Widget> overlays, {Widget? platformView}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Stack(
    children: <Widget>[
      _positioned(const Rect.fromLTWH(0, 0, 500, 500), platformView ?? _platformView(1)),
      ...overlays,
    ],
  ),
);

Widget _app(Widget home) => WidgetsApp(
  color: const Color(0xFF000000),
  pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (BuildContext context, _, _) => builder(context),
  ),
  home: home,
);

void _openDismissibleDialog(BuildContext context, Widget child) {
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    pageBuilder: (_, _, _) => child,
  );
}

class _PaintCounter extends CustomPainter {
  int count = 0;

  @override
  void paint(Canvas canvas, Size size) => count += 1;

  @override
  bool shouldRepaint(_PaintCounter oldDelegate) => false;
}

void main() {
  // Must reset through addTearDown: the binding verifies that debug variables
  // are unset before tearDown callbacks run.
  void enablePass(WidgetTester tester) {
    final bool wasEnabled = isAutomaticPointerInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = true;
    isAutomaticPointerInterceptorsEnabled = true;
    tester.view.devicePixelRatio = _devicePixelRatio;
    tester.view.physicalSize = const Size(800, 600) * _devicePixelRatio;
    addTearDown(() {
      isAutomaticPointerInterceptorsEnabled = wasEnabled;
      debugEnableHitTestRegionsOnAllPlatforms = false;
      tester.view.reset();
    });
  }

  void enableTimelineCollection() {
    FlutterTimeline.debugCollectionEnabled = true;
    addTearDown(() {
      FlutterTimeline.debugReset();
      FlutterTimeline.debugCollectionEnabled = false;
    });
  }

  int hitTestRegionTimelineCount() => FlutterTimeline.debugCollect().timedBlocks
      .where((TimedBlock block) => block.name.startsWith('HIT TEST REGIONS'))
      .length;

  testWidgets('PV1 under a dismissible showGeneralDialog that contains PV2', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    const homeButton = Rect.fromLTWH(20, 30, 80, 40);
    const barrier = Rect.fromLTWH(0, 0, 800, 600);
    const dialogHeader = Rect.fromLTWH(100, 100, 200, 40);
    const dialogButton = Rect.fromLTWH(250, 150, 40, 40);
    late BuildContext homeContext;

    await tester.pumpWidget(
      _app(
        Builder(
          builder: (BuildContext context) {
            homeContext = context;
            return Stack(
              children: <Widget>[
                // Painted below PV1, so it claims nothing.
                _positioned(
                  const Rect.fromLTWH(0, 0, 150, 150),
                  const ColoredBox(color: Color(0xFF112233)),
                ),
                _positioned(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
                _opaqueTarget(homeButton),
              ],
            );
          },
        ),
      ),
    );
    _openDismissibleDialog(
      homeContext,
      Stack(
        children: <Widget>[
          _positioned(dialogHeader, const ColoredBox(color: Color(0xFFFFFFFF))),
          _positioned(const Rect.fromLTWH(100, 140, 200, 200), _platformView(2)),
          _opaqueTarget(dialogButton),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final Map<int, Set<Rect>> regions = _lastRegions();
    expect(regions.keys, <int>[1, 2]);
    expect(regions, <int, Set<Rect>>{
      1: <Rect>{homeButton, barrier, dialogHeader},
      2: <Rect>{dialogButton},
    });
  });

  testWidgets('a closing dialog stops claiming as soon as its exit animation starts', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    final homePainter = _PaintCounter();
    late BuildContext homeContext;

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: CustomPaint(
            painter: homePainter,
            child: Builder(
              builder: (BuildContext context) {
                homeContext = context;
                return _platformView(1);
              },
            ),
          ),
        ),
      ),
    );
    _openDismissibleDialog(homeContext, const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{const Rect.fromLTWH(0, 0, 800, 600)},
    });

    final int homePaintCount = homePainter.count;
    Navigator.of(homeContext).pop();
    await tester.pump(const Duration(milliseconds: 50));

    // The barrier's IgnorePointer flips while the home route is not repainted.
    expect(homePainter.count, homePaintCount);
    expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
  });

  testWidgets('render boxes that have never been laid out are skipped', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    const button = Rect.fromLTWH(20, 30, 80, 40);

    // Offstage beneath the opaque entry from the start, so it is never laid out.
    final entry1 = OverlayEntry(
      maintainState: true,
      builder: (_) => const ClipRect(child: Listener(behavior: HitTestBehavior.opaque)),
    );
    final entry2 = OverlayEntry(
      opaque: true,
      builder: (_) => Stack(children: <Widget>[_platformView(1), _opaqueTarget(button)]),
    );
    addTearDown(() {
      entry1
        ..remove()
        ..dispose();
      entry2
        ..remove()
        ..dispose();
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(initialEntries: <OverlayEntry>[entry1, entry2]),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{button},
    });
  });

  testWidgets('CompositedTransformFollower flushes current-frame position during composite, '
      'skipping paint-only pumps and running before semantics and post-frame callbacks', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    enableTimelineCollection();
    final link = LayerLink();
    const followerOffset = Offset(10, 15);
    const followerSize = Size(80, 40);
    final targetOffset = ValueNotifier<Offset>(const Offset(40, 50));
    addTearDown(targetOffset.dispose);

    await tester.pumpWidget(
      _stackOverPlatformView(<Widget>[
        ValueListenableBuilder<Offset>(
          valueListenable: targetOffset,
          builder: (_, Offset offset, _) =>
              _positioned(offset & followerSize, CompositedTransformTarget(link: link)),
        ),
        _positioned(
          Offset.zero & followerSize,
          CompositedTransformFollower(
            link: link,
            offset: followerOffset,
            child: Semantics(
              label: 'Action',
              button: true,
              container: true,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
        ),
      ]),
      phase: EnginePhase.paint,
    );
    expect(_lastPayload(), isNull);

    tester.binding.scheduleFrame();
    await tester.pump(null, EnginePhase.composite);
    final firstExpected = <int, Set<Rect>>{
      1: <Rect>{(const Offset(40, 50) + followerOffset) & followerSize},
    };
    expect(_lastRegions(), firstExpected);

    // Moving the target and stopping at paint keeps the previous regions.
    targetOffset.value = const Offset(120, 160);
    await tester.pump(null, EnginePhase.paint);
    expect(_lastRegions(), firstExpected);

    final events = <String>[];
    Map<int, Set<Rect>>? regionsDuringSemantics;
    Map<int, Set<Rect>>? regionsInPostFrame;
    final SemanticsOwner semanticsOwner =
        RendererBinding.instance.renderViews.single.owner!.semanticsOwner!;
    void onSemantics() {
      events.add('semantics');
      regionsDuringSemantics = _lastRegions();
    }

    semanticsOwner.addListener(onSemantics);
    addTearDown(() => semanticsOwner.removeListener(onSemantics));

    targetOffset.value = const Offset(150, 170);
    RendererBinding.instance.addPostFrameCallback((_) {
      events.add('postFrame');
      regionsInPostFrame = _lastRegions();
    });
    FlutterTimeline.debugReset();
    await tester.pump();

    String trackedName(TimedBlock b) =>
        b.name.startsWith('HIT TEST REGIONS') ? 'HIT TEST REGIONS' : b.name;
    const tracked = <String>{'COMPOSITING', 'HIT TEST REGIONS', 'SEMANTICS'};
    final blocks = <TimedBlock>[
      for (final TimedBlock b in FlutterTimeline.debugCollect().timedBlocks)
        if (tracked.contains(trackedName(b))) b,
    ];
    // FlutterTimeline records blocks in finishSync() order.
    expect(blocks.map(trackedName).toList(), <String>[
      'HIT TEST REGIONS',
      'COMPOSITING',
      'SEMANTICS',
    ]);
    expect(blocks[0].start, greaterThanOrEqualTo(blocks[1].start));
    expect(blocks[0].end, lessThanOrEqualTo(blocks[1].end));
    expect(blocks[2].start, greaterThanOrEqualTo(blocks[1].end));
    expect(events, <String>['semantics', 'postFrame']);

    final expected = <int, Set<Rect>>{
      1: <Rect>{(const Offset(150, 170) + followerOffset) & followerSize},
    };
    expect(regionsDuringSemantics, expected);
    expect(regionsInPostFrame, expected);
  });

  testWidgets(
    'deferFirstFrame suppresses the pass until allowFirstFrame lets a frame reach the engine',
    (WidgetTester tester) async {
      enablePass(tester);
      enableTimelineCollection();
      const button = Rect.fromLTWH(20, 30, 80, 40);
      var deferred = true;
      RendererBinding.instance.deferFirstFrame();
      addTearDown(() {
        if (deferred) {
          RendererBinding.instance.allowFirstFrame();
        }
      });

      await tester.pumpWidget(_stackOverPlatformView(<Widget>[_opaqueTarget(button)]));
      await tester.pump();
      expect(RendererBinding.instance.sendFramesToEngine, isFalse);
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      RendererBinding.instance.allowFirstFrame();
      deferred = false;
      expect(_lastPayload(), isNull);

      tester.binding.scheduleFrame();
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);
    },
  );

  testWidgets(
    'transparent PlatformViewSurface skips the pass and toggling hitTestBehavior updates regions',
    (WidgetTester tester) async {
      enablePass(tester);
      enableTimelineCollection();
      const button = Rect.fromLTWH(20, 30, 80, 40);
      final controller = FakePlatformViewController(1);
      final behavior = ValueNotifier<PlatformViewHitTestBehavior>(
        PlatformViewHitTestBehavior.transparent,
      );
      addTearDown(behavior.dispose);

      FlutterTimeline.debugReset();
      await tester.pumpWidget(
        _stackOverPlatformView(
          <Widget>[_opaqueTarget(button)],
          platformView: ValueListenableBuilder<PlatformViewHitTestBehavior>(
            valueListenable: behavior,
            builder: (_, PlatformViewHitTestBehavior value, _) =>
                _platformView(1, hitTestBehavior: value, controller: controller),
          ),
        ),
      );
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      behavior.value = PlatformViewHitTestBehavior.opaque;
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);

      behavior.value = PlatformViewHitTestBehavior.transparent;
      await tester.pump();
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    },
  );

  testWidgets(
    'directly toggling a RenderIgnorePointer schedules a frame that updates the regions',
    (WidgetTester tester) async {
      enablePass(tester);
      const button = Rect.fromLTWH(20, 30, 80, 40);

      await tester.pumpWidget(
        _stackOverPlatformView(<Widget>[
          _positioned(
            button,
            const IgnorePointer(child: Listener(behavior: HitTestBehavior.opaque)),
          ),
        ]),
      );
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
      expect(tester.binding.semanticsEnabled, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Without semantics, only the hit-test region pass needs a new frame.
      tester.renderObject<RenderIgnorePointer>(find.byType(IgnorePointer)).ignoring = false;
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
    },
    semanticsEnabled: false,
  );

  group('when the flag is already on before enablePass', () {
    late bool initialGroupInterceptorsEnabled;

    setUpAll(() {
      initialGroupInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });

    tearDownAll(() {
      final bool restored = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = initialGroupInterceptorsEnabled;
      // enablePass restored the value the test started with, not a hardcoded false.
      expect(restored, isTrue);
    });

    testWidgets(
      'turning the flag off clears the regions on the next frame and turning it back on restores them',
      (WidgetTester tester) async {
        enablePass(tester);
        const button = Rect.fromLTWH(20, 30, 80, 40);
        final expected = <int, Set<Rect>>{
          1: <Rect>{button},
        };

        await tester.pumpWidget(_stackOverPlatformView(<Widget>[_opaqueTarget(button)]));
        expect(_lastRegions(), expected);

        isAutomaticPointerInterceptorsEnabled = false;
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(_lastRegions(), expected);
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(_lastPayload(), isNull);

        isAutomaticPointerInterceptorsEnabled = true;
        expect(_lastPayload(), isNull);
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(_lastRegions(), expected);

        // Leave the flag off so enablePass restoration is exercised.
        isAutomaticPointerInterceptorsEnabled = false;
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(_lastPayload(), isNull);
      },
    );
  });
}
