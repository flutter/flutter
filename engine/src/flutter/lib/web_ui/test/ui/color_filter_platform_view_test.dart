// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/rendering.dart';
import '../common/test_initialization.dart';
import 'utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

const String _platformViewType = 'color-filter-test-view';

const ui.Color _red = ui.Color(0xFFFF0000);
const ui.Color _white = ui.Color(0xFFFFFFFF);

const List<int> _transparent = <int>[0, 0, 0, 0];
const List<int> _opaqueWhite = <int>[255, 255, 255, 255];
const List<int> _opaqueBlue = <int>[0, 0, 255, 255];

/// A filter that turns transparent black into `[0, 0, 0, 51]`, as in
/// https://github.com/flutter/flutter/issues/197591.
const ui.ColorFilter _saturationFilter = ui.ColorFilter.mode(
  ui.Color(0x33000000),
  ui.BlendMode.saturation,
);

/// An identity color matrix with an alpha bias of 51, which also turns
/// transparent black into `[0, 0, 0, 51]`.
const ui.ColorFilter _alphaBiasFilter = ui.ColorFilter.matrix(<double>[
  1, 0, 0, 0, 0, //
  0, 1, 0, 0, 0, //
  0, 0, 1, 0, 0, //
  0, 0, 0, 1, 51, //
]);

/// [_red] after [_saturationFilter]: 20% of the luminosity grey (0.3) blended
/// with 80% of the original red.
const List<int> _desaturatedRed = <int>[219, 15, 15, 255];

/// Opaque blue after [_saturationFilter].
const List<int> _desaturatedBlue = <int>[6, 6, 210, 255];

/// The platform view sits inside the dialog panel.
const ui.Offset _platformViewOffset = ui.Offset(20, 120);
const double _platformViewWidth = 200;
const double _platformViewHeight = 120;

/// Flutter content painted over the platform view, which forces a second
/// canvas above the platform view.
const ui.Rect _overlayRect = ui.Rect.fromLTWH(180, 200, 32, 24);
const int _overlayX = 196;
const int _overlayY = 212;

/// A rect under the dialog panel, whose center is `(232, 48)`.
const ui.Rect _underDialogRect = ui.Rect.fromLTWH(200, 16, 64, 64);
const int _underDialogX = 232;
const int _underDialogY = 48;

/// The dialog panel, which covers [_underDialogRect] and the platform view.
const ui.Rect _dialogRect = ui.Rect.fromLTWH(0, 0, 300, 300);

/// Only canvases filled with `transferFromImageBitmap` keep their contents
/// after the frame. WebGL canvases (used by `MultiSurfaceRasterizer`) may be
/// cleared once composited, so their pixels can't be read back reliably.
bool get _canReadBackCanvases => renderer.rasterizer is OffscreenCanvasRasterizer;

ui.Picture _rectPicture(ui.Rect rect, ui.Color color) {
  final ui.Picture picture = drawPicture((ui.Canvas canvas) {
    canvas.drawRect(rect, ui.Paint()..color = color);
  });
  addTearDown(picture.dispose);
  return picture;
}

void _addPlatformView(ui.SceneBuilder sb) {
  sb.addPlatformView(
    1,
    offset: _platformViewOffset,
    width: _platformViewWidth,
    height: _platformViewHeight,
  );
}

Future<List<DomHTMLCanvasElement>> _renderAndQueryCanvases(ui.SceneBuilder sb) async {
  await renderScene(sb.build());
  final DomElement sceneHost = EnginePlatformDispatcher.instance.implicitView!.dom.sceneHost;
  return sceneHost.querySelectorAll('flt-scene canvas').cast<DomHTMLCanvasElement>().toList();
}

List<int> _readCanvasPixel(DomHTMLCanvasElement sourceCanvas, int x, int y) {
  final DomHTMLCanvasElement probeCanvas = createDomCanvasElement(
    width: sourceCanvas.width!.toInt(),
    height: sourceCanvas.height!.toInt(),
  );
  final DomCanvasRenderingContext2D ctx = probeCanvas.context2D;
  ctx.drawImage(sourceCanvas, 0, 0);
  final Uint8ClampedList data = ctx.getImageData(x, y, 1, 1).data;
  return <int>[data[0], data[1], data[2], data[3]];
}

List<int> _readCompositedPixel(List<DomHTMLCanvasElement> canvases, int x, int y) {
  final DomHTMLCanvasElement probeCanvas = createDomCanvasElement(
    width: canvases.first.width!.toInt(),
    height: canvases.first.height!.toInt(),
  );
  final DomCanvasRenderingContext2D ctx = probeCanvas.context2D;
  for (final canvas in canvases) {
    ctx.drawImage(canvas, 0, 0);
  }
  final Uint8ClampedList data = ctx.getImageData(x, y, 1, 1).data;
  return <int>[data[0], data[1], data[2], data[3]];
}

Future<List<int>> _readImagePixel(ui.Image image, int x, int y) async {
  final ByteData data = (await image.toByteData())!;
  final int offset = (y * image.width + x) * 4;
  return <int>[
    data.getUint8(offset),
    data.getUint8(offset + 1),
    data.getUint8(offset + 2),
    data.getUint8(offset + 3),
  ];
}

/// Matches an RGBA pixel whose channels are each within [tolerance] of
/// [expected], to allow for rounding differences between renderers.
Matcher _isPixelCloseTo(List<int> expected, {int tolerance = 3}) {
  return pairwiseCompare<int, int>(
    expected,
    (int e, int a) => (e - a).abs() <= tolerance,
    'within $tolerance of',
  );
}

Future<void> testMain() async {
  setUpUnitTests(withImplicitView: true, setUpTestViewDimensions: false);

  setUp(() {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    ui_web.platformViewRegistry.registerViewFactory(_platformViewType, (int viewId) {
      final DomElement element = createDomHTMLDivElement();
      element.style.backgroundColor = 'royalblue';
      element.style.width = '100%';
      element.style.height = '100%';
      return element;
    });
  });

  tearDown(() {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
    PlatformViewManager.instance.debugClear();
    renderer.debugClear();
  });

  group('filter layers in a scene split by a platform view', () {
    final filtersUnderDialog = <String, void Function(ui.SceneBuilder)>{
      'ColorFilter.mode with BlendMode.saturation': (ui.SceneBuilder sb) {
        sb.pushColorFilter(_saturationFilter);
      },
      'ColorFilter.matrix with an alpha bias': (ui.SceneBuilder sb) {
        sb.pushColorFilter(_alphaBiasFilter);
      },
      'ColorFilter pushed as an image filter': (ui.SceneBuilder sb) {
        sb.pushImageFilter(_saturationFilter);
      },
      'image filter composing a ColorFilter, with an offset': (ui.SceneBuilder sb) {
        sb.pushImageFilter(
          ui.ImageFilter.compose(
            outer: _saturationFilter,
            inner: ui.ImageFilter.blur(sigmaX: 1, sigmaY: 1),
          ),
          offset: const ui.Offset(4, 4),
        );
      },
    };

    filtersUnderDialog.forEach((String description, void Function(ui.SceneBuilder) pushFilter) {
      test(
        '$description under a dialog does not paint onto the canvas above the platform view',
        () async {
          await createPlatformView(1, _platformViewType);

          final sb = ui.SceneBuilder();
          sb.pushOffset(0, 0);
          pushFilter(sb);
          sb.addPicture(ui.Offset.zero, _rectPicture(_underDialogRect, _red));
          sb.pop();
          sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
          _addPlatformView(sb);
          sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
          sb.pop();

          final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
          expect(canvases, hasLength(2));

          if (_canReadBackCanvases) {
            expect(
              _readCanvasPixel(canvases[1], _underDialogX, _underDialogY),
              _transparent,
              reason: 'Nothing is painted above the platform view at this point.',
            );
            expect(
              _readCompositedPixel(canvases, _underDialogX, _underDialogY),
              _opaqueWhite,
              reason: 'The dialog panel covers the filtered content.',
            );
          }
        },
      );
    });

    test('color filter over the platform view does not paint onto the canvas below it', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      // Overlaps the platform view (so it gets a canvas below it) but not the
      // filtered overlay.
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 100, 100, 200), _white));
      _addPlatformView(sb);
      sb.pushColorFilter(_saturationFilter);
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _red));
      sb.pop();
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(
          _readCanvasPixel(canvases[0], _overlayX, _overlayY),
          _transparent,
          reason: 'Nothing is painted below the platform view at this point.',
        );
        expect(
          _readCanvasPixel(canvases[1], _overlayX, _overlayY),
          _isPixelCloseTo(_desaturatedRed),
        );
      }
    });

    test('color filter spanning both canvases filters the pictures on each canvas', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.pushColorFilter(_saturationFilter);
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 100, 100, 200), _red));
      _addPlatformView(sb);
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _red));
      sb.pop();
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(_readCanvasPixel(canvases[0], 10, 150), _isPixelCloseTo(_desaturatedRed));
        expect(
          _readCanvasPixel(canvases[1], _overlayX, _overlayY),
          _isPixelCloseTo(_desaturatedRed),
        );
      }
    });

    test('nested filters below the platform view apply to the canvas below it only', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.pushColorFilter(_saturationFilter);
      sb.pushImageFilter(
        const ui.ColorFilter.mode(ui.Color(0xFF0000FF), ui.BlendMode.srcIn),
        offset: const ui.Offset(8, 8),
      );
      // Painted at (308, 24, 64, 64) after the offset, beside the dialog.
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(300, 16, 64, 64), _red));
      sb.pop();
      sb.pop();
      sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
      _addPlatformView(sb);
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(_readCanvasPixel(canvases[0], 340, 56), _isPixelCloseTo(_desaturatedBlue));
        expect(
          _readCanvasPixel(canvases[1], 340, 56),
          _transparent,
          reason: 'Nothing is painted above the platform view at this point.',
        );
      }
    });

    test('color filter wrapping only a platform view paints nothing over it', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
      sb.pushColorFilter(_saturationFilter);
      _addPlatformView(sb);
      sb.pop();
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(_readCanvasPixel(canvases[0], 40, 140), _opaqueWhite);
        expect(_readCanvasPixel(canvases[1], 40, 140), _transparent);
      }
    });

    test('color filter wrapping only an off-screen picture renders without leaking', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
      sb.pushColorFilter(_saturationFilter);
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(2000, 2000, 64, 64), _red));
      sb.pop();
      _addPlatformView(sb);
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(_readCanvasPixel(canvases[0], _underDialogX, _underDialogY), _opaqueWhite);
        expect(_readCanvasPixel(canvases[1], _underDialogX, _underDialogY), _transparent);
      }
    });

    test('color filter whose picture is disposed after measuring paints nothing', () async {
      final ui.Picture filteredPicture = drawPicture((ui.Canvas canvas) {
        canvas.drawRect(const ui.Rect.fromLTWH(10, 10, 30, 30), ui.Paint()..color = _red);
      });
      final ui.Picture siblingPicture = _rectPicture(const ui.Rect.fromLTWH(60, 60, 20, 20), _red);

      final pictureLayer = PictureLayer(
        filteredPicture as EnginePicture,
        ui.Offset.zero,
        false,
        false,
      );
      final colorFilterLayer = ColorFilterEngineLayer(_saturationFilter)..add(pictureLayer);
      final rootLayer = RootLayer()
        ..add(colorFilterLayer)
        ..add(PictureLayer(siblingPicture as EnginePicture, ui.Offset.zero, false, false));
      final layerTree = LayerTree(rootLayer);

      final embedder = PlatformViewEmbedder(
        createDomHTMLDivElement(),
        _FakeRasterizer(EnginePlatformDispatcher.instance.implicitView!),
      )..frameSize = const BitmapSize(100, 100);
      addTearDown(embedder.dispose);
      final frame = Frame(embedder);

      layerTree.preroll(frame);
      layerTree.measure(frame, const BitmapSize(100, 100));
      embedder.optimizeComposition();

      // Dispose the picture between composition and painting, and drop its
      // canvas assignment so that painting it would throw.
      filteredPicture.dispose();
      embedder.debugContext.pictureToOptimizedCanvasMap!.remove(pictureLayer);
      expect(pictureLayer.needsPainting, isTrue);

      expect(() => layerTree.paint(frame), returnsNormally);

      final List<ui.Picture> recorded = embedder.debugContext.optimizedCanvasRecorders!
          .map((EnginePictureRecorder recorder) => recorder.endRecording())
          .toList();
      for (final picture in recorded) {
        addTearDown(picture.dispose);
      }
      expect(recorded, hasLength(1));

      final ui.Image image = await recorded.single.toImage(100, 100);
      addTearDown(image.dispose);
      expect(colorFilterLayer.paintBounds.contains(const ui.Offset(25, 25)), isTrue);
      expect(await _readImagePixel(image, 25, 25), _transparent);
      expect(await _readImagePixel(image, 70, 70), <int>[255, 0, 0, 255]);
    });

    test('color filter wrapping a childless backdrop filter still filters the backdrop', () async {
      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 0, 200, 200), _red));
      sb.pushColorFilter(const ui.ColorFilter.mode(ui.Color(0xFF0000FF), ui.BlendMode.srcIn));
      sb.pushClipRect(const ui.Rect.fromLTWH(0, 0, 100, 100));
      sb.pushBackdropFilter(const ui.ColorFilter.mode(ui.Color(0xFF00FF00), ui.BlendMode.srcOver));
      sb.pop();
      sb.pop();
      sb.pop();
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(1));

      if (_canReadBackCanvases) {
        expect(
          _readCanvasPixel(canvases[0], 50, 50),
          _opaqueBlue,
          reason:
              'Red means the backdrop filter was skipped; green means the '
              'color filter was dropped.',
        );
      }
    });

    test(
      'retained color filter layer does not leak when a later frame adds a platform view',
      () async {
        final sb1 = ui.SceneBuilder();
        sb1.pushOffset(0, 0);
        final ui.ColorFilterEngineLayer retained = sb1.pushColorFilter(_saturationFilter);
        addTearDown(retained.dispose);
        sb1.addPicture(ui.Offset.zero, _rectPicture(_underDialogRect, _red));
        sb1.pop();
        sb1.pop();

        final List<DomHTMLCanvasElement> frame1Canvases = await _renderAndQueryCanvases(sb1);
        expect(frame1Canvases, hasLength(1));
        if (_canReadBackCanvases) {
          expect(
            _readCanvasPixel(frame1Canvases[0], _underDialogX, _underDialogY),
            _isPixelCloseTo(_desaturatedRed),
          );
        }

        await createPlatformView(1, _platformViewType);

        final sb2 = ui.SceneBuilder();
        sb2.pushOffset(0, 0);
        sb2.addRetained(retained);
        sb2.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
        _addPlatformView(sb2);
        sb2.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
        sb2.pop();

        final List<DomHTMLCanvasElement> frame2Canvases = await _renderAndQueryCanvases(sb2);
        expect(frame2Canvases, hasLength(2));
        if (_canReadBackCanvases) {
          expect(
            _readCanvasPixel(frame2Canvases[1], _underDialogX, _underDialogY),
            _transparent,
            reason: 'Retained filter layer must not leak onto the new overlay canvas.',
          );
          expect(_readCompositedPixel(frame2Canvases, _underDialogX, _underDialogY), _opaqueWhite);
        }
      },
    );

    test(
      'color filter wrapping transform, opacity, and clip layers preserves overlay state',
      () async {
        await createPlatformView(1, _platformViewType);

        final sb = ui.SceneBuilder();
        sb.pushOffset(0, 0);
        sb.pushColorFilter(_saturationFilter);
        sb.pushTransform(Matrix4.translationValues(20, 10, 0).toFloat64());
        sb.pushClipRect(const ui.Rect.fromLTWH(0, 0, 250, 80));
        sb.pushOpacity(128);
        sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(180, 6, 64, 64), _red));
        sb.pop();
        sb.pop();
        sb.pop();
        sb.pop();
        sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
        _addPlatformView(sb);
        sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, const ui.Color(0xFF0000FF)));
        sb.pop();

        final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
        expect(canvases, hasLength(2));

        if (_canReadBackCanvases) {
          expect(
            _readCanvasPixel(canvases[1], _underDialogX, _underDialogY),
            _transparent,
            reason: 'Nothing is painted above the platform view at this point.',
          );
          expect(
            _readCanvasPixel(canvases[1], _overlayX, _overlayY),
            _opaqueBlue,
            reason: 'Overlay painted after the filter must not be clipped, shifted, or dimmed.',
          );
          expect(_readCompositedPixel(canvases, _underDialogX, _underDialogY), _opaqueWhite);
        }
      },
    );

    test('empty color filter and image filter layers paint nothing on either canvas', () async {
      await createPlatformView(1, _platformViewType);

      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.addPicture(ui.Offset.zero, _rectPicture(_dialogRect, _white));
      sb.pushColorFilter(_saturationFilter);
      sb.pop();
      sb.pushImageFilter(
        ui.ImageFilter.compose(
          outer: _saturationFilter,
          inner: ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5),
        ),
        offset: const ui.Offset(50, 50),
      );
      sb.pop();
      _addPlatformView(sb);
      sb.addPicture(ui.Offset.zero, _rectPicture(_overlayRect, _white));
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(2));

      if (_canReadBackCanvases) {
        expect(_readCanvasPixel(canvases[0], 50, 50), _opaqueWhite);
        expect(_readCanvasPixel(canvases[1], 50, 50), _transparent);
      }
    });

    test('image filter wrapping a childless backdrop filter still filters the backdrop', () async {
      final sb = ui.SceneBuilder();
      sb.pushOffset(0, 0);
      sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 0, 200, 200), _red));
      sb.pushImageFilter(const ui.ColorFilter.mode(ui.Color(0xFF0000FF), ui.BlendMode.srcIn));
      sb.pushClipRect(const ui.Rect.fromLTWH(0, 0, 100, 100));
      sb.pushBackdropFilter(const ui.ColorFilter.mode(ui.Color(0xFF00FF00), ui.BlendMode.srcOver));
      sb.pop();
      sb.pop();
      sb.pop();
      sb.pop();

      final List<DomHTMLCanvasElement> canvases = await _renderAndQueryCanvases(sb);
      expect(canvases, hasLength(1));

      if (_canReadBackCanvases) {
        expect(
          _readCanvasPixel(canvases[0], 50, 50),
          _opaqueBlue,
          reason:
              'Red means the backdrop filter was skipped; green means the '
              'image filter was dropped.',
        );
      }
    });
  });

  test('Scene.toImage applies a color filter to its pictures', () async {
    final sb = ui.SceneBuilder();
    sb.pushColorFilter(_saturationFilter);
    sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(10, 10, 50, 50), _red));
    sb.pop();
    final ui.Scene scene = sb.build();
    addTearDown(scene.dispose);

    final ui.Image image = await scene.toImage(100, 100);
    addTearDown(image.dispose);

    expect(await _readImagePixel(image, 35, 35), _isPixelCloseTo(_desaturatedRed));
    expect(await _readImagePixel(image, 80, 80), _transparent);
  });

  test('Scene.toImage applies an image filter wrapping a childless backdrop filter', () async {
    final sb = ui.SceneBuilder();
    sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 0, 100, 100), _red));
    sb.pushImageFilter(const ui.ColorFilter.mode(ui.Color(0xFF0000FF), ui.BlendMode.srcIn));
    sb.pushClipRect(const ui.Rect.fromLTWH(0, 0, 60, 60));
    sb.pushBackdropFilter(const ui.ColorFilter.mode(ui.Color(0xFF00FF00), ui.BlendMode.srcOver));
    sb.pop();
    sb.pop();
    sb.pop();
    final ui.Scene scene = sb.build();
    addTearDown(scene.dispose);

    final ui.Image image = await scene.toImage(100, 100);
    addTearDown(image.dispose);

    expect(await _readImagePixel(image, 30, 30), _opaqueBlue);
    expect(await _readImagePixel(image, 80, 80), <int>[255, 0, 0, 255]);
  });
}

class _FakeRasterizer extends ViewRasterizer {
  _FakeRasterizer(super.view);

  @override
  DisplayCanvasFactory<DisplayCanvas> get displayFactory => throw UnimplementedError();

  @override
  Future<void> prepareToDraw() {
    throw UnimplementedError();
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) {
    throw UnimplementedError();
  }
}
