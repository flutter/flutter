// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

const ui.Color _green = ui.Color(0xFF00FF00);

void testMain() {
  // In multi-threaded mode the canvas is transferred to the raster worker, so
  // its WebGL context cannot be inspected from the main thread.
  final bool canvasIsOnWorker = skwasmIsMultiThreaded();

  group('SkwasmSurface WebGL context release', () {
    test('disposing a surface removes only its context loss callback', () async {
      final SkwasmCallbackHandler callbacks = SkwasmCallbackHandler.instance;
      final int initialCount = callbacks.debugPendingCallbackCount;
      final provider = OffscreenCanvasProvider();
      addTearDown(provider.dispose);
      final first = SkwasmSurface(provider);
      addTearDown(first.dispose);
      final second = SkwasmSurface(provider);
      addTearDown(second.dispose);
      await Future.wait<void>(<Future<void>>[first.initialized, second.initialized]);
      expect(callbacks.debugPendingCallbackCount, initialCount + 2);

      first.dispose();
      expect(callbacks.debugPendingCallbackCount, initialCount + 1);

      await second.triggerContextLoss();
      await second.handledContextLossEvent;
      await second.initialized;
      await _renderGreen(second, const BitmapSize(16, 12));
      expect(callbacks.debugPendingCallbackCount, initialCount + 1);

      second.dispose();
      expect(callbacks.debugPendingCallbackCount, initialCount);
    });

    test('replacing a canvas retires the previous context loss callback', () async {
      final SkwasmCallbackHandler callbacks = SkwasmCallbackHandler.instance;
      final int initialCount = callbacks.debugPendingCallbackCount;
      final provider = OffscreenCanvasProvider();
      addTearDown(provider.dispose);
      final surface = SkwasmSurface(provider);
      addTearDown(surface.dispose);
      await surface.initialized;

      for (var i = 0; i < 3; i++) {
        await surface.recreateContextForCanvas(DomOffscreenCanvas(1, 1));
        await _renderGreen(surface, const BitmapSize(16, 12));
        expect(callbacks.debugPendingCallbackCount, initialCount + 1);
      }
    });

    test('only the latest canvas registers a callback when initializations overlap', () async {
      final SkwasmCallbackHandler callbacks = SkwasmCallbackHandler.instance;
      final int initialCount = callbacks.debugPendingCallbackCount;
      final provider = _RecordingCanvasProvider();
      addTearDown(provider.dispose);
      final surface = SkwasmSurface(provider);
      addTearDown(surface.dispose);
      final Future<void> first = surface.initialized;
      await surface.recreateContextForCanvas(DomOffscreenCanvas(1, 1));
      await first;

      expect(provider.releasedCanvases.first, same(provider.canvases.single));
      await _renderGreen(surface, const BitmapSize(16, 12));
      expect(callbacks.debugPendingCallbackCount, initialCount + 1);
    });

    test('disposing during initialization does not leave a context loss callback', () async {
      final SkwasmCallbackHandler callbacks = SkwasmCallbackHandler.instance;
      final int initialCount = callbacks.debugPendingCallbackCount;
      final provider = _RecordingCanvasProvider();
      addTearDown(provider.dispose);
      final surface = SkwasmSurface(provider);
      final Future<void> initialized = surface.initialized;
      surface.dispose();
      await initialized;

      await _surfaceMessagesProcessed();
      expect(callbacks.debugPendingCallbackCount, initialCount);
      if (!canvasIsOnWorker) {
        expect(provider.canvases.single.width, 0);
        expect(provider.canvases.single.height, 0);
      }
    });

    test('operations awaiting initialization stop when the surface is disposed', () async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(_green, ui.BlendMode.src);
      final ui.Picture picture = recorder.endRecording();
      addTearDown(picture.dispose);
      final ui.Image image = picture.toImageSync(4, 4);
      addTearDown(image.dispose);

      final SkwasmCallbackHandler callbacks = SkwasmCallbackHandler.instance;
      final int initialCount = callbacks.debugPendingCallbackCount;
      final provider = OffscreenCanvasProvider();
      addTearDown(provider.dispose);
      final surface = SkwasmSurface(provider);
      const size = BitmapSize(4, 4);
      final Future<void> resize = surface.setSize(size);
      final Future<List<DomImageBitmap>> bitmaps = surface.rasterizeToImageBitmaps(
        size,
        <ui.Picture>[picture],
      );
      final Future<ByteData?> bytes = surface.rasterizeImage(image, ui.ImageByteFormat.rawRgba);
      surface.dispose();

      await resize;
      expect(await bitmaps, isEmpty);
      expect(await bytes, isNull);
      await _surfaceMessagesProcessed();
      expect(callbacks.debugPendingCallbackCount, initialCount);
    });

    test('dispose loses the WebGL context and frees the drawing buffer', () async {
      final provider = _RecordingCanvasProvider();
      final surface = SkwasmSurface(provider);
      await surface.initialized;
      await _renderGreen(surface, const BitmapSize(16, 12));

      final DomOffscreenCanvas canvas = provider.canvases.single;
      final WebGLContext gl = canvas.getGlContext(2);
      expect(gl.isContextLost(), isFalse);

      surface.dispose();
      await _surfaceMessagesProcessed();

      expect(gl.isContextLost(), isTrue);
      expect(canvas.width, 0);
      expect(canvas.height, 0);
      provider.dispose();
    }, skip: canvasIsOnWorker);

    test('replacing the canvas loses the WebGL context of the old canvas', () async {
      final provider = _RecordingCanvasProvider();
      final surface = SkwasmSurface(provider);
      await surface.initialized;
      await _renderGreen(surface, const BitmapSize(16, 12));

      final WebGLContext oldGl = provider.canvases.single.getGlContext(2);
      expect(oldGl.isContextLost(), isFalse);

      await surface.recreateContextForCanvas(DomOffscreenCanvas(1, 1));

      expect(oldGl.isContextLost(), isTrue);
      // The surface renders on the replacement canvas.
      await _renderGreen(surface, const BitmapSize(24, 16));

      surface.dispose();
      provider.dispose();
    }, skip: canvasIsOnWorker);

    test('disposing a surface leaves other surfaces renderable', () async {
      final provider = _RecordingCanvasProvider();
      final first = SkwasmSurface(provider);
      final second = SkwasmSurface(provider);
      await Future.wait<void>(<Future<void>>[first.initialized, second.initialized]);
      await _renderWithOffscreenLayer(first, const BitmapSize(64, 48));
      // The second surface's context is the current one when the first surface
      // is disposed.
      await _renderGreen(second, const BitmapSize(32, 24));
      final WebGLContext? secondGl = canvasIsOnWorker ? null : provider.canvases[1].getGlContext(2);
      if (secondGl != null) {
        _clearGlErrors(secondGl);
      }

      first.dispose();
      await _surfaceMessagesProcessed();

      // The first surface's GL objects must be deleted in its own context, not
      // in the second surface's.
      if (secondGl != null) {
        expect(_glError(secondGl), _glNoError);
      }
      await _renderGreen(second, const BitmapSize(32, 24));
      second.dispose();
      provider.dispose();
    });

    test('shrinking the resource cache of one surface does not touch the '
        'current context of another', () async {
      final provider = _RecordingCanvasProvider();
      final first = SkwasmSurface(provider);
      final second = SkwasmSurface(provider);
      await Future.wait<void>(<Future<void>>[first.initialized, second.initialized]);
      // Leaves purgeable GPU resources in the first surface's cache.
      await _renderWithOffscreenLayer(first, const BitmapSize(64, 48));
      // The second surface's context is the current one when the first
      // surface's cache is purged.
      await _renderGreen(second, const BitmapSize(32, 24));
      final WebGLContext? secondGl = canvasIsOnWorker ? null : provider.canvases[1].getGlContext(2);
      if (secondGl != null) {
        _clearGlErrors(secondGl);
      }

      first.setSkiaResourceCacheMaxBytes(0);
      await _surfaceMessagesProcessed();

      if (secondGl != null) {
        expect(_glError(secondGl), _glNoError);
      }
      await _renderGreen(second, const BitmapSize(32, 24));
      await _renderGreen(first, const BitmapSize(16, 12));
      first.dispose();
      second.dispose();
      provider.dispose();
    });

    test('disposed surfaces do not count against the WebGL context limit', () async {
      // Browsers cap the number of live WebGL contexts and lose the oldest
      // ones beyond it, so this creates more surfaces than any browser's cap.
      const cycles = 20;
      final liveProvider = _RecordingCanvasProvider();
      final live = SkwasmSurface(liveProvider);
      await live.initialized;
      final provider = OffscreenCanvasProvider();

      for (var i = 0; i < cycles; i++) {
        await _renderGreen(live, const BitmapSize(16, 12));
        final surface = SkwasmSurface(provider);
        await surface.initialized;
        await _renderGreen(surface, const BitmapSize(16, 12));
        surface.dispose();
      }
      await _surfaceMessagesProcessed();
      // Lets a pending context loss event reach the surface.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // A surface that loses its context acquires a replacement canvas.
      expect(liveProvider.canvases, hasLength(1));
      await _renderGreen(live, const BitmapSize(16, 12));
      live.dispose();
      provider.dispose();
      liveProvider.dispose();
    });
  });
}

/// Records every canvas handed to a surface.
class _RecordingCanvasProvider extends OffscreenCanvasProvider {
  final List<DomOffscreenCanvas> canvases = <DomOffscreenCanvas>[];
  final List<DomOffscreenCanvas> releasedCanvases = <DomOffscreenCanvas>[];

  @override
  void releaseCanvas(DomOffscreenCanvas canvas) {
    releasedCanvases.add(canvas);
    super.releaseCanvas(canvas);
  }

  @override
  DomOffscreenCanvas acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomOffscreenCanvas canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    canvases.add(canvas);
    return canvas;
  }
}

/// Completes once messages already posted to the raster thread have been
/// processed.
///
/// Disposal has no completion callback, so this waits for a later message on
/// the same ordered queue instead.
Future<void> _surfaceMessagesProcessed() async {
  final provider = OffscreenCanvasProvider();
  final probe = SkwasmSurface(provider);
  await probe.initialized;
  probe.dispose();
  provider.dispose();
}

/// `WebGLRenderingContext.NO_ERROR`.
const int _glNoError = 0;

int _glError(WebGLContext gl) => gl.callMethod<JSNumber>('getError'.toJS).toDartInt;

/// Discards errors already recorded on [gl], so that a later [_glError] only
/// reports new ones.
void _clearGlErrors(WebGLContext gl) {
  for (var i = 0; i < 16 && _glError(gl) != _glNoError; i++) {}
}

/// Renders a picture that needs an offscreen layer, so that the surface's
/// render context is left holding GPU resources beyond its framebuffer.
Future<void> _renderWithOffscreenLayer(SkwasmSurface surface, BitmapSize size) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final bounds = ui.Rect.fromLTWH(0, 0, size.width.toDouble(), size.height.toDouble());
  canvas.drawColor(_green, ui.BlendMode.src);
  canvas.saveLayer(bounds, ui.Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 2, sigmaY: 2));
  canvas.drawCircle(bounds.center, 8, ui.Paint()..color = const ui.Color(0xFF0000FF));
  canvas.restore();
  final ui.Picture picture = recorder.endRecording();
  try {
    final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(size, <ui.Picture>[
      picture,
    ]);
    for (final bitmap in bitmaps) {
      bitmap.close();
    }
  } finally {
    picture.dispose();
  }
}

/// Renders a green picture at [size] and checks the pixels that come back.
Future<void> _renderGreen(SkwasmSurface surface, BitmapSize size) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(_green, ui.BlendMode.src);
  final ui.Picture picture = recorder.endRecording();
  try {
    final List<DomImageBitmap> bitmaps = await surface.rasterizeToImageBitmaps(size, <ui.Picture>[
      picture,
    ]);
    try {
      final DomImageBitmap bitmap = bitmaps.single;
      expect(bitmap.width, size.width);
      expect(bitmap.height, size.height);
      final DomCanvasRenderingContext2D context = createDomCanvasElement(
        width: size.width,
        height: size.height,
      ).context2D;
      context.drawImage(bitmap, 0, 0);
      expect(context.getImageData(0, 0, 1, 1).data, <int>[0, 255, 0, 255]);
    } finally {
      for (final bitmap in bitmaps) {
        bitmap.close();
      }
    }
  } finally {
    picture.dispose();
  }
}
