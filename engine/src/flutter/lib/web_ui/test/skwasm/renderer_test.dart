// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/test_initialization.dart';

@JS('OffscreenCanvas.prototype.getContext')
external JSFunction get _getOffscreenContext;

@JS('OffscreenCanvas.prototype.getContext')
external set _getOffscreenContext(JSFunction value);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpUnitTests();
  group('SkwasmRenderer rasterizer', () {
    final testRenderer = renderer as SkwasmRenderer;

    setUp(() {
      debugOverrideJsConfiguration(null);
      testRenderer.debugResetRasterizer();
    });

    tearDown(() {
      ui_web.browser.debugBrowserEngineOverride = null;
      ui_web.browser.debugOperatingSystemOverride = null;
      debugOverrideJsConfiguration(null);
      testRenderer.debugResetRasterizer();
    });

    for (final ui_web.BrowserEngine engine in ui_web.BrowserEngine.values) {
      test('requires opt-in on every platform for $engine', () {
        ui_web.browser.debugBrowserEngineOverride = engine;
        for (final ui_web.OperatingSystem os in ui_web.OperatingSystem.values) {
          ui_web.browser.debugOperatingSystemOverride = os;
          testRenderer.debugResetRasterizer();
          expect(testRenderer.rasterizer, isA<OffscreenCanvasRasterizer>(), reason: '$os');
        }
      });
    }

    for (final enabled in <bool>[true, false]) {
      test('honors explicit hybrid $enabled on every platform', () {
        debugOverrideJsConfiguration(
          <String, Object?>{'skwasmUseHybridRasterizer': enabled}.jsify()
              as JsFlutterConfiguration?,
        );
        for (final ui_web.BrowserEngine engine in ui_web.BrowserEngine.values) {
          ui_web.browser.debugBrowserEngineOverride = engine;
          for (final ui_web.OperatingSystem os in ui_web.OperatingSystem.values) {
            ui_web.browser.debugOperatingSystemOverride = os;
            testRenderer.debugResetRasterizer();
            expect(
              testRenderer.rasterizer,
              enabled && browserSupportsTransferControlToOffscreen
                  ? isA<HybridCanvasRasterizer>()
                  : isA<OffscreenCanvasRasterizer>(),
              reason: '$engine on $os',
            );
          }
        }
      });
    }

    test(
      'the default rasterizer reports its first WebGL2 failure and skips later frames',
      () async {
        final JSFunction original = _getOffscreenContext;
        var denied = 0;
        final DomElement host = createDomHTMLDivElement();
        domDocument.body!.append(host);
        final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
        final FlutterViewManager manager = EnginePlatformDispatcher.instance.viewManager;
        manager.registerView(view);
        const size = ui.Size(32, 32);
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(ui.Offset.zero & size, ui.Paint());
        final ui.Picture picture = recorder.endRecording();
        final ui.Scene scene = (ui.SceneBuilder()..addPicture(ui.Offset.zero, picture)).build();
        _getOffscreenContext = ((JSObject canvas, JSString kind, JSAny? options) {
          if (kind.toDart == 'webgl2') {
            denied++;
            return null;
          }
          return original.callAsFunction(canvas, kind, options);
        }).toJSCaptureThis;
        try {
          expect(testRenderer.rasterizer, isA<OffscreenCanvasRasterizer>());
          await expectLater(
            testRenderer.renderScene(scene, view, size: size),
            throwsA(
              isA<StateError>().having((error) => error.message, 'message', contains('WebGL2')),
            ),
          );
          await testRenderer.renderScene(scene, view, size: size);
          expect(denied, 1);
        } finally {
          _getOffscreenContext = original;
          scene.dispose();
          picture.dispose();
          manager.disposeAndUnregisterView(view.viewId);
          host.remove();
        }
      },
      skip: testRenderer.isMultiThreaded,
    );

    test('uses an offscreen picture surface for PNG image export', () async {
      debugOverrideJsConfiguration(
        <String, Object?>{'skwasmUseHybridRasterizer': true}.jsify() as JsFlutterConfiguration?,
      );

      testRenderer.debugResetRasterizer();

      if (testRenderer.rasterizer is! HybridCanvasRasterizer) {
        return;
      }
      expect(testRenderer.pictureToImageSurface, isA<OffscreenSurface>());

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawColor(const ui.Color(0xFF00FF00), ui.BlendMode.src);
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(2, 2);
      try {
        final ByteData? data = await image.toByteData(format: ui.ImageByteFormat.png);
        expect(data, isNotNull);
        expect(data!.lengthInBytes, greaterThan(0));
      } finally {
        image.dispose();
        picture.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('picture to image preserves rendered pixels', () async {
      for (final mode in <String>['bitmap', 'hybrid']) {
        debugOverrideJsConfiguration(
          <String, Object?>{'skwasmUseHybridRasterizer': mode == 'hybrid'}.jsify()
              as JsFlutterConfiguration?,
        );
        testRenderer.debugResetRasterizer();

        if (mode == 'bitmap') {
          expect(testRenderer.rasterizer, isA<OffscreenCanvasRasterizer>());
        } else if (browserSupportsTransferControlToOffscreen) {
          expect(testRenderer.rasterizer, isA<HybridCanvasRasterizer>());
        }

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder, const ui.Rect.fromLTWH(0, 0, 2, 2));
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 1, 1),
          ui.Paint()..color = const ui.Color(0xFFFF0000),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(1, 0, 1, 1),
          ui.Paint()..color = const ui.Color(0xFF00FF00),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 1, 1, 1),
          ui.Paint()..color = const ui.Color(0xFF0000FF),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(1, 1, 1, 1),
          ui.Paint()..color = const ui.Color(0xFFFFFFFF),
        );
        final ui.Picture picture = recorder.endRecording();
        final ui.Image image = await picture.toImage(2, 2);
        try {
          final ByteData? data = await image.toByteData();
          expect(data, isNotNull);
          expect(data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), <int>[
            0xFF,
            0x00,
            0x00,
            0xFF,
            0x00,
            0xFF,
            0x00,
            0xFF,
            0x00,
            0x00,
            0xFF,
            0xFF,
            0xFF,
            0xFF,
            0xFF,
            0xFF,
          ]);
          final ByteData? pngData = await image.toByteData(format: ui.ImageByteFormat.png);
          expect(pngData, isNotNull);
          final Uint8List pngBytes = pngData!.buffer.asUint8List(
            pngData.offsetInBytes,
            pngData.lengthInBytes,
          );
          expect(pngBytes.sublist(0, 8), <int>[137, 80, 78, 71, 13, 10, 26, 10]);

          final ui.Codec codec = await ui.instantiateImageCodec(pngBytes);
          final ui.FrameInfo decodedFrame = await codec.getNextFrame();
          try {
            final ByteData? decodedData = await decodedFrame.image.toByteData();
            expect(decodedData, isNotNull);
            expect(
              decodedData!.buffer.asUint8List(decodedData.offsetInBytes, decodedData.lengthInBytes),
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            );
          } finally {
            decodedFrame.image.dispose();
            codec.dispose();
          }
        } finally {
          image.dispose();
          picture.dispose();
        }
      }
    }, timeout: const Timeout(Duration(seconds: 10)));
  });
}
