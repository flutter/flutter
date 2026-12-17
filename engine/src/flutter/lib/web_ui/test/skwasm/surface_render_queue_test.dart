// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

class _TestRasterizer extends OffscreenCanvasRasterizer {
  _TestRasterizer() : super(SkwasmSurface.new);

  @override
  _TestViewRasterizer buildViewRasterizer(EngineFlutterView view) =>
      _TestViewRasterizer(view, this);
}

class _TestViewRasterizer extends OffscreenCanvasViewRasterizer {
  _TestViewRasterizer(super.view, super.rasterizer);

  final List<BitmapSize> submissions = <BitmapSize>[];
  final started = Completer<void>();
  final release = Completer<void>();
  final preparing = Completer<void>();
  Completer<void>? initialization;

  @override
  Future<void>? get pendingSurfaceInitialization {
    if (!preparing.isCompleted) {
      preparing.complete();
    }
    return initialization?.future ?? super.pendingSurfaceInitialization;
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) async {
    submissions.add(currentFrameSize);
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    await super.rasterize(displayCanvases, pictures, recorder);
  }
}

void testMain() {
  setUpUnitTests(withImplicitView: true);

  late EngineFlutterView view;
  late _TestRasterizer owner;
  late _TestViewRasterizer rasterizer;

  setUp(() {
    view = EnginePlatformDispatcher.instance.implicitView!;
    final ViewRasterizer original = renderer.rasterizers[view.viewId]!;
    owner = _TestRasterizer();
    rasterizer = owner.createViewRasterizer(view) as _TestViewRasterizer;
    renderer.rasterizers[view.viewId] = rasterizer;
    addTearDown(() {
      if (!rasterizer.release.isCompleted) {
        rasterizer.release.complete();
      }
      renderer.rasterizers[view.viewId] = original;
      owner.dispose();
    });
  });

  Future<void> render(num width) {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff00ff00), ui.BlendMode.src);
    final ui.Picture picture = recorder.endRecording();
    final builder = ui.SceneBuilder()..addPicture(ui.Offset.zero, picture);
    final ui.Scene scene = builder.build();
    final Future<void> result = renderer.renderScene(
      scene,
      view,
      size: ui.Size(width.toDouble(), 16),
    );
    scene.dispose();
    picture.dispose();
    return result;
  }

  test('a cold surface submits only the latest waiting scene', () async {
    final timings = <ui.FrameTiming>[];
    FrameTimingRecorder.debugResetFrameTimings();
    EnginePlatformDispatcher.instance.onReportTimings = timings.addAll;
    addTearDown(() {
      EnginePlatformDispatcher.instance.onReportTimings = null;
      FrameTimingRecorder.debugResetFrameTimings();
    });

    final Future<void> first = render(10);
    var drained = false;
    final Future<void> pending = renderer.waitForPendingRenders().then((_) {
      drained = true;
    });
    final List<EnginePictureRecorder> recorders =
        rasterizer.viewEmbedder.debugContext.optimizedCanvasRecorders!;
    final Future<void> middle = render(20);
    final Future<void> latest = render(30);
    await middle;
    await rasterizer.started.future;
    expect(recorders, isNotEmpty);
    expect(recorders.every((EnginePictureRecorder r) => !r.isRecording), isTrue);
    expect(rasterizer.submissions.single, const BitmapSize(30, 16));
    // A waiter registered before the replacement arrived must still wait for
    // the replacement to reach the DOM.
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    rasterizer.release.complete();
    await Future.wait(<Future<void>>[first, latest, pending]);

    expect(rasterizer.submissions, const <BitmapSize>[BitmapSize(30, 16)]);
    expect(drained, isTrue);
    expect(renderer.hasPendingRenders, isFalse);
    expect(<ui.FrameTiming>[...timings, ...FrameTimingRecorder.debugFrameTimings], hasLength(1));
  });

  for (final width in <double>[0, 0.4]) {
    test('a width of $width pixels cannot supersede a drawable scene', () async {
      rasterizer.release.complete();
      await Future.wait(<Future<void>>[render(10), render(width)]);
      expect(rasterizer.submissions, const <BitmapSize>[BitmapSize(10, 16)]);
    });
  }

  test('an empty scene does not initialize the surface', () async {
    rasterizer.release.complete();
    final ui.Scene scene = ui.SceneBuilder().build();
    addTearDown(scene.dispose);
    await renderer.renderScene(scene, view, size: const ui.Size(10, 16));
    expect(rasterizer.preparing.isCompleted, isFalse);
  });

  test('initialization failure releases recordings and the queue can advance', () async {
    final initialization = Completer<void>();
    rasterizer.initialization = initialization;
    final Future<void> first = render(10);
    await rasterizer.preparing.future;
    final List<EnginePictureRecorder> recorders =
        rasterizer.viewEmbedder.debugContext.optimizedCanvasRecorders!;
    expect(recorders, isNotEmpty);
    final Future<void> next = render(20);
    rasterizer.initialization = null;
    rasterizer.release.complete();
    final Future<void> failed = expectLater(first, throwsStateError);
    initialization.completeError(StateError('Initialization failed'));
    await failed;
    await next;
    expect(recorders.every((EnginePictureRecorder r) => !r.isRecording), isTrue);
    expect(rasterizer.submissions, const <BitmapSize>[BitmapSize(20, 16)]);
  });

  test('disposal during initialization does not lease a display canvas', () async {
    final initialization = Completer<void>();
    rasterizer.initialization = initialization;
    final Future<void> first = render(10);
    await rasterizer.preparing.future;
    rasterizer.dispose();
    initialization.complete();
    await first;
    expect(rasterizer.submissions, isEmpty);
    expect(rasterizer.sceneElement.children, isEmpty);
  });

  test('a ready surface preserves the first and latest requests', () async {
    await owner.offscreenSurface.initialized;
    rasterizer.release.complete();
    await Future.wait(<Future<void>>[render(10), render(20), render(30)]);
    expect(rasterizer.submissions, const <BitmapSize>[BitmapSize(10, 16), BitmapSize(30, 16)]);
  });

  test('new scenes do not cancel a submitted frame', () async {
    await owner.offscreenSurface.initialized;
    final Future<void> first = render(10);
    await rasterizer.started.future;
    final Future<void> middle = render(20);
    final Future<void> latest = render(30);
    await middle;
    rasterizer.release.complete();
    await Future.wait(<Future<void>>[first, latest]);

    expect(rasterizer.submissions, const <BitmapSize>[BitmapSize(10, 16), BitmapSize(30, 16)]);
  });
}
