// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import '../common/texture_shader.dart';

@JS('CanvasRenderingContext2D.prototype.getImageData')
external JSFunction get _getImageData;

@JS('CanvasRenderingContext2D.prototype.getImageData')
external set _getImageData(JSFunction value);

@JS('HTMLCanvasElement.prototype.getContext')
external JSFunction get _getContext;

@JS('HTMLCanvasElement.prototype.getContext')
external set _getContext(JSFunction value);

@JS('CanvasRenderingContext2D.prototype.drawImage')
external JSFunction get _drawImage;

@JS('CanvasRenderingContext2D.prototype.drawImage')
external set _drawImage(JSFunction value);

@JS('window.requestAnimationFrame')
external JSFunction get _requestAnimationFrame;

@JS('window.requestAnimationFrame')
external set _requestAnimationFrame(JSFunction value);

@JS('ImageBitmapRenderingContext.prototype.transferFromImageBitmap')
external JSFunction get _transferBitmap;

@JS('ImageBitmapRenderingContext.prototype.transferFromImageBitmap')
external set _transferBitmap(JSFunction value);

@JS('WebGL2RenderingContext.prototype.createTexture')
external JSFunction get _createTexture;

@JS('WebGL2RenderingContext.prototype.createTexture')
external set _createTexture(JSFunction value);

@JS('WebGL2RenderingContext.prototype.deleteTexture')
external JSFunction get _deleteTexture;

@JS('WebGL2RenderingContext.prototype.deleteTexture')
external set _deleteTexture(JSFunction value);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpUnitTests();
  late HybridCanvasRasterizer rasterizer;
  late _ExportSurface export;
  late _OnscreenSurface direct;
  late _View first;
  late void Function(double, double) reportRasterTiming;
  var publishDirect = true;
  var failDirectCreation = false;
  var failDirectInitialization = false;
  var directCreations = 0;
  Duration nativeCallbackDelay = Duration.zero;
  Duration readbackDelay = Duration.zero;

  setUp(() async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    publishDirect = true;
    failDirectCreation = false;
    failDirectInitialization = false;
    directCreations = 0;
    nativeCallbackDelay = Duration.zero;
    readbackDelay = Duration.zero;
    rasterizer = HybridCanvasRasterizer(
      (provider, onContextLoss, onRasterTiming) {
        reportRasterTiming = onRasterTiming;
        directCreations++;
        if (failDirectCreation) {
          throw StateError('Direct canvas creation failed.');
        }
        return direct =
            _OnscreenSurface(
                SkwasmOnscreenSurface(
                  failDirectInitialization ? _ContextBoundOnscreenCanvasProvider() : provider,
                  onContextLoss: onContextLoss,
                ),
              )
              ..published = publishDirect
              ..completionDelay = nativeCallbackDelay
              ..readbackDelay = readbackDelay;
      },
      (OffscreenCanvasProvider provider) =>
          export = _ExportSurface(SkwasmOffscreenSurface(provider)),
    );
    first = _View(rasterizer);
    PlatformViewManager.instance.registerFactory(
      'hybrid-test',
      (int id) => createDomHTMLDivElement(),
    );
    PlatformViewManager.instance.renderContent('hybrid-test', 1, null);
    await first.draw(0);
  });

  tearDown(() async {
    first.dispose();
    rasterizer.dispose();
    await Future<void>.delayed(Duration.zero);
    PlatformViewManager.instance.debugClear();
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(3);
  });

  test('renders the first frame as a bitmap and promotes after metrics stabilize', () async {
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(first.rasterizer.debugDirectSurface, isNull);
    expect(_pixel(first.canvases.single.canvasElement), <int>[0, 0, 0, 255]);
    await first.draw(1);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(first.rasterizer.sceneElement.querySelector('flt-canvas-staging'), isNull);
  });

  test('isolated delays and slow wakeups after idle frames keep the direct canvas', () async {
    await first.draw(1);
    for (var frame = 2; frame <= 8; frame++) {
      reportRasterTiming(frame == 5 ? 0.05 : 2.4, 0.3);
      await first.draw(frame);
      expect(first.rasterizer.debugIsDirect, isTrue);
    }
    for (var frame = 9; frame <= 14; frame++) {
      reportRasterTiming(2.4, 7.8);
      await first.draw(frame);
      expect(first.rasterizer.debugIsDirect, isTrue);
    }
  });

  test('busy direct frames switch atomically to bitmaps and idle frames promote again', () async {
    await first.draw(1);
    for (var frame = 2; frame <= 5; frame++) {
      await first.draw(frame);
      reportRasterTiming(2.4, 0.3);
    }
    export.nextFailure = _ExportFailure.exception;
    await expectLater(first.draw(6), throwsStateError);
    expect(first.rasterizer.debugIsDirect, isTrue);
    export.hold();
    final Future<void> replacement = first.draw(6);
    await export.reached.future;
    expect(first.rasterizer.debugIsDirect, isTrue);
    export.release();
    await replacement;
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.single.canvasElement), <int>[6, 0, 0, 255]);
    for (var frame = 7; frame <= 10; frame++) {
      await Future<void>.delayed(const Duration(milliseconds: 12));
      await first.draw(frame);
      expect(first.rasterizer.debugIsDirect, frame == 10);
    }
    expect(directCreations, 1);
  });

  test('continuous resize does not render or read back the direct surface', () async {
    await first.draw(1);
    final int renders = direct.renders;
    final int sourceReads = direct.sourceReads;
    for (var frame = 2; frame < 8; frame++) {
      first.resize(ui.Size(64 + frame.toDouble(), 48));
      await first.draw(frame);
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(direct.renders, renders);
      expect(_pixel(first.canvases.single.canvasElement), <int>[frame, 0, 0, 255]);
    }
    // The source identity is inspected once per frame; pixel observation must
    // not add any reads while the size continues to change.
    expect(direct.sourceReads, sourceReads + 6);
    await first.draw(8);
    expect(direct.renders, renders + 1);
    expect(first.rasterizer.debugIsDirect, isTrue);
  });

  for (final failInitialization in <bool>[false, true]) {
    test(
      'failed direct setup keeps bitmaps and permits a later promotion ($failInitialization)',
      () async {
        failDirectCreation = !failInitialization;
        failDirectInitialization = failInitialization;
        await first.draw(9);
        expect(first.rasterizer.debugIsDirect, isFalse);
        expect(_pixel(first.canvases.single.canvasElement), <int>[9, 0, 0, 255]);
        failDirectCreation = false;
        failDirectInitialization = false;
        await first.draw(10);
        expect(directCreations, 1, reason: 'A failed promotion is not retried every frame.');
        expect(_pixel(first.canvases.single.canvasElement), <int>[10, 0, 0, 255]);
        first.resize(const ui.Size(80, 60));
        await first.draw(11);
        await first.draw(12);
        expect(directCreations, 2);
        expect(first.rasterizer.debugIsDirect, isTrue);
      },
    );
  }

  test('readback errors keep the completed bitmap visible', () async {
    final JSFunction original = _getImageData;
    var attempts = 0;
    JSAny? failReadback(JSObject context, JSNumber x, JSNumber y, JSNumber width, JSNumber height) {
      attempts++;
      throw StateError('Canvas readback failed.');
    }

    _getImageData = failReadback.toJSCaptureThis;
    try {
      await first.draw(9);
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(first.rasterizer.debugDirectSurface, isNull);
      await first.draw(10);
      expect(attempts, 1);
      expect(directCreations, 1);
    } finally {
      _getImageData = original;
    }
    expect(_pixel(first.canvases.single.canvasElement), <int>[10, 0, 0, 255]);
  });

  test('an unavailable placeholder cannot reuse the reference pixels', () async {
    final JSFunction original = _drawImage;
    var ignoredReads = 0;
    void drawImage(JSObject context, JSObject source, JSNumber x, JSNumber y) {
      if (source.isA<DomHTMLCanvasElement>()) {
        // Browsers can ignore drawImage until the worker has published a frame.
        ignoredReads++;
        return;
      }
      original.callAsFunction(context, source, x, y);
    }

    _drawImage = drawImage.toJSCaptureThis;
    try {
      await first.draw(9);
      expect(ignoredReads, greaterThan(0));
      expect(first.rasterizer.debugIsDirect, isFalse);
    } finally {
      _drawImage = original;
    }
    expect(_pixel(first.canvases.single.canvasElement), <int>[9, 0, 0, 255]);
  });

  test('transparent frames keep their bitmap until a visible placeholder is verified', () async {
    publishDirect = false;
    void clear(ui.Canvas canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 128, 96),
        ui.Paint()..blendMode = ui.BlendMode.clear,
      );
    }

    await first.draw(9, paint: clear);
    expect(first.rasterizer.debugIsDirect, isFalse);
    for (var frame = 0; frame < 4; frame++) {
      await first.draw(frame, paint: clear);
    }
    expect(direct.renders, 1);
    expect(_pixel(first.canvases.single.canvasElement), <int>[0, 0, 0, 0]);
    await first.draw(10);
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.single.canvasElement), <int>[10, 0, 0, 255]);
    direct.published = true;
    await first.draw(11);
    expect(first.rasterizer.debugIsDirect, isTrue);
  });

  test('promotes verified pixels when animation callbacks are delayed', () async {
    final JSFunction original = _requestAnimationFrame;
    _requestAnimationFrame = ((JSFunction callback) => 0).toJS;
    try {
      await first.draw(1);
      expect(first.rasterizer.debugIsDirect, isTrue);
      expect(_pixel(direct.canvasImageSource as DomHTMLCanvasElement), <int>[1, 0, 0, 255]);
    } finally {
      _requestAnimationFrame = original;
    }
  });

  test('a failed direct render preserves the old frame until bitmap export completes', () async {
    await first.draw(1);
    final source = direct.canvasImageSource as DomHTMLCanvasElement;
    final List<int> oldPixel = _pixel(source);
    direct.failNextRender = true;
    export.hold();
    final Future<void> pending = first.draw(2);
    await export.reached.future.timeout(const Duration(seconds: 5));
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(source.isConnected, isTrue);
    expect(_pixel(source), oldPixel);
    export.release();
    await pending;
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(first.rasterizer.debugDirectSurface, isNull);
    expect(_pixel(first.canvases.single.canvasElement), <int>[2, 0, 0, 255]);
    await first.draw(3);
    expect(directCreations, 1);
    expect(_pixel(first.canvases.single.canvasElement), <int>[3, 0, 0, 255]);
  });

  test('a missing readback context retains bitmap presentation without retrying', () async {
    final JSFunction original = _getContext;
    var attempts = 0;
    _getContext = ((JSObject canvas, JSString kind, [JSAny? options]) {
      if (kind.toDart == '2d') {
        attempts++;
        return null;
      }
      return original.callAsFunction(canvas, kind, options);
    }).toJSCaptureThis;
    try {
      await first.draw(9);
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(attempts, 1);
      await first.draw(10);
      expect(attempts, 1);
      expect(direct.renders, 1);
    } finally {
      _getContext = original;
    }
    expect(_pixel(first.canvases.single.canvasElement), <int>[10, 0, 0, 255]);
  });

  test('preserves direct pixels and DOM until all exit layers are ready', () async {
    for (var cycle = 0; cycle < 12; cycle++) {
      await first.draw(10 + cycle);
      expect(first.rasterizer.debugIsDirect, isTrue);
      final OnscreenSurface direct = first.rasterizer.debugDirectSurface!;
      final source = direct.canvasImageSource as DomHTMLCanvasElement;
      final List<int> oldPixel = _pixel(source);
      final num? oldWidth = source.width;
      final String oldCssWidth = source.style.width;
      final int context = direct.glContext;
      final List<DomElement> oldChildren = first.rasterizer.sceneElement.children.toList();

      export.hold();
      first.resize(cycle.isEven ? const ui.Size(80, 60) : const ui.Size(64, 48));
      final Future<void> exit = first.draw(100 + cycle, overlay: true);
      await export.reached.future.timeout(const Duration(seconds: 5));
      expect(first.rasterizer.debugIsDirect, isTrue);
      expect(first.rasterizer.sceneElement.children, orderedEquals(oldChildren));
      expect(source.isConnected, isTrue);
      expect(source.width, oldWidth);
      expect(source.style.width, oldCssWidth);
      expect(direct.glContext, context);
      expect(_pixel(source), oldPixel);
      export.release();
      await exit;
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(first.canvases, hasLength(2));
      expect(_pixel(first.canvases.first.canvasElement), <int>[100 + cycle, 0, 0, 255]);
      expect(_pixel(first.canvases.last.canvasElement, x: 10, y: 10), <int>[255, 0, 255, 128]);
      expect(direct.glContext, context);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('shares bitmap export safely across views of different sizes', () async {
    await first.draw(1);
    final second = _View(rasterizer)..resize(const ui.Size(96, 72));
    try {
      await Future.wait<void>(<Future<void>>[first.draw(2), second.draw(3)]);
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(second.rasterizer.debugIsDirect, isFalse);
      expect(first.canvases.single.canvasElement.width, 64);
      expect(second.canvases.single.canvasElement.width, 96);
      expect(_pixel(first.canvases.single.canvasElement), <int>[2, 0, 0, 255]);
      expect(_pixel(second.canvases.single.canvasElement), <int>[3, 0, 0, 255]);
    } finally {
      second.dispose();
    }
    await first.draw(4);
    expect(first.rasterizer.debugIsDirect, isTrue);
  });

  for (final sourceKind in <String>['ImageBitmap', 'HTMLCanvasElement', 'VideoFrame']) {
    test('$sourceKind survives transitions, multiple views, and context loss', () async {
      final ui.Image image = await _textureImage(sourceKind);
      void paint(ui.Canvas canvas) => canvas.drawImageRect(
        image,
        const ui.Rect.fromLTWH(0, 0, 4, 4),
        const ui.Rect.fromLTWH(0, 0, 32, 32),
        ui.Paint(),
      );
      try {
        for (var cycle = 0; cycle < 3; cycle++) {
          await first.draw(1, paint: paint);
          expect(first.rasterizer.debugIsDirect, isTrue);
          _expectTexture(first.canvases.single.canvasElement);
          await first.draw(2, overlay: true, paint: paint);
          expect(first.rasterizer.debugIsDirect, isFalse);
          _expectTexture(first.canvases.first.canvasElement);
        }

        await export.triggerContextLoss();
        await export.handledContextLossEvent;
        await export.initialized;
        await first.draw(3, overlay: true, paint: paint);
        _expectTexture(first.canvases.first.canvasElement);

        final second = _View(rasterizer)..resize(const ui.Size(96, 72));
        try {
          await Future.wait<void>(<Future<void>>[
            first.draw(3, paint: paint),
            second.draw(4, paint: paint),
          ]);
          _expectTexture(first.canvases.single.canvasElement);
          _expectTexture(second.canvases.single.canvasElement);
        } finally {
          second.dispose();
        }

        await first.draw(5, paint: paint);
        expect(first.rasterizer.debugIsDirect, isTrue);
        final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
        await surface.triggerContextLoss();
        await surface.handledContextLossEvent;
        await surface.initialized;
        await rasterizer.debugPendingFrame;
        expect(first.rasterizer.debugIsDirect, isFalse);
        _expectTexture(first.canvases.single.canvasElement);
        await first.draw(7, paint: paint);
        expect(first.rasterizer.debugIsDirect, isTrue);
        _expectTexture(first.canvases.single.canvasElement);
      } finally {
        image.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  test('reducing the Skia cache deletes textures in their owning WebGL context', () async {
    final JSFunction createTexture = _createTexture;
    final JSFunction deleteTexture = _deleteTexture;
    final owners = <JSObject, JSObject>{};
    var trimming = false;
    var deletes = 0;
    var foreignDeletes = 0;
    _createTexture = ((JSObject gl) {
      final texture = createTexture.callAsFunction(gl) as JSObject?;
      if (texture != null) {
        owners[texture] = gl;
      }
      return texture;
    }).toJSCaptureThis;
    _deleteTexture = ((JSObject gl, JSObject? texture) {
      final JSObject? owner = owners[texture];
      if (trimming && owner != null) {
        deletes++;
        if (owner != gl) {
          foreignDeletes++;
        }
      }
      deleteTexture.callAsFunction(gl, texture);
    }).toJSCaptureThis;

    // A blurred layer leaves scratch textures in both the export and direct
    // contexts. The last direct draw makes the direct context current.
    void paint(ui.Canvas canvas) {
      const bounds = ui.Rect.fromLTWH(0, 0, 48, 38);
      canvas.saveLayer(bounds, ui.Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 3, sigmaY: 3));
      canvas.drawRect(bounds, ui.Paint()..color = const ui.Color(0xAA7090B0));
      canvas.drawCircle(
        const ui.Offset(24, 20),
        10,
        ui.Paint()..color = const ui.Color(0xB0FFC864),
      );
      canvas.restore();
    }

    try {
      await first.draw(1);
      await first.draw(2, overlay: true, paint: paint);
      await first.draw(3, paint: paint);
      expect(first.rasterizer.debugIsDirect, isTrue);
      await first.draw(4, paint: paint);
      expect(owners.values.toSet().length, greaterThanOrEqualTo(2));
      trimming = true;
      rasterizer.setResourceCacheMaxBytes(1);
      // The worker receives the cache limits before this draw.
      await first.draw(5);
      expect(deletes, greaterThan(0));
      expect(foreignDeletes, 0);
    } finally {
      _deleteTexture = deleteTexture;
      _createTexture = createTexture;
    }
  }, skip: (renderer as SkwasmRenderer).isMultiThreaded || (renderer as SkwasmRenderer).isWimp);

  test('pending pictures retain a texture after its image is disposed', () async {
    await first.draw(1);
    final ui.Image image = await _textureImage('ImageBitmap');
    export.hold();
    final Future<void> pending = first.draw(
      2,
      overlay: true,
      paint: (ui.Canvas canvas) => canvas.drawImageRect(
        image,
        const ui.Rect.fromLTWH(0, 0, 4, 4),
        const ui.Rect.fromLTWH(0, 0, 32, 32),
        ui.Paint(),
      ),
    );
    await export.reached.future.timeout(const Duration(seconds: 5));
    image.dispose();
    export.release();
    await pending;
    _expectTexture(first.canvases.first.canvasElement);
  });

  test(
    'fragment shader samplers survive transitions and context loss',
    () async {
      final ui.Image image = await _textureImage('ImageBitmap');
      final program = SkwasmFragmentProgram.fromBytes(
        'hybrid-texture',
        utf8.encode(kTextureShaderSksl),
      );
      final ui.FragmentShader shader = program.fragmentShader()
        ..setFloat(0, 32)
        ..setFloat(1, 32)
        ..setImageSampler(0, image);
      void paint(ui.Canvas canvas) =>
          canvas.drawRect(const ui.Rect.fromLTWH(0, 0, 32, 32), ui.Paint()..shader = shader);
      try {
        for (var cycle = 0; cycle < 3; cycle++) {
          await first.draw(1, paint: paint);
          expect(first.rasterizer.debugIsDirect, isTrue);
          _expectTexture(first.canvases.single.canvasElement);
          await first.draw(2, overlay: true, paint: paint);
          expect(first.rasterizer.debugIsDirect, isFalse);
          _expectTexture(first.canvases.first.canvasElement);
        }
        final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
        await surface.triggerContextLoss();
        await surface.handledContextLossEvent;
        await surface.initialized;
        await first.draw(3, paint: paint);
        expect(first.rasterizer.debugIsDirect, isTrue);
        _expectTexture(first.canvases.single.canvasElement);
      } finally {
        shader.dispose();
        image.dispose();
        program.dispose();
      }
    },
    skip: (renderer as SkwasmRenderer).isWimp,
    timeout: const Timeout(Duration(seconds: 30)),
  ); // https://github.com/flutter/flutter/issues/175431

  for (final _ExportFailure failure in _ExportFailure.values) {
    test('export failure $failure preserves the active frame and permits another draw', () async {
      await first.draw(1);
      final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
      final List<DomElement> children = first.rasterizer.sceneElement.children.toList();
      export.nextFailure = failure;
      await expectLater(first.draw(2, overlay: true), throwsStateError);
      expect(first.rasterizer.debugIsDirect, isTrue);
      expect(first.rasterizer.sceneElement.children, orderedEquals(children));
      expect(_pixel(surface.canvasImageSource as DomHTMLCanvasElement), <int>[1, 0, 0, 255]);
      await first.draw(3, overlay: true);
      expect(first.rasterizer.debugIsDirect, isFalse);
      expect(first.canvases, hasLength(2));
      expect(_pixel(first.canvases.first.canvasElement), <int>[3, 0, 0, 255]);
      await first.draw(4);
      expect(first.rasterizer.debugIsDirect, isTrue);
    });
  }

  for (final startDirect in <bool>[true, false]) {
    test(
      'a failed second bitmap transfer preserves the entire frame (direct: $startDirect)',
      () async {
        await first.draw(10, overlay: !startDirect);
        final DomElement scene = first.rasterizer.sceneElement;
        final List<DomElement> children = scene.children.toList();
        final List<HybridDisplayCanvas> canvases = first.canvases;
        final DomHTMLCanvasElement background = startDirect
            ? direct.canvasImageSource as DomHTMLCanvasElement
            : canvases.first.canvasElement;
        final JSFunction transfer = _transferBitmap;
        var transfers = 0;
        _transferBitmap = ((JSObject context, DomImageBitmap bitmap) {
          if (++transfers == 2) {
            bitmap.close();
          }
          transfer.callAsFunction(context, bitmap);
        }).toJSCaptureThis;
        try {
          await expectLater(first.draw(20, overlay: true), throwsA(anything));
        } finally {
          _transferBitmap = transfer;
        }
        expect(transfers, 2);
        expect(scene.children, orderedEquals(children));
        expect(first.canvases, orderedEquals(canvases));
        expect(first.rasterizer.debugIsDirect, startDirect);
        expect(_pixel(background), <int>[10, 0, 0, 255]);
        if (!startDirect) {
          expect(_pixel(canvases.last.canvasElement, x: 10, y: 10), <int>[255, 0, 255, 128]);
        }
        await first.draw(30, overlay: true);
        expect(first.canvases, hasLength(2));
        expect(_pixel(first.canvases.first.canvasElement), <int>[30, 0, 0, 255]);
      },
    );
  }

  test('publishes a single canvas with platform view insertion, movement and removal', () async {
    final DomElement scene = first.rasterizer.sceneElement;
    for (final (ui.Offset? previous, ui.Offset? next) in <(ui.Offset?, ui.Offset?)>[
      (null, const ui.Offset(8, 8)),
      (const ui.Offset(8, 8), const ui.Offset(16, 4)),
      (const ui.Offset(16, 4), null),
    ]) {
      await first.draw(10, platformViewOffset: previous);
      expect(first.rasterizer.debugIsDirect, isTrue);
      final canvas = direct.canvasImageSource as DomHTMLCanvasElement;
      final DomElement? oldSlot = scene.querySelector('flt-platform-view-slot');
      final String? oldTransform = oldSlot?.style.transform;
      export.hold();
      final Future<void> pending = first.draw(20, platformViewOffset: next);
      try {
        await export.reached.future.timeout(const Duration(seconds: 5));
        expect(_pixel(canvas), <int>[10, 0, 0, 255]);
        expect(scene.querySelector('flt-platform-view-slot'), oldSlot);
        expect(oldSlot?.style.transform, oldTransform);
      } finally {
        export.release();
        await pending;
      }
      expect(first.canvases, hasLength(1));
      expect(_pixel(first.canvases.single.canvasElement), <int>[20, 0, 0, 255]);
      final DomElement? slot = scene.querySelector('flt-platform-view-slot');
      expect(slot != null, next != null);
      if (previous != null && next != null) {
        expect(slot!.style.transform, isNot(oldTransform));
      }
    }
  });

  test('updates DPR without resizing the visible direct surface during export', () async {
    await first.draw(1);
    final source = first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement;
    expect(source.style.width, '64px');
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2);
    export.hold();
    final Future<void> resized = first.draw(2);
    await export.reached.future.timeout(const Duration(seconds: 5));
    expect(source.style.width, '64px');
    export.release();
    await resized;
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(first.canvases.single.canvasElement.style.width, '32px');
    await first.draw(3);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(source.style.width, '32px');
  });

  for (final transientExportFailure in <bool>[false, true]) {
    test(
      'restores the last direct frame without an app draw (export fails once: $transientExportFailure)',
      () async {
        await first.draw(1);
        expect(first.rasterizer.debugIsDirect, isTrue);
        final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
        final int context = surface.glContext;
        // The hidden bitmap still holds frame 1. Frame 2's scene and picture are
        // disposed by the caller as soon as its draw completes.
        await first.draw(2);
        expect(_pixel(first.canvases.single.canvasElement), <int>[1, 0, 0, 255]);
        if (transientExportFailure) {
          export.nextFailure = _ExportFailure.exception;
        }
        await surface.triggerContextLoss();
        await surface.handledContextLossEvent;
        await rasterizer.debugPendingFrame;
        expect(first.rasterizer.debugIsDirect, isFalse);
        expect(_pixel(first.canvases.single.canvasElement), <int>[2, 0, 0, 255]);
        expect(first.canvases.single.canvasElement.style.visibility, isNot('hidden'));
        await surface.initialized;
        await first.draw(3);
        expect(first.rasterizer.debugIsDirect, isTrue);
        expect(surface.glContext, isNot(context));
        expect(_pixel(surface.canvasImageSource as DomHTMLCanvasElement), <int>[3, 0, 0, 255]);
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );
  }

  test(
    'idle context recovery replays the committed clip after the application mutates its path',
    () async {
      await first.draw(1);
      final clip = ui.Path()..addRect(const ui.Rect.fromLTWH(0, 0, 32, 48));
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 64, 48),
        ui.Paint()..color = const ui.Color(0xFF00FF00),
      );
      final ui.Picture picture = recorder.endRecording();
      final scene =
          (ui.SceneBuilder()
                    ..pushClipPath(clip)
                    ..addPicture(ui.Offset.zero, picture)
                    ..pop())
                  .build()
              as LayerScene;
      try {
        await first.rasterizer.draw(scene.layerTree, first.view.physicalSize, null);
      } finally {
        scene.dispose();
        picture.dispose();
      }
      clip
        ..reset()
        ..addRect(const ui.Rect.fromLTWH(32, 0, 32, 48));
      final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
      await rasterizer.debugPendingFrame;
      final DomHTMLCanvasElement canvas = first.canvases.single.canvasElement;
      expect(_pixel(canvas, x: 8, y: 8), <int>[0, 255, 0, 255]);
      expect(_pixel(canvas, x: 48, y: 8), <int>[0, 0, 0, 0]);
    },
  );

  test('context loss during a newer direct draw restores the newer frame', () async {
    await first.draw(1);
    final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
    direct.hold();
    final Future<void> frame = first.draw(2);
    try {
      await direct.reached.future.timeout(const Duration(seconds: 5));
      await surface.triggerContextLoss();
      await surface.handledContextLossEvent;
    } finally {
      direct.release();
    }
    await frame;
    await rasterizer.debugPendingFrame;
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.single.canvasElement), <int>[2, 0, 0, 255]);
  });

  test('disposal during an idle context loss never republishes the view', () async {
    await first.draw(1);
    final OnscreenSurface surface = first.rasterizer.debugDirectSurface!;
    export.hold();
    await surface.triggerContextLoss();
    await surface.handledContextLossEvent;
    try {
      await export.reached.future.timeout(const Duration(seconds: 5));
      first.dispose();
      rasterizer.dispose();
      expect(export.isDisposed, isFalse);
    } finally {
      export.release();
    }
    await rasterizer.debugPendingFrame;
    expect(export.isDisposed, isTrue);
    expect(first.rasterizer.sceneElement.isConnected, isFalse);
  });

  test('observes a DPR change that arrives during a pending direct frame', () async {
    // Warm the transferred context and enter from a bitmap composition. Cold
    // publication may safely exceed the observation window; this test requires
    // an active direct frame to hold while changing the DPR.
    await first.draw(0);
    await first.draw(0, overlay: true);
    await first.draw(1);
    expect(
      first.rasterizer.debugIsDirect,
      isTrue,
      reason: 'The frame must be direct before holding its native work.',
    );
    direct.hold();
    final Future<void> pending = first.draw(2);
    await direct.reached.future.timeout(const Duration(seconds: 5));
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2);
    direct.release();
    await pending;
    await first.draw(3);
    expect(first.rasterizer.debugIsDirect, isFalse);
    await first.draw(4);
    expect(first.rasterizer.debugIsDirect, isTrue);
    final source = first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement;
    expect(source.style.width, '32px');
  });

  test('observes document adoption during a pending direct frame', () async {
    await first.draw(1);
    final int originalContext = first.rasterizer.debugDirectSurface!.glContext;
    final DomHTMLIFrameElement frame = createDomHTMLIFrameElement();
    domDocument.body!.append(frame);
    try {
      direct.hold();
      final Future<void> pending = first.draw(2);
      await direct.reached.future.timeout(const Duration(seconds: 5));
      final destination = frame.contentWindow.document as DomHTMLDocument;
      destination.body!.append(first.host);
      direct.release();
      await pending;
      await first.draw(3);
      expect(first.rasterizer.debugIsDirect, isFalse);
      await first.draw(4);
      expect(first.rasterizer.debugIsDirect, isTrue);
      final OnscreenSurface adopted = first.rasterizer.debugDirectSurface!;
      expect(adopted.glContext, isNot(originalContext));
      expect((adopted.canvasImageSource as DomHTMLCanvasElement).ownerDocument, destination);
    } finally {
      first.dispose();
      frame.remove();
    }
  });

  test('a disposed view never publishes a pending bitmap composition', () async {
    await first.draw(1);
    export.hold();
    final Future<void> pending = first.draw(2, overlay: true);
    await export.reached.future.timeout(const Duration(seconds: 5));
    first.dispose();
    export.release();
    await pending;
    expect(first.rasterizer.sceneElement.querySelectorAll('canvas'), isEmpty);
    expect(first.host.children, isEmpty);
    // The shared export remains usable by a subsequent view.
    final second = _View(rasterizer);
    try {
      await second.draw(3);
      expect(second.rasterizer.debugIsDirect, isFalse);
      await second.draw(4);
      expect(second.rasterizer.debugIsDirect, isTrue);
    } finally {
      second.dispose();
    }
  });

  test(
    'disposing during export releases surfaces after drawing and completes queued timings',
    () async {
      final active = FrameTimingRecorder()..recordBuildFinish();
      final queued = FrameTimingRecorder()..recordBuildFinish();
      final reportedTimings = <ui.FrameTiming>[];
      EnginePlatformDispatcher.instance.onReportTimings = reportedTimings.addAll;
      FrameTimingRecorder.debugResetFrameTimings();
      addTearDown(() {
        EnginePlatformDispatcher.instance.onReportTimings = null;
        FrameTimingRecorder.debugResetFrameTimings();
      });

      export.hold();
      final Future<void> pending = first.draw(1, overlay: true, timing: active);
      await Future.any(<Future<void>>[pending, export.reached.future])
          .timeout(const Duration(seconds: 5));
      final Future<void> waiting = first.draw(2, timing: queued);
      try {
        first.dispose();
        rasterizer.dispose();
        expect(export.isDisposed, isFalse);
        expect(first.rasterizer.displayFactory.debugSurfaceCount, greaterThan(0));
      } finally {
        export.release();
        await Future.wait(<Future<void>>[pending, waiting]);
      }
      active.submitTimings();
      queued.submitTimings();
      expect(<ui.FrameTiming>[
        ...reportedTimings,
        ...FrameTimingRecorder.debugFrameTimings,
      ], hasLength(2));
      expect(export.isDisposed, isTrue);
      expect(first.rasterizer.displayFactory.debugSurfaceCount, 0);
      expect(first.rasterizer.displayFactory.debugCacheSize, 0);
    },
  );

  test('omits a platform view removed while bitmap export is pending', () async {
    await first.draw(1);
    export.hold();
    final Future<void> pending = first.draw(2, overlay: true);
    await export.reached.future.timeout(const Duration(seconds: 5));
    PlatformViewManager.instance.clearPlatformView(1);
    export.release();
    await pending;
    expect(first.rasterizer.sceneElement.querySelectorAll('flt-platform-view-slot'), isEmpty);
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.first.canvasElement), <int>[2, 0, 0, 255]);
    await first.draw(3);
    expect(first.rasterizer.debugIsDirect, isTrue);
  });

  test('reattaches a platform view disposed while exporting the same scene', () async {
    await first.draw(1, overlay: true);
    final DomElement scene = first.rasterizer.sceneElement;
    final PlatformViewEmbedder embedder = first.rasterizer.viewEmbedder;
    final List<HybridDisplayCanvas> canvases = first.canvases;
    final List<DomElement> canvasHosts = canvases.map((canvas) => canvas.hostElement).toList();
    final DomElement slot = scene.querySelector('flt-platform-view-slot')!;
    expect(scene.children, orderedEquals(<DomElement>[canvasHosts.first, slot, canvasHosts.last]));

    export.hold();
    final Future<void> pending = first.draw(2, overlay: true);
    try {
      await export.reached.future.timeout(const Duration(seconds: 5));
      expect(_pixel(canvases.first.canvasElement), <int>[1, 0, 0, 255]);
      embedder.disposeView(1);
    } finally {
      export.release();
      await pending;
    }
    expect(PlatformViewManager.instance.knowsViewId(1), isTrue);
    expect(embedder.debugActiveCompositionOrder, isEmpty);
    expect(scene.children, orderedEquals(canvasHosts));
    expect(_pixel(canvases.first.canvasElement), <int>[2, 0, 0, 255]);

    await first.draw(3, overlay: true);
    final DomElement restoredSlot = scene.querySelector('flt-platform-view-slot')!;
    expect(
      scene.children,
      orderedEquals(<DomElement>[canvasHosts.first, restoredSlot, canvasHosts.last]),
    );
    expect(embedder.debugActiveCompositionOrder, orderedEquals(<int>[1]));
    expect(_pixel(canvases.first.canvasElement), <int>[3, 0, 0, 255]);
  });

  test('publishes the debug bounds bitmap above the scene', () async {
    debugOverlayOptimizationBounds = true;
    addTearDown(() => debugOverlayOptimizationBounds = false);
    await first.draw(1, overlay: true);
    final overlay = first.rasterizer.viewEmbedder.debugBoundsCanvas! as HybridDisplayCanvas;
    expect(first.rasterizer.sceneElement.lastElementChild, overlay.hostElement);
    expect(_pixel(overlay.canvasElement), <int>[0, 0, 255, 100]);
  });

  test('keeps bitmap presentation while detached and promotes after attachment', () async {
    first.host.remove();
    await first.draw(1);
    expect(first.rasterizer.debugIsDirect, isFalse);
    domDocument.body!.append(first.host);
    await first.draw(2);
    expect(first.rasterizer.debugIsDirect, isTrue);
  });

  test('joins pending direct work before preparing an exit', () async {
    await first.draw(1);
    direct.hold();
    final Future<void> pending = first.draw(2);
    await direct.reached.future.timeout(const Duration(seconds: 5));
    final Future<void> exit = first.draw(3, overlay: true);
    await Future<void>.delayed(Duration.zero);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(first.canvases, hasLength(1));
    direct.release();
    await Future.wait<void>(<Future<void>>[pending, exit]);
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.first.canvasElement), <int>[3, 0, 0, 255]);
  });

  test('unpublished direct pixels keep the completed bitmap visible', () async {
    publishDirect = false;
    await first.draw(9);
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(_pixel(first.canvases.single.canvasElement), <int>[9, 0, 0, 255]);
    final int attempts = direct.renders;
    await first.draw(10);
    expect(first.rasterizer.debugIsDirect, isFalse);
    expect(direct.renders, attempts, reason: 'A failed entry is not retried on every frame.');
    expect(_pixel(first.canvases.single.canvasElement), <int>[10, 0, 0, 255]);
  });

  test('checks published pixels when the observation timer is throttled', () async {
    var delayedObservations = 0;
    await runZoned(
      () => first.draw(9),
      zoneSpecification: ZoneSpecification(
        createTimer:
            (Zone self, ZoneDelegate parent, Zone zone, Duration delay, void Function() f) {
              if (delay == const Duration(milliseconds: 16)) {
                delayedObservations++;
                return parent.createTimer(zone, const Duration(milliseconds: 150), f);
              }
              return parent.createTimer(zone, delay, f);
            },
      ),
    );
    expect(delayedObservations, 1);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(
      _pixel(first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement),
      <int>[9, 0, 0, 255],
    );
  });

  test('slow native completion does not consume the placeholder observation budget', () async {
    nativeCallbackDelay = const Duration(milliseconds: 150);
    await first.draw(9);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(
      _pixel(first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement),
      <int>[9, 0, 0, 255],
    );
  });

  test('slow reference readback does not consume the placeholder observation budget', () async {
    final JSFunction original = _getImageData;
    _getImageData = ((JSObject context, JSNumber x, JSNumber y, JSNumber width, JSNumber height) {
      _getImageData = original;
      // Simulate the first full-size readback taking longer than the
      // observation window, without delaying subsequent observations.
      final timer = Stopwatch()..start();
      while (timer.elapsedMilliseconds < 150) {}
      return original.callAsFunction(context, x, y, width, height);
    }).toJSCaptureThis;
    try {
      await first.draw(9);
      expect(first.rasterizer.debugIsDirect, isTrue);
      expect(
        _pixel(first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement),
        <int>[9, 0, 0, 255],
      );
    } finally {
      _getImageData = original;
    }
  });

  test('translucent and antialiased pixels survive bitmap to direct entry', () async {
    final second = _View(rasterizer);
    await first.draw(8, transparent: true);
    final List<int> expected = _pixels(first.canvases.single.canvasElement);
    second.dispose();
    await first.draw(8, transparent: true);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(
      _pixels(first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement),
      expected,
    );
  });

  test('accepts verified pixels when a synchronous observation finishes late', () async {
    // Let the placeholder publish before injecting a pause into the first
    // observation. The test exercises a late match, not unpublished pixels.
    nativeCallbackDelay = const Duration(milliseconds: 150);
    readbackDelay = const Duration(milliseconds: 120);
    await first.draw(9);
    expect(first.rasterizer.debugIsDirect, isTrue);
    expect(
      _pixel(first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement),
      <int>[9, 0, 0, 255],
    );
  });

  test('promotes a full-size DPR 2 canvas within the observation budget', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2);
    first.resize(const ui.Size(2048, 1536));
    final second = _View(rasterizer);
    await first.draw(8, transparent: true);
    expect(first.rasterizer.debugIsDirect, isFalse);
    second.dispose();
    await first.draw(8, transparent: true);
    expect(first.rasterizer.debugIsDirect, isTrue);
    final source = first.rasterizer.debugDirectSurface!.canvasImageSource as DomHTMLCanvasElement;
    expect(source.width, 2048);
    expect(source.height, 1536);
    expect(_pixel(source), <int>[8, 0, 0, 255]);
  });

  test('recreates transferred presentation in the destination document', () async {
    await first.draw(1);
    final int originalContext = first.rasterizer.debugDirectSurface!.glContext;
    final DomHTMLIFrameElement frame = createDomHTMLIFrameElement();
    domDocument.body!.append(frame);
    try {
      final destination = frame.contentWindow.document as DomHTMLDocument;
      destination.body!.append(first.host);
      await first.draw(2);
      expect(first.rasterizer.debugIsDirect, isFalse);
      await first.draw(3);
      expect(first.rasterizer.debugIsDirect, isTrue);
      final OnscreenSurface adopted = first.rasterizer.debugDirectSurface!;
      expect(adopted.glContext, isNot(originalContext));
      expect((adopted.canvasImageSource as DomHTMLCanvasElement).ownerDocument, destination);
      expect(_pixel(adopted.canvasImageSource as DomHTMLCanvasElement), <int>[3, 0, 0, 255]);
      expect(first.rasterizer.sceneElement.querySelector('flt-canvas-staging'), isNull);
      domDocument.body!.append(first.host);
      await first.draw(4);
      await first.draw(5);
      expect(first.rasterizer.debugIsDirect, isTrue);
      expect(first.rasterizer.sceneElement.querySelector('flt-canvas-staging'), isNull);
    } finally {
      domDocument.body!.append(first.host);
      frame.remove();
    }
  });

  test('disposal releases native context-loss subscriptions', () async {
    final int before = SkwasmCallbackHandler.instance.debugPendingCallbackCount;
    await first.draw(1);
    expect(SkwasmCallbackHandler.instance.debugPendingCallbackCount, before + 1);
    first.dispose();
    rasterizer.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(SkwasmCallbackHandler.instance.debugPendingCallbackCount, before - 1);
  });
}

class _View {
  _View(HybridCanvasRasterizer parent) {
    domDocument.body!.append(host);
    view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
    resize(const ui.Size(64, 48));
    rasterizer = parent.createViewRasterizer(view);
  }

  final DomElement host = createDomHTMLDivElement();
  late final EngineFlutterView view;
  late final HybridCanvasViewRasterizer rasterizer;
  bool _disposed = false;

  List<HybridDisplayCanvas> get canvases => rasterizer.viewEmbedder.debugActiveComposition.canvases
      .map((CompositionCanvas canvas) => canvas.displayCanvas! as HybridDisplayCanvas)
      .toList();

  void resize(ui.Size size) {
    view.debugPhysicalSizeOverride = size;
    view.debugForceResize();
  }

  Future<void> draw(
    int frame, {
    bool overlay = false,
    bool transparent = false,
    ui.Offset? platformViewOffset,
    FrameTimingRecorder? timing,
    void Function(ui.Canvas)? paint,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      transparent ? const ui.Rect.fromLTWH(0, 0, 6, 6) : const ui.Rect.fromLTWH(0, 0, 128, 96),
      ui.Paint()..color = ui.Color(0xFF000000 | frame << 16),
    );
    if (transparent) {
      canvas.drawCircle(
        const ui.Offset(28.25, 24.5),
        19.75,
        ui.Paint()..color = const ui.Color(0x7FA43EC1),
      );
      canvas.drawRect(
        const ui.Rect.fromLTWH(8, 6, 23, 16),
        ui.Paint()..color = const ui.Color(0x031337AD),
      );
    }
    paint?.call(canvas);
    final ui.Picture picture = recorder.endRecording();
    final builder = ui.SceneBuilder()..addPicture(ui.Offset.zero, picture);
    ui.Picture? foreground;
    if (overlay || platformViewOffset != null) {
      builder.addPlatformView(
        1,
        offset: platformViewOffset ?? const ui.Offset(8, 8),
        width: 20,
        height: 20,
      );
    }
    if (overlay) {
      final foregroundRecorder = ui.PictureRecorder();
      ui.Canvas(foregroundRecorder).drawRect(
        const ui.Rect.fromLTWH(8, 8, 12, 12),
        ui.Paint()..color = const ui.Color(0x80FF00FF),
      );
      foreground = foregroundRecorder.endRecording();
      builder.addPicture(ui.Offset.zero, foreground);
    }
    final scene = builder.build() as LayerScene;
    try {
      await rasterizer.draw(scene.layerTree, view.physicalSize, timing);
    } finally {
      scene.dispose();
      picture.dispose();
      foreground?.dispose();
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    rasterizer.dispose();
    view.dispose();
    host.remove();
  }
}

@JS('VideoFrame')
extension type _TestVideoFrame._(JSObject _) implements VideoFrame {
  external _TestVideoFrame(DomHTMLCanvasElement source, JSObject init);
}

Future<ui.Image> _textureImage(String kind) async {
  final DomHTMLCanvasElement source = createDomCanvasElement(width: 4, height: 4);
  final DomCanvasRenderingContext2D context = source.context2D;
  for (final (x, y, color) in <(int, int, String)>[
    (0, 0, '#ff0000'),
    (2, 0, '#00ff00'),
    (0, 2, '#0000ff'),
    (2, 2, '#ffffff'),
  ]) {
    context.fillStyle = color.toJS;
    context.fillRect(x, y, 2, 2);
  }
  final JSObject texture = switch (kind) {
    'ImageBitmap' => await createImageBitmap(source),
    'VideoFrame' => _TestVideoFrame(source, <String, int>{'timestamp': 0}.jsify()! as JSObject),
    _ => source,
  };
  return renderer.createImageFromTextureSource(
    texture,
    width: 4,
    height: 4,
    transferOwnership: true,
  );
}

void _expectTexture(DomHTMLCanvasElement canvas) {
  expect(_pixel(canvas, x: 2, y: 2), <int>[255, 0, 0, 255]);
  expect(_pixel(canvas, x: 30, y: 2), <int>[0, 255, 0, 255]);
  expect(_pixel(canvas, x: 2, y: 30), <int>[0, 0, 255, 255]);
  expect(_pixel(canvas, x: 30, y: 30), <int>[255, 255, 255, 255]);
}

List<int> _pixel(DomHTMLCanvasElement source, {int x = 0, int y = 0}) {
  final DomHTMLCanvasElement readback = createDomCanvasElement(width: 1, height: 1);
  try {
    readback.context2D.drawImage(source, -x, -y);
    return readback.context2D.getImageData(0, 0, 1, 1).data.toList();
  } finally {
    readback.width = readback.height = 0;
  }
}

List<int> _pixels(DomHTMLCanvasElement source) {
  final DomHTMLCanvasElement readback = createDomCanvasElement(
    width: source.width!.toInt(),
    height: source.height!.toInt(),
  );
  try {
    readback.context2D.drawImage(source, 0, 0);
    return readback.context2D
        .getImageData(0, 0, source.width!.toInt(), source.height!.toInt())
        .data
        .toList();
  } finally {
    readback.width = readback.height = 0;
  }
}

class _ContextBoundOnscreenCanvasProvider extends OnscreenCanvasProvider {
  @override
  DomHTMLCanvasElement acquireCanvas(BitmapSize size, {required ui.VoidCallback onContextLost}) {
    final DomHTMLCanvasElement canvas = super.acquireCanvas(size, onContextLost: onContextLost);
    // Transferring a canvas with a context makes asynchronous initialization fail.
    expect(canvas.getContext('2d'), isNotNull);
    return canvas;
  }
}

class _OnscreenSurface extends _TestSurface<SkwasmOnscreenSurface> implements OnscreenSurface {
  _OnscreenSurface(super.delegate);
  bool published = true;
  bool failNextRender = false;
  Duration completionDelay = Duration.zero;
  Duration readbackDelay = Duration.zero;
  int sourceReads = 0;
  int renders = 0;
  final DomHTMLCanvasElement _unpublished = createDomCanvasElement(width: 64, height: 48);

  @override
  DomCanvasImageSource get canvasImageSource {
    sourceReads++;
    if (sourceReads == 2 && readbackDelay != Duration.zero) {
      // Model a blocking browser readback/GC pause after observation started.
      final timer = Stopwatch()..start();
      while (timer.elapsed < readbackDelay) {
        // Synchronous browser work cannot be preempted by a Dart timer.
      }
    }
    return published ? delegate.canvasImageSource : _unpublished;
  }

  @override
  Future<void> rasterizeToCanvas(ui.Picture picture) async {
    renders++;
    if (failNextRender) {
      failNextRender = false;
      throw StateError('Direct rendering failed.');
    }
    final Completer<void>? release = _release;
    if (release != null) {
      reached.complete();
      await release.future;
    }
    await delegate.rasterizeToCanvas(picture);
    if (completionDelay != Duration.zero) {
      await Future<void>.delayed(completionDelay);
    }
  }

  @override
  DomElement get hostElement => delegate.hostElement;
  @override
  bool get isConnected => delegate.isConnected;
  @override
  void initialize() => delegate.initialize();
  @override
  void setIsOverlay(bool isOverlay) => delegate.setIsOverlay(isOverlay);
}

enum _ExportFailure { exception, emptyResult }

// Delay actual Skwasm exports to observe the old frame during native work.
class _ExportSurface extends _TestSurface<SkwasmOffscreenSurface> implements OffscreenSurface {
  _ExportSurface(super.delegate);
  _ExportFailure? nextFailure;

  @override
  Future<List<DomImageBitmap>> rasterizeToImageBitmaps(
    BitmapSize size,
    List<ui.Picture> pictures,
  ) async {
    final _ExportFailure? failure = nextFailure;
    nextFailure = null;
    switch (failure) {
      case _ExportFailure.exception:
        throw StateError('Simulated export failure.');
      case _ExportFailure.emptyResult:
        return <DomImageBitmap>[];
      case null:
        break;
    }
    final Completer<void>? release = _release;
    if (release != null) {
      reached.complete();
      await release.future;
    }
    return delegate.rasterizeToImageBitmaps(size, pictures);
  }

  @override
  Future<void> rasterizeToCanvasSource(
    BitmapSize size,
    List<ui.Picture> pictures,
    void Function(int index, DomCanvasImageSource source) onRendered,
  ) => delegate.rasterizeToCanvasSource(size, pictures, onRendered);
}

class _TestSurface<S extends Surface> extends Surface {
  _TestSurface(this.delegate);
  final S delegate;
  Completer<void>? _release;
  late Completer<void> reached;

  void hold() {
    reached = Completer<void>();
    _release = Completer<void>();
  }

  void release() {
    _release!.complete();
    _release = null;
  }

  @override
  FutureOr<void> setSize(BitmapSize size) => delegate.setSize(size);
  @override
  Future<ByteData?> rasterizeImage(ui.Image image, ui.ImageByteFormat format) =>
      delegate.rasterizeImage(image, format);
  @override
  bool get supportsPngEncoding => delegate.supportsPngEncoding;
  @override
  void setSkiaResourceCacheMaxBytes(int bytes) => delegate.setSkiaResourceCacheMaxBytes(bytes);
  @override
  Future<void> recreateContextForCanvas(DomEventTarget canvas) =>
      delegate.recreateContextForCanvas(canvas);
  @override
  void disposeResources() => delegate.dispose();
  @override
  Future<void> get initialized => delegate.initialized;
  @override
  DomCanvasImageSource get canvasImageSource => delegate.canvasImageSource;
  @override
  Future<void> rasterizeToCanvas(ui.Picture picture) => delegate.rasterizeToCanvas(picture);
  @override
  int get glContext => delegate.glContext;
  @override
  Future<void> triggerContextLoss() => delegate.triggerContextLoss();
  @override
  Future<void> get handledContextLossEvent => delegate.handledContextLossEvent;
}
