// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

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
      final provider = OffscreenCanvasProvider();
      final first = SkwasmSurface(provider);
      final second = SkwasmSurface(provider);
      await Future.wait<void>(<Future<void>>[first.initialized, second.initialized]);
      await _renderGreen(first, const BitmapSize(16, 12));
      // The second surface's context is the current one when the first surface
      // is disposed.
      await _renderGreen(second, const BitmapSize(32, 24));

      first.dispose();
      await _surfaceMessagesProcessed();

      await _renderGreen(second, const BitmapSize(32, 24));
      second.dispose();
      provider.dispose();
    });
  });
}

/// Records every canvas handed to a surface.
class _RecordingCanvasProvider extends OffscreenCanvasProvider {
  final List<DomOffscreenCanvas> canvases = <DomOffscreenCanvas>[];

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
