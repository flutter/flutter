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
const ui.Color _blue = ui.Color(0xFF0000FF);
const ui.Color _white = ui.Color(0xFFFFFFFF);

const List<int> _transparent = <int>[0, 0, 0, 0];
const List<int> _opaqueRed = <int>[255, 0, 0, 255];
const List<int> _opaqueWhite = <int>[255, 255, 255, 255];
const List<int> _opaqueBlue = <int>[0, 0, 255, 255];

/// Turns transparent black into `[0, 0, 0, 51]` (flutter/flutter#197591).
const ui.ColorFilter _saturationFilter = ui.ColorFilter.mode(
  ui.Color(0x33000000),
  ui.BlendMode.saturation,
);

const List<int> _desaturatedRed = <int>[219, 15, 15, 255];
const List<int> _desaturatedBlue = <int>[6, 6, 210, 255];

const ui.Rect _overlayRect = ui.Rect.fromLTWH(180, 200, 32, 24);
const int _overlayX = 196;
const int _overlayY = 212;

const ui.Rect _underDialogRect = ui.Rect.fromLTWH(200, 16, 64, 64);
const int _underDialogX = 232;
const int _underDialogY = 48;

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
  sb.addPlatformView(1, offset: const ui.Offset(20, 120), width: 200, height: 120);
}

Future<List<DomHTMLCanvasElement>> _renderAndQueryCanvases(ui.SceneBuilder sb) async {
  await renderScene(sb.build());
  final DomElement sceneHost = EnginePlatformDispatcher.instance.implicitView!.dom.sceneHost;
  return sceneHost.querySelectorAll('flt-scene canvas').cast<DomHTMLCanvasElement>().toList();
}

List<int> _readCanvasPixel(DomHTMLCanvasElement sourceCanvas, int x, int y) =>
    _readCompositedPixel(<DomHTMLCanvasElement>[sourceCanvas], x, y);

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
        const ui.ColorFilter.mode(_blue, ui.BlendMode.srcIn),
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

    // Constructing a `ViewRasterizer` replaces the implicit view's scene
    // element, so this test relies on `renderer.debugClear()` in `tearDown` to
    // restore it for the tests that render after it.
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
    expect(await _readImagePixel(image, 70, 70), _opaqueRed);
  });

  test('color filter wrapping a childless backdrop filter still filters the backdrop', () async {
    final sb = ui.SceneBuilder();
    sb.pushOffset(0, 0);
    sb.addPicture(ui.Offset.zero, _rectPicture(const ui.Rect.fromLTWH(0, 0, 200, 200), _red));
    sb.pushColorFilter(const ui.ColorFilter.mode(_blue, ui.BlendMode.srcIn));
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
            'Red means the backdrop filter was skipped; green means the color filter was dropped.',
      );
    }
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
}

class _FakeRasterizer extends ViewRasterizer {
  _FakeRasterizer(super.view);

  @override
  DisplayCanvasFactory<DisplayCanvas> get displayFactory => throw UnimplementedError();

  @override
  Future<void> prepareToDraw() => throw UnimplementedError();

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) => throw UnimplementedError();
}
