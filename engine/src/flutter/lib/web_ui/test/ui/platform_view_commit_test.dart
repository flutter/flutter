// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import 'utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpUnitTests();
  for (final forceMultiSurface in <bool>[false, if (isCanvasKit) true]) {
    group('force CanvasKit multi-surface: $forceMultiSurface', () {
      late EngineFlutterView view;
      late Rasterizer owner;
      late _PausedViewRasterizer rasterizer;
      final reportedTimings = <ui.FrameTiming>[];
      late DomElement host;

      setUp(() {
        debugOverrideJsConfiguration(
          <String, Object>{'canvasKitForceMultiSurfaceRasterizer': forceMultiSurface}.jsify()
              as JsFlutterConfiguration?,
        );
        renderer.debugResetRasterizer();
        host = createDomHTMLDivElement();
        domDocument.body!.append(host);
        view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
        view.debugPhysicalSizeOverride = const ui.Size(100, 100);
        view.debugForceResize();
        owner = switch (renderer.rasterizer) {
          final OffscreenCanvasRasterizer r => _PausedOffscreenRasterizer(
            r.surfaceProvider.surfaceCreateFn,
          ),
          final MultiSurfaceRasterizer r => _PausedMultiSurfaceRasterizer(
            r.surfaceProvider.surfaceCreateFn,
          ),
          _ => throw UnsupportedError('Unexpected rasterizer'),
        };
        rasterizer = owner.createViewRasterizer(view) as _PausedViewRasterizer;
        renderer.rasterizers[view.viewId] = rasterizer;
        PlatformViewManager.instance.registerFactory(
          'commit-test',
          (int id) => createDomHTMLDivElement(),
        );
        PlatformViewManager.instance.renderContent('commit-test', 1, null);
      });

      tearDown(() {
        debugOverlayOptimizationBounds = false;
        EnginePlatformDispatcher.instance.onReportTimings = null;
        FrameTimingRecorder.debugResetFrameTimings();
        reportedTimings.clear();
        rasterizer.dispose();
        owner.dispose();
        view.dispose();
        host.remove();
        PlatformViewManager.instance.debugClear();
        debugOverrideJsConfiguration(null);
        renderer.debugResetRasterizer();
      });

      Future<void> draw({
        double width = 20,
        bool clipped = false,
        bool platformView = true,
        ui.Size? size,
      }) async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(
          const ui.Rect.fromLTWH(0, 0, 100, 100),
          ui.Paint()..color = const ui.Color(0xFFFF0000),
        );
        final ui.Picture picture = recorder.endRecording();
        final builder = ui.SceneBuilder()..addPicture(ui.Offset.zero, picture);
        if (platformView) {
          if (clipped) {
            builder.pushClipRect(const ui.Rect.fromLTWH(0, 0, 50, 50));
          }
          builder.addPlatformView(1, width: width, height: 20);
          if (clipped) {
            builder.pop();
          }
          builder.addPicture(ui.Offset.zero, picture);
        }
        final scene = builder.build() as LayerScene;
        try {
          await renderer.renderScene(scene, view, size: size ?? view.physicalSize);
        } finally {
          scene.dispose();
          picture.dispose();
        }
      }

      Future<void> whilePaused(Future<void> pending, void Function() check) async {
        try {
          await Future.any(<Future<void>>[rasterizer.reached.future, pending]);
          expect(rasterizer.reached.isCompleted, isTrue);
          check();
        } finally {
          rasterizer.release();
          await pending;
        }
      }

      void enableTimings() {
        EnginePlatformDispatcher.instance.onReportTimings = reportedTimings.addAll;
      }

      void expectTimings(int count) {
        final timings = <ui.FrameTiming>[
          ...reportedTimings,
          ...FrameTimingRecorder.debugFrameTimings,
        ];
        expect(timings, hasLength(count));
        for (final timing in timings) {
          expect(timing.rasterDuration, greaterThanOrEqualTo(Duration.zero));
        }
      }

      test('platform view size and clip chain change only after rasterization', () async {
        await draw();
        final DomElement scene = rasterizer.sceneElement;
        final List<DomElement> children = scene.children.toList();
        final DomElement slot = scene.querySelector('flt-platform-view-slot')!;
        expect(slot.style.width, '20px');

        rasterizer.hold();
        final Future<void> pending = draw(width: 40, clipped: true);
        await whilePaused(pending, () {
          expect(scene.children, orderedEquals(children));
          expect(slot.style.width, '20px');
          expect(scene.querySelectorAll('flt-clip'), isEmpty);
        });

        expect(slot.style.width, '40px');
        expect(scene.querySelectorAll('flt-clip'), hasLength(1));
        expect(slot.isConnected, isTrue);
      });

      test('entering and leaving a platform view retains the old DOM until ready', () async {
        await draw(platformView: false);
        for (final entering in <bool>[true, false]) {
          final List<DomElement> previous = rasterizer.sceneElement.children.toList();
          rasterizer.hold();
          final Future<void> pending = draw(platformView: entering);
          await whilePaused(pending, () {
            expect(rasterizer.sceneElement.children, orderedEquals(previous));
          });
          expect(
            rasterizer.sceneElement.querySelectorAll('flt-platform-view-slot'),
            hasLength(entering ? 1 : 0),
          );
        }
      });

      test('disposal during preparation does not submit a cleared frame', () async {
        await draw();
        enableTimings();
        rasterizer.hold(preparation: true);
        final Future<void> pending = draw(width: 40);
        await whilePaused(pending, () {
          final List<EnginePictureRecorder> recorders =
              rasterizer.viewEmbedder.debugContext.optimizedCanvasRecorders!;
          expect(recorders, isNotEmpty);
          rasterizer.dispose();
          expect(recorders.every((recorder) => !recorder.isRecording), isTrue);
        });
        expectTimings(1);
        expect(rasterizer.sceneElement.children, isEmpty);
      });

      test('drawing a disposed view does not prepare or commit a frame', () async {
        rasterizer.dispose();
        enableTimings();
        await draw();
        expectTimings(1);
        expect(rasterizer.preparations, 0);
        expect(rasterizer.sceneElement.children, isEmpty);
      });

      test('an empty frame reports timings without preparing a surface', () async {
        enableTimings();
        await draw(size: ui.Size.zero);
        expectTimings(1);
        expect(rasterizer.preparations, 0);
      });

      test('a rasterization failure preserves the DOM and permits the next frame', () async {
        await draw(platformView: false);
        final List<DomElement> previous = rasterizer.sceneElement.children.toList();
        final Composition previousComposition = rasterizer.viewEmbedder.debugActiveComposition;
        rasterizer.failNextFrame = true;
        await expectLater(draw(), throwsStateError);
        expect(rasterizer.sceneElement.children, orderedEquals(previous));
        expect(rasterizer.viewEmbedder.debugActiveComposition, same(previousComposition));
        await draw(width: 40);
        expect(
          rasterizer.sceneElement.querySelector('flt-platform-view-slot')!.style.width,
          '40px',
        );
      });

      test('allocation failure releases earlier canvases and permits the next frame', () async {
        rasterizer.failOverlayAfter = 1;
        await expectLater(draw(), throwsStateError);
        expect(rasterizer.allocatedCanvases, hasLength(1));
        expect(rasterizer.displayFactory.isLive(rasterizer.allocatedCanvases.single), isFalse);
        expect(rasterizer.sceneElement.children, isEmpty);
        await draw(width: 40);
        expect(rasterizer.sceneElement.querySelectorAll('flt-platform-view-slot'), hasLength(1));
        expect(
          rasterizer.sceneElement.querySelector('flt-platform-view-slot')!.style.width,
          '40px',
        );
      });

      for (final afterRasterization in <bool>[false, true]) {
        test(
          'disposal while rasterization is pending (after drawing: $afterRasterization)',
          () async {
            await draw();
            enableTimings();
            rasterizer.hold(afterRasterization: afterRasterization);
            final Future<void> pending = draw(width: 40);
            await whilePaused(pending, () {
              rasterizer.dispose();
              expect(rasterizer.sceneElement.children, isEmpty);
            });
            expectTimings(1);
            expect(rasterizer.viewEmbedder.debugActiveComposition.entities, isEmpty);
            if (forceMultiSurface) {
              for (final Surface surface in rasterizer.lastCanvases.cast<Surface>()) {
                expect(surface.isDisposed, isTrue);
              }
            }
          },
        );
      }

      test('disposal at a rasterizer await does not use destroyed surfaces', () async {
        await draw();
        rasterizer.disposeAfterRasterizeStarts = true;
        await draw(width: 40);
        expect(rasterizer.sceneElement.children, isEmpty);
        expect(rasterizer.viewEmbedder.debugActiveComposition.entities, isEmpty);
      });

      test('renderer disposal waits for a view already disposed during rasterization', () async {
        await draw();
        final Rasterizer original = renderer.rasterizer;
        renderer.debugOverrideRasterizer(owner);
        try {
          final Surface surface = switch (owner) {
            final OffscreenCanvasRasterizer r => r.offscreenSurface,
            _ => rasterizer.lastCanvases.first as OnscreenSurface,
          };
          rasterizer.hold();
          enableTimings();
          final Future<void> pending = draw(width: 40);
          final Future<void> queued = draw();
          await whilePaused(pending, () {
            final RenderRequest next = rasterizer.queue.next!;
            rasterizer.dispose();
            renderer.dispose();
            expect(rasterizer.queue.next, isNull);
            expect(next.completer.isCompleted, isTrue);
            expect(surface.isDisposed, isFalse);
            expect(rasterizer.sceneElement.children, isEmpty);
          });
          await queued;
          expect(surface.isDisposed, isTrue);
          expect(rasterizer.displayFactory.debugSurfaceCount, 0);
          expectTimings(1);
        } finally {
          renderer.debugOverrideRasterizer(original);
        }
      });

      test('disposing the rasterizer releases canvases even if the pending frame fails', () async {
        rasterizer.hold();
        rasterizer.failNextFrame = true;
        final Future<void> pending = draw();
        await expectLater(whilePaused(pending, owner.dispose), throwsStateError);
        expect(rasterizer.allocatedCanvases, hasLength(2));
        expect(rasterizer.displayFactory.debugSurfaceCount, 0);
        expect(rasterizer.sceneElement.children, isEmpty);
      });

      test('disposal during the first frame releases temporary canvases', () async {
        rasterizer.hold();
        final Future<void> pending = draw();
        await whilePaused(pending, rasterizer.dispose);
        expect(rasterizer.allocatedCanvases, hasLength(2));
        expect(rasterizer.displayFactory.debugSurfaceCount, 0);
        expect(rasterizer.displayFactory.debugCacheSize, 0);
        for (final Surface surface in rasterizer.allocatedCanvases.whereType<Surface>()) {
          expect(surface.isDisposed, isTrue);
        }
        expect(rasterizer.sceneElement.children, isEmpty);
      });

      test('the debug bounds canvas stays on top when a platform view enters', () async {
        debugOverlayOptimizationBounds = true;
        await draw(platformView: false);
        final DomElement overlay = rasterizer.viewEmbedder.debugBoundsCanvas!.hostElement;
        expect(rasterizer.sceneElement.lastElementChild, overlay);

        await draw();
        expect(rasterizer.sceneElement.querySelector('flt-platform-view-slot'), isNotNull);
        expect(rasterizer.sceneElement.lastElementChild, overlay);
      });

      test('disposal while drawing debug bounds does not publish a canvas', () async {
        debugOverlayOptimizationBounds = true;
        rasterizer.hold(skip: 1);
        final Future<void> pending = draw();
        await whilePaused(pending, rasterizer.dispose);
        expect(rasterizer.sceneElement.children, isEmpty);
        expect(rasterizer.viewEmbedder.debugBoundsCanvas, isNull);
      });

      List<String> captureWarnings() {
        final warnings = <String>[];
        final void Function(String) previousPrintWarning = printWarning;
        printWarning = warnings.add;
        addTearDown(() => printWarning = previousPrintWarning);
        return warnings;
      }

      test('a view removed during rasterization stays until the frame is committed', () async {
        await draw();
        final DomElement content = PlatformViewManager.instance.getSlottedContent(1)!;
        final List<String> warnings = captureWarnings();
        rasterizer.hold();
        final Future<void> pending = draw(width: 40);
        await whilePaused(pending, () => PlatformViewManager.instance.clearPlatformView(1));

        // The frame that was being rendered still shows the view.
        expect(warnings, isEmpty);
        final DomElement slot = rasterizer.sceneElement.querySelector('flt-platform-view-slot')!;
        expect(slot.style.width, '40px');
        expect(slot.isConnected, isTrue);
        expect(rasterizer.viewEmbedder.debugActiveCompositionOrder, orderedEquals(<int>[1]));

        await Future<void>.delayed(Duration.zero);
        expect(content.isConnected, isFalse);
        expect(PlatformViewManager.instance.isPendingRemoval(1), isFalse);

        await draw(platformView: false);
        expect(rasterizer.sceneElement.querySelector('flt-platform-view-slot'), isNull);
        expect(warnings, isEmpty);
      });

      test('a view removed while a frame without it is queued stays until that frame', () async {
        await draw();
        final DomElement content = PlatformViewManager.instance.getSlottedContent(1)!;
        final List<String> warnings = captureWarnings();

        // Frame 1 still has the view and is being rendered. Frame 2 doesn't
        // have it and is queued.
        rasterizer.hold();
        final Future<void> frame1 = draw(width: 40);
        await rasterizer.reached.future;
        final Future<void> frame2 = draw(platformView: false);
        PlatformViewManager.instance.clearPlatformView(1);

        rasterizer.release();
        rasterizer.hold();
        await frame1;
        await rasterizer.reached.future;

        // Frame 1 is committed and frame 2 is being rendered. The view is
        // still shown.
        expect(warnings, isEmpty);
        final DomElement slot = rasterizer.sceneElement.querySelector('flt-platform-view-slot')!;
        expect(slot.style.width, '40px');
        expect(slot.isConnected, isTrue);
        expect(content.isConnected, isTrue);
        expect(PlatformViewManager.instance.isPendingRemoval(1), isTrue);

        rasterizer.release();
        await frame2;
        await Future<void>.delayed(Duration.zero);
        expect(warnings, isEmpty);
        expect(rasterizer.sceneElement.querySelector('flt-platform-view-slot'), isNull);
        expect(content.isConnected, isFalse);
        expect(PlatformViewManager.instance.isPendingRemoval(1), isFalse);
      });

      test('a view removed during rasterization can be recreated with the same ID', () async {
        await draw();
        rasterizer.hold();
        await whilePaused(draw(width: 40), () {
          PlatformViewManager.instance.clearPlatformView(1);
          PlatformViewManager.instance.renderContent('commit-test', 1, null);
        });
        await draw(width: 40);
        final DomElement slot = rasterizer.sceneElement.querySelector('flt-platform-view-slot')!;
        expect(slot.style.width, '40px');
        expect(slot.isConnected, isTrue);
        expect(PlatformViewManager.instance.getSlottedContent(1)!.isConnected, isTrue);
      });

      test('a registered view with a missing clip chain is left out of the active order', () async {
        await draw(platformView: false);
        final PlatformViewEmbedder embedder = rasterizer.viewEmbedder;
        rasterizer.hold();
        await whilePaused(draw(), () => embedder.disposeView(1));

        expect(PlatformViewManager.instance.knowsViewId(1), isTrue);
        expect(rasterizer.sceneElement.querySelector('flt-platform-view-slot'), isNull);
        expect(embedder.debugActiveCompositionOrder, isEmpty);

        await draw();
        expect(embedder.debugActiveCompositionOrder, orderedEquals(<int>[1]));
        expect(rasterizer.sceneElement.querySelector('flt-platform-view-slot'), isNotNull);
      });

      test('a view disposed between identical frames is reattached in place', () async {
        await draw();
        final DomElement scene = rasterizer.sceneElement;
        final List<DomElement> children = scene.children.toList();
        final PlatformViewEmbedder embedder = rasterizer.viewEmbedder;
        embedder.disposeView(1);
        expect(PlatformViewManager.instance.knowsViewId(1), isTrue);
        expect(scene.children, orderedEquals(<DomElement>[children.first, children.last]));

        await draw();
        final DomElement slot = scene.querySelector('flt-platform-view-slot')!;
        expect(scene.children, orderedEquals(<DomElement>[children.first, slot, children.last]));
        expect(embedder.debugActiveCompositionOrder, orderedEquals(<int>[1]));
      });

      test('a view disposed while redrawing the same scene returns on the next frame', () async {
        await draw();
        final DomElement scene = rasterizer.sceneElement;
        final List<DomElement> children = scene.children.toList();
        final PlatformViewEmbedder embedder = rasterizer.viewEmbedder;
        rasterizer.hold();
        await whilePaused(draw(), () => embedder.disposeView(1));
        expect(PlatformViewManager.instance.knowsViewId(1), isTrue);
        expect(scene.children, orderedEquals(<DomElement>[children.first, children.last]));
        expect(
          embedder.debugActiveComposition.entities.whereType<CompositionPlatformView>(),
          isEmpty,
        );
        expect(embedder.debugActiveCompositionOrder, isEmpty);

        await draw();
        final DomElement slot = scene.querySelector('flt-platform-view-slot')!;
        expect(scene.children, orderedEquals(<DomElement>[children.first, slot, children.last]));
        expect(embedder.debugActiveCompositionOrder, orderedEquals(<int>[1]));
      });
    });
  }
}

class _PausedOffscreenRasterizer extends OffscreenCanvasRasterizer {
  _PausedOffscreenRasterizer(super.offscreenSurfaceCreateFn);

  @override
  OffscreenCanvasViewRasterizer buildViewRasterizer(EngineFlutterView view) =>
      _PausedOffscreenView(view, this);
}

class _PausedOffscreenView extends OffscreenCanvasViewRasterizer with _PausedViewRasterizer {
  _PausedOffscreenView(super.view, super.rasterizer);
}

class _PausedMultiSurfaceRasterizer extends MultiSurfaceRasterizer {
  _PausedMultiSurfaceRasterizer(super.onscreenSurfaceCreateFn);

  @override
  MultiSurfaceViewRasterizer buildViewRasterizer(EngineFlutterView view) =>
      _PausedMultiSurfaceView(view, surfaceProvider);
}

class _PausedMultiSurfaceView extends MultiSurfaceViewRasterizer with _PausedViewRasterizer {
  _PausedMultiSurfaceView(super.view, super.surfaceProvider);
}

mixin _PausedViewRasterizer on ViewRasterizer {
  Completer<void>? _release;
  late Completer<void> reached;
  bool failNextFrame = false;
  int? failOverlayAfter;
  final List<DisplayCanvas> allocatedCanvases = <DisplayCanvas>[];
  List<DisplayCanvas> lastCanvases = <DisplayCanvas>[];
  bool disposeAfterRasterizeStarts = false;
  int preparations = 0;
  bool _holdPreparation = false;
  bool _holdAfterRasterization = false;
  int _rasterizationsToSkip = 0;

  void hold({bool preparation = false, bool afterRasterization = false, int skip = 0}) {
    _holdPreparation = preparation;
    _holdAfterRasterization = afterRasterization;
    _rasterizationsToSkip = skip;
    reached = Completer<void>();
    _release = Completer<void>();
  }

  void release() {
    _release!.complete();
    _release = null;
  }

  @override
  DisplayCanvas getOverlay() {
    if (failOverlayAfter == 0) {
      failOverlayAfter = null;
      throw StateError('Simulated overlay allocation failure.');
    }
    if (failOverlayAfter != null) {
      failOverlayAfter = failOverlayAfter! - 1;
    }
    final DisplayCanvas canvas = super.getOverlay();
    allocatedCanvases.add(canvas);
    return canvas;
  }

  @override
  Future<void> prepareToDraw() async {
    preparations++;
    await super.prepareToDraw();
    final Completer<void>? release = _release;
    if (_holdPreparation && release != null) {
      reached.complete();
      await release.future;
    }
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> canvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) async {
    lastCanvases = canvases;
    if (_rasterizationsToSkip > 0) {
      _rasterizationsToSkip--;
      await super.rasterize(canvases, pictures, recorder);
      return;
    }
    final Completer<void>? release = _release;
    if (!_holdPreparation && !_holdAfterRasterization && release != null) {
      reached.complete();
      await release.future;
    }
    if (failNextFrame) {
      failNextFrame = false;
      throw StateError('Simulated rasterization failure.');
    }
    final Future<void> pending = super.rasterize(canvases, pictures, recorder);
    if (disposeAfterRasterizeStarts) {
      disposeAfterRasterizeStarts = false;
      dispose();
    }
    await pending;
    if (_holdAfterRasterization && release != null) {
      reached.complete();
      await release.future;
    }
  }
}
