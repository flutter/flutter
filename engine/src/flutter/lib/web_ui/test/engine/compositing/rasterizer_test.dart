// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

class TestRasterizer extends Rasterizer {
  Map<EngineFlutterView, TestViewRasterizer> viewRasterizers =
      <EngineFlutterView, TestViewRasterizer>{};

  @override
  TestViewRasterizer createViewRasterizer(EngineFlutterView view) {
    return viewRasterizers.putIfAbsent(view, () => TestViewRasterizer(view));
  }

  @override
  void dispose() {
    // Do nothing
  }

  @override
  void setResourceCacheMaxBytes(int bytes) {
    // Do nothing
  }

  List<LayerTree> treesRenderedInView(EngineFlutterView view) {
    return viewRasterizers[view]!.treesRendered;
  }

  @override
  Surface createPictureToImageSurface() {
    throw UnimplementedError();
  }

  @override
  SurfaceProvider get surfaceProvider => throw UnimplementedError();
}

class TestViewRasterizer extends ViewRasterizer {
  TestViewRasterizer(super.view);

  List<LayerTree> treesRendered = <LayerTree>[];
  List<ui.Size> sizesRendered = <ui.Size>[];

  @override
  DisplayCanvasFactory<DisplayCanvas> get displayFactory => throw UnimplementedError();

  @override
  Future<void> prepareToDraw() {
    return Future<void>.value();
  }

  @override
  Future<void> draw(LayerTree tree, ui.Size frameSize, FrameTimingRecorder? recorder) async {
    treesRendered.add(tree);
    sizesRendered.add(frameSize);
    return Future<void>.value();
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) {
    // No-op
    return Future<void>.value();
  }

  @override
  Map<String, dynamic>? dumpDebugInfo() {
    return null;
  }
}

/// A [ViewRasterizer] that uses the real [ViewRasterizer.draw] and records the
/// frame sizes it is asked to prepare surfaces for.
class SizeRecordingViewRasterizer extends ViewRasterizer {
  SizeRecordingViewRasterizer(super.view);

  final List<BitmapSize> preparedSizes = <BitmapSize>[];
  int rasterizeCount = 0;

  @override
  final DisplayCanvasFactory<RenderCanvas> displayFactory = DisplayCanvasFactory<RenderCanvas>(
    createCanvas: () => RenderCanvas(),
  );

  @override
  Future<void> prepareToDraw() {
    // Stands in for the surface `setSize(currentFrameSize)` call made by the
    // production view rasterizers.
    preparedSizes.add(currentFrameSize);
    return Future<void>.value();
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) {
    rasterizeCount++;
    recorder?.recordRasterStart();
    recorder?.recordRasterFinish();
    return Future<void>.value();
  }
}

void testMain() {
  group('Rasterizer', () {
    setUpUnitTests();

    tearDown(() {
      renderer.debugResetRasterizer();
    });

    test('always renders most recent picture and skips intermediate pictures', () async {
      final testRasterizer = TestRasterizer();
      renderer.debugOverrideRasterizer(testRasterizer);

      // Create another view to render into to force the renderer to make
      // a [ViewRasterizer] for it.
      final testView = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView);

      final treesToRender = <LayerTree>[];
      final renderFutures = <Future<void>>[];
      for (var i = 1; i < 20; i++) {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 50, 50),
          ui.Paint()..color = const ui.Color(0xff00ff00),
        );
        final ui.Picture picture = recorder.endRecording();
        final builder = ui.SceneBuilder();
        builder.addPicture(ui.Offset.zero, picture);
        final ui.Scene scene = builder.build();
        treesToRender.add((scene as LayerScene).layerTree);
        renderFutures.add(renderer.renderScene(scene, testView, size: ui.Size(i * 10.0, i * 20.0)));
      }
      await Future.wait(renderFutures);

      // Should just render the first and last pictures and skip the one inbetween.
      final List<LayerTree> treesRendered = testRasterizer.treesRenderedInView(testView);
      expect(treesRendered.length, 2);
      expect(treesRendered.first, treesToRender.first);
      expect(treesRendered.last, treesToRender.last);
      expect(testRasterizer.viewRasterizers[testView]!.sizesRendered, const <ui.Size>[
        ui.Size(10, 20),
        ui.Size(190, 380),
      ]);
    });

    test('can render multiple frames at once into multiple views', () async {
      final testRasterizer = TestRasterizer();
      renderer.debugOverrideRasterizer(testRasterizer);

      // Create another view to render into to force the renderer to make
      // a [ViewRasterizer] for it.
      final testView1 = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView1);
      final testView2 = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView2);
      final testView3 = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView3);

      final treesToRender = <EngineFlutterView, List<LayerTree>>{};
      treesToRender[testView1] = <LayerTree>[];
      treesToRender[testView2] = <LayerTree>[];
      treesToRender[testView3] = <LayerTree>[];
      final renderFutures = <Future<void>>[];

      for (var i = 1; i < 20; i++) {
        for (final testView in <EngineFlutterView>[testView1, testView2, testView3]) {
          final recorder = ui.PictureRecorder();
          final canvas = ui.Canvas(recorder);
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 50, 50),
            ui.Paint()..color = const ui.Color(0xff00ff00),
          );
          final ui.Picture picture = recorder.endRecording();
          final builder = ui.SceneBuilder();
          builder.addPicture(ui.Offset.zero, picture);
          final ui.Scene scene = builder.build();
          treesToRender[testView]!.add((scene as LayerScene).layerTree);
          renderFutures.add(renderer.renderScene(scene, testView, size: testView.physicalSize));
        }
      }
      await Future.wait(renderFutures);

      // Should just render the first and last pictures and skip the one inbetween.
      final List<LayerTree> treesRenderedInView1 = testRasterizer.treesRenderedInView(testView1);
      final List<LayerTree> treesToRenderInView1 = treesToRender[testView1]!;
      expect(treesRenderedInView1.length, 2);
      expect(treesRenderedInView1.first, treesToRenderInView1.first);
      expect(treesRenderedInView1.last, treesToRenderInView1.last);

      final List<LayerTree> treesRenderedInView2 = testRasterizer.treesRenderedInView(testView2);
      final List<LayerTree> treesToRenderInView2 = treesToRender[testView2]!;
      expect(treesRenderedInView2.length, 2);
      expect(treesRenderedInView2.first, treesToRenderInView2.first);
      expect(treesRenderedInView2.last, treesToRenderInView2.last);

      final List<LayerTree> treesRenderedInView3 = testRasterizer.treesRenderedInView(testView3);
      final List<LayerTree> treesToRenderInView3 = treesToRender[testView3]!;
      expect(treesRenderedInView3.length, 2);
      expect(treesRenderedInView3.first, treesToRenderInView3.first);
      expect(treesRenderedInView3.last, treesToRenderInView3.last);
    });

    test('a disposed view rasterizer is removed from OffscreenCanvasRasterizer', () {
      renderer.rasterizer.dispose();
      final offscreenRasterizer = OffscreenCanvasRasterizer(
        (_) => throw StateError('Unexpected offscreen surface creation'),
      );
      renderer.debugOverrideRasterizer(offscreenRasterizer);

      final testView = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView);
      final ViewRasterizer viewRasterizer = renderer.rasterizers[testView.viewId]!;

      EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(testView.viewId);

      final OffscreenCanvasViewRasterizer recreated = offscreenRasterizer.createViewRasterizer(
        testView,
      );
      addTearDown(recreated.dispose);
      expect(recreated, isNot(same(viewRasterizer)));
    });

    test('MultiSurfaceViewRasterizer.prepareToDraw does not allocate a surface', () async {
      final multiSurfaceRasterizer = MultiSurfaceRasterizer(
        (_) => throw StateError('Unexpected onscreen surface creation'),
      );
      addTearDown(multiSurfaceRasterizer.dispose);

      final testView = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      final MultiSurfaceViewRasterizer viewRasterizer = multiSurfaceRasterizer.createViewRasterizer(
        testView,
      );

      await viewRasterizer.prepareToDraw();
      expect(viewRasterizer.displayFactory.debugSurfaceCount, 0);
    });

    test(
      'OffscreenCanvasViewRasterizer.rasterize skips surface creation when pictures is empty',
      () async {
        final offscreenRasterizer = OffscreenCanvasRasterizer(
          (_) => throw StateError('Unexpected offscreen surface creation'),
        );
        addTearDown(offscreenRasterizer.dispose);

        final testView = EngineFlutterView(
          EnginePlatformDispatcher.instance,
          createDomElement('test-view'),
        );
        addTearDown(testView.dispose);
        final OffscreenCanvasViewRasterizer viewRasterizer = offscreenRasterizer
            .createViewRasterizer(testView);

        final reportedTimings = <ui.FrameTiming>[];
        EnginePlatformDispatcher.instance.onReportTimings = reportedTimings.addAll;
        addTearDown(() {
          EnginePlatformDispatcher.instance.onReportTimings = null;
          FrameTimingRecorder.debugResetFrameTimings();
        });

        final recorder = FrameTimingRecorder()
          ..recordBuildFinish()
          ..recordRasterStart();
        await viewRasterizer.rasterize(<DisplayCanvas>[], <ui.Picture>[], recorder);
        recorder.submitTimings();

        expect(<ui.FrameTiming>[
          ...reportedTimings,
          ...FrameTimingRecorder.debugFrameTimings,
        ], hasLength(1));
      },
    );

    test('platform-view-only scene commits DOM without creating an offscreen surface', () async {
      final offscreenRasterizer = OffscreenCanvasRasterizer(
        (_) => throw StateError('Unexpected offscreen surface creation'),
      );
      addTearDown(offscreenRasterizer.dispose);

      final DomElement host = createDomHTMLDivElement();
      domDocument.body!.append(host);
      addTearDown(() => host.remove());

      final testView = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      testView.debugPhysicalSizeOverride = const ui.Size(100, 100);
      testView.debugForceResize();
      addTearDown(testView.dispose);

      final OffscreenCanvasViewRasterizer viewRasterizer = offscreenRasterizer.createViewRasterizer(
        testView,
      );
      PlatformViewManager.instance.registerFactory(
        'empty-pictures-test',
        (int id) => createDomHTMLDivElement(),
      );
      final DomElement content = PlatformViewManager.instance.renderContent(
        'empty-pictures-test',
        42,
        null,
      );
      addTearDown(PlatformViewManager.instance.debugClear);
      expect(content.isConnected, isFalse);

      final reportedTimings = <ui.FrameTiming>[];
      EnginePlatformDispatcher.instance.onReportTimings = reportedTimings.addAll;
      addTearDown(() {
        EnginePlatformDispatcher.instance.onReportTimings = null;
        FrameTimingRecorder.debugResetFrameTimings();
      });

      final builder = ui.SceneBuilder()..addPlatformView(42, width: 50, height: 30);
      final scene = builder.build() as LayerScene;
      addTearDown(scene.dispose);

      final recorder = FrameTimingRecorder()..recordBuildFinish();
      await viewRasterizer.draw(scene.layerTree, testView.physicalSize, recorder);
      recorder.submitTimings();

      final DomElement? slot = viewRasterizer.sceneElement.querySelector('flt-platform-view-slot');
      expect(slot, isNotNull);
      expect(slot!.isConnected, isTrue);
      expect(slot.style.width, '50px');
      expect(slot.style.height, '30px');
      expect(content.isConnected, isTrue);
      expect(<ui.FrameTiming>[
        ...reportedTimings,
        ...FrameTimingRecorder.debugFrameTimings,
      ], hasLength(1));
    });

    test('skips frames whose physical size rounds to an empty bitmap', () async {
      final testView = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        createDomElement('test-view'),
      );
      EnginePlatformDispatcher.instance.viewManager.registerView(testView);
      testView.debugPhysicalSizeOverride = const ui.Size(0.4, 100);
      testView.debugForceResize();
      expect(testView.physicalSize.isEmpty, isFalse);

      final viewRasterizer = SizeRecordingViewRasterizer(testView);
      addTearDown(viewRasterizer.dispose);

      final pictureRecorder = ui.PictureRecorder();
      final canvas = ui.Canvas(pictureRecorder);
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 50, 50),
        ui.Paint()..color = const ui.Color(0xff00ff00),
      );
      final builder = ui.SceneBuilder();
      builder.addPicture(ui.Offset.zero, pictureRecorder.endRecording());
      final scene = builder.build() as LayerScene;

      final timingRecorder = FrameTimingRecorder();
      await viewRasterizer.draw(scene.layerTree, timingRecorder);

      expect(viewRasterizer.preparedSizes, isEmpty);
      expect(viewRasterizer.rasterizeCount, 0);
      expect(viewRasterizer.currentFrameSize, BitmapSize.zero);
      // Build and raster timings were each recorded exactly once, so the
      // frame timing can be submitted.
      expect(timingRecorder.submitTimings, returnsNormally);

      // Later frames are skipped only when the rounded size is empty, and a
      // skipped frame keeps the size of the last drawn frame.
      final expectedPreparedSizes = <BitmapSize>[];
      for (final (ui.Size physicalSize, BitmapSize? expectedFrameSize) in <(ui.Size, BitmapSize?)>[
        (const ui.Size(100, 0.4), null),
        (const ui.Size(0.6, 100.4), const BitmapSize(1, 100)),
        (const ui.Size(0.4, 0.4), null),
        (const ui.Size(100, 50), const BitmapSize(100, 50)),
        (const ui.Size(0.4, 50), null),
      ]) {
        testView.debugPhysicalSizeOverride = physicalSize;
        testView.debugForceResize();
        expect(testView.physicalSize.isEmpty, isFalse);

        final frameRecorder = ui.PictureRecorder();
        ui.Canvas(frameRecorder).drawRect(
          const ui.Rect.fromLTWH(0, 0, 50, 50),
          ui.Paint()..color = const ui.Color(0xff00ff00),
        );
        final frameBuilder = ui.SceneBuilder();
        frameBuilder.addPicture(ui.Offset.zero, frameRecorder.endRecording());
        final frameScene = frameBuilder.build() as LayerScene;

        final frameTimingRecorder = FrameTimingRecorder();
        await viewRasterizer.draw(frameScene.layerTree, frameTimingRecorder);

        if (expectedFrameSize != null) {
          expectedPreparedSizes.add(expectedFrameSize);
        } else {
          expect(frameTimingRecorder.submitTimings, returnsNormally, reason: '$physicalSize');
        }
        expect(viewRasterizer.preparedSizes, expectedPreparedSizes, reason: '$physicalSize');
        expect(
          viewRasterizer.rasterizeCount,
          expectedPreparedSizes.length,
          reason: '$physicalSize',
        );
        expect(
          viewRasterizer.currentFrameSize,
          expectedPreparedSizes.isEmpty ? BitmapSize.zero : expectedPreparedSizes.last,
          reason: '$physicalSize',
        );
      }
    });
  });
}
