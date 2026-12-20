// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import 'utils.dart' show isMultiThreaded, isSkwasm;

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  group('OffscreenSurface', () {
    setUpUnitTests();

    test('creates new context when WebGL context is lost', () async {
      final Rasterizer rasterizer = renderer.rasterizer;
      final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
      final OffscreenSurface surface = surfaceProvider.createSurface();
      await surface.initialized;

      final int initialGlContext = surface.glContext;

      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
      await surface.initialized;

      // A new context is created.
      expect(surface.glContext, isNot(initialGlContext));
    }, skip: isFirefox || isSafari || !browserSupportsOffscreenCanvas);

    test('can still render after context is lost', () async {
      final Rasterizer rasterizer = renderer.rasterizer;
      final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
      final OffscreenSurface surface = surfaceProvider.createSurface();
      await surface.initialized;

      // Draw a red square.
      final ui.Picture redPicture = drawPicture((ui.Canvas canvas) {
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 10, 10),
          ui.Paint()..color = const ui.Color(0xFFFF0000),
        );
      });
      List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(
        const BitmapSize(10, 10),
        <ui.Picture>[redPicture],
      );
      expect(bitmaps, hasLength(1));
      await expectBitmapColor(bitmaps.single, const ui.Color(0xFFFF0000));

      // Lose the context.
      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
      await surface.initialized;

      // Draw a blue square.
      final ui.Picture bluePicture = drawPicture((ui.Canvas canvas) {
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 10, 10),
          ui.Paint()..color = const ui.Color(0xFF0000FF),
        );
      });
      bitmaps = await surface.rasterizeToImageBitmaps(const BitmapSize(10, 10), <ui.Picture>[
        bluePicture,
      ]);
      expect(bitmaps, hasLength(1));
      await expectBitmapColor(bitmaps.single, const ui.Color(0xFF0000FF));
    }, skip: isFirefox || isSafari || !browserSupportsOffscreenCanvas);

    test('can recover from multiple context losses', () async {
      final Rasterizer rasterizer = renderer.rasterizer;
      final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
      final OffscreenSurface surface = surfaceProvider.createSurface();
      await surface.initialized;

      final int initialGlContext = surface.glContext;

      // First loss
      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
      await surface.initialized;
      final int contextAfterFirstLoss = surface.glContext;
      expect(contextAfterFirstLoss, isNot(initialGlContext));

      // Second loss
      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
      await surface.initialized;
      final int contextAfterSecondLoss = surface.glContext;
      expect(contextAfterSecondLoss, isNot(contextAfterFirstLoss));
    }, skip: isFirefox || isSafari || !browserSupportsOffscreenCanvas);

    test('synchronous context loss during surface creation', () async {
      final Rasterizer rasterizer = renderer.rasterizer;
      final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
      final mockCanvasProvider = MockOffscreenCanvasProvider();
      mockCanvasProvider.shouldTriggerContextLost = true;

      final Surface surface = surfaceProvider.surfaceCreateFn(mockCanvasProvider);
      await surface.initialized;
    }, skip: isFirefox || isSafari || !browserSupportsOffscreenCanvas);

    // Regression test for https://github.com/flutter/flutter/issues/193223.
    // Skipped when [isMultiThreaded] because transferring an [OffscreenCanvas]
    // to the raster Web Worker via `postMessage` throws `InvalidStateError` if
    // a 2D rendering context was already bound on the main thread. The
    // single-threaded suite (`chrome-force-st-dart2wasm-skwasm-ui`) exercises
    // the `ReceiveCanvasOnWorker` -> `OnInitialized` failure path.
    test(
      'initialized completes with an error if a WebGL context cannot be created',
      () async {
        final Rasterizer rasterizer = renderer.rasterizer;
        final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
        final OffscreenSurface surface = surfaceProvider.surfaceCreateFn(
          NoWebGLOffscreenCanvasProvider(),
        );
        addTearDown(surface.dispose);
        await expectLater(surface.initialized, throwsStateError);

        // Subsequent frames fail quietly rather than rethrowing the StateError.
        final ui.Picture picture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        });
        final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[picture],
        );
        expect(bitmaps, isEmpty);
      },
      skip:
          !isSkwasm || isMultiThreaded || isFirefox || isSafari || !browserSupportsOffscreenCanvas,
    );

    test(
      'context loss recreation failure reports error on initialized without unhandled async error',
      () async {
        final Rasterizer rasterizer = renderer.rasterizer;
        final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
        final OffscreenSurface surface = surfaceProvider.surfaceCreateFn(
          NoWebGLOffscreenCanvasProvider(validCanvasCount: 1),
        );
        addTearDown(surface.dispose);
        await surface.initialized;

        await surface.triggerContextLoss();
        await surface.handledContextLossEvent;
        await expectLater(surface.initialized, throwsStateError);

        final ui.Picture picture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        });
        final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[picture],
        );
        expect(bitmaps, isEmpty);
      },
      skip:
          !isSkwasm || isMultiThreaded || isFirefox || isSafari || !browserSupportsOffscreenCanvas,
    );

    test(
      'initialized completes with an error if the initial WebGL context is already lost',
      () async {
        final Rasterizer rasterizer = renderer.rasterizer;
        final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
        final OffscreenSurface surface = surfaceProvider.surfaceCreateFn(
          LostWebGLOffscreenCanvasProvider(),
        );
        addTearDown(surface.dispose);
        await expectLater(surface.initialized, throwsStateError);

        final ui.Picture picture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        });
        final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[picture],
        );
        expect(bitmaps, isEmpty);
      },
      skip:
          !isSkwasm || isMultiThreaded || isFirefox || isSafari || !browserSupportsOffscreenCanvas,
    );

    test(
      'context loss recovery onto an already-lost WebGL canvas reports error without crashing',
      () async {
        final Rasterizer rasterizer = renderer.rasterizer;
        final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
        final OffscreenSurface surface = surfaceProvider.surfaceCreateFn(
          LostWebGLOffscreenCanvasProvider(validCanvasCount: 1),
        );
        addTearDown(surface.dispose);
        await surface.initialized;

        final ui.Picture picture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        });
        final List<DomImageBitmap> initialBitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[picture],
        );
        expect(initialBitmaps, hasLength(1));

        await surface.triggerContextLoss();
        await surface.handledContextLossEvent;
        await expectLater(surface.initialized, throwsStateError);

        // Give any queued `webglcontextlost` event on the rejected canvas a
        // turn to fire and verify it does not dispatch an unregistered callback.
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[picture],
        );
        expect(bitmaps, isEmpty);
      },
      skip:
          !isSkwasm || isMultiThreaded || isFirefox || isSafari || !browserSupportsOffscreenCanvas,
    );

    test(
      'rasterizeToImageBitmaps does not throw or hang if WebGL context is lost before capture',
      () async {
        final Rasterizer rasterizer = renderer.rasterizer;
        final surfaceProvider = rasterizer.surfaceProvider as OffscreenSurfaceProvider;
        final provider = _TrackingOffscreenCanvasProvider();
        final OffscreenSurface surface = surfaceProvider.surfaceCreateFn(provider);
        addTearDown(surface.dispose);
        await surface.initialized;

        final ui.Picture redPicture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        });
        final List<DomImageBitmap> initialBitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[redPicture],
        );
        expect(initialBitmaps, hasLength(1));

        // Lose the active WebGL context and render immediately before the
        // asynchronous `webglcontextlost` event runs.
        final WebGLContext gl = provider.canvases.single.getGlContext(2);
        gl.loseContextExtension.loseContext();
        expect(gl.isContextLost(), isTrue);

        final List<DomImageBitmap> lostBitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[redPicture],
        );
        expect(lostBitmaps, isEmpty);

        // Wait for context-loss recovery to replace the canvas and confirm
        // subsequent rendering succeeds.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await surface.initialized;
        expect(provider.canvases.length, greaterThan(1));

        final ui.Picture bluePicture = drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 10, 10),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          );
        });
        final List<DomImageBitmap> recoveredBitmaps = await surface.rasterizeToImageBitmaps(
          const BitmapSize(10, 10),
          <ui.Picture>[bluePicture],
        );
        expect(recoveredBitmaps, hasLength(1));
        await expectBitmapColor(recoveredBitmaps.single, const ui.Color(0xFF0000FF));
      },
      skip:
          !isSkwasm || isMultiThreaded || isFirefox || isSafari || !browserSupportsOffscreenCanvas,
    );
  });
}

class MockOffscreenCanvasProvider extends OffscreenCanvasProvider {
  bool shouldTriggerContextLost = false;

  @override
  DomOffscreenCanvas acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomOffscreenCanvas canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    if (shouldTriggerContextLost) {
      shouldTriggerContextLost = false;
      onContextLost();
    }
    return canvas;
  }
}

/// Hands out canvases that already have a 2D context after [validCanvasCount]
/// normal canvases, so any subsequent attempt to create a WebGL context on
/// them fails.
class NoWebGLOffscreenCanvasProvider extends OffscreenCanvasProvider {
  NoWebGLOffscreenCanvasProvider({this.validCanvasCount = 0});

  int validCanvasCount;

  @override
  DomOffscreenCanvas acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomOffscreenCanvas canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    if (validCanvasCount > 0) {
      validCanvasCount--;
    } else {
      canvas.getContext('2d');
    }
    return canvas;
  }
}

/// Hands out canvases whose WebGL2 context is already lost after
/// [validCanvasCount] normal canvases.
class LostWebGLOffscreenCanvasProvider extends OffscreenCanvasProvider {
  LostWebGLOffscreenCanvasProvider({this.validCanvasCount = 0});

  int validCanvasCount;

  @override
  DomOffscreenCanvas acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomOffscreenCanvas canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    if (validCanvasCount > 0) {
      validCanvasCount--;
    } else {
      final WebGLContext gl = canvas.getGlContext(2);
      gl.loseContextExtension.loseContext();
    }
    return canvas;
  }
}

class _TrackingOffscreenCanvasProvider extends OffscreenCanvasProvider {
  final List<DomOffscreenCanvas> canvases = <DomOffscreenCanvas>[];

  @override
  DomOffscreenCanvas acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomOffscreenCanvas canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    canvases.add(canvas);
    return canvas;
  }
}

ui.Picture drawPicture(void Function(ui.Canvas) drawCommands) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  drawCommands(canvas);
  return recorder.endRecording();
}

Future<void> expectBitmapColor(DomImageBitmap bitmap, ui.Color color) async {
  final DomHTMLCanvasElement canvas = createDomCanvasElement(
    width: bitmap.width,
    height: bitmap.height,
  );
  final DomCanvasRenderingContext2D ctx = canvas.context2D;
  ctx.drawImage(bitmap, 0, 0);
  final DomImageData imageData = ctx.getImageData(0, 0, 1, 1);
  final Uint8ClampedList pixels = imageData.data;
  expect(pixels[0], color.red);
  expect(pixels[1], color.green);
  expect(pixels[2], color.blue);
  expect(pixels[3], color.alpha);
}
