// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import 'utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests(setUpTestViewDimensions: false);

  test('ui.Canvas is an EngineCanvas', () {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    expect(canvas, isA<EngineCanvas>());
    recorder.endRecording().dispose();
  });

  test('ui.Canvas rejects a recorder that is already recording', () async {
    const bounds = ui.Rect.fromLTRB(0, 0, 4, 4);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, bounds);
    canvas.drawRect(bounds, ui.Paint()..color = const ui.Color(0xFFFF0000));

    expect(
      () => ui.Canvas(recorder),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          '"recorder" must not already be associated with another Canvas.',
        ),
      ),
    );

    // The rejected call leaves the first canvas recording.
    expect(recorder.isRecording, isTrue);
    canvas.drawRect(bounds, ui.Paint()..color = const ui.Color(0xFF00FF00));
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(1, 1);
    final ByteData bytes = (await image.toByteData())!;
    expect(bytes.buffer.asUint8List(bytes.offsetInBytes, 4), <int>[0, 255, 0, 255]);
    image.dispose();
    picture.dispose();
  });

  test('drawAtlas with empty colors draws the same pixels as null colors', () async {
    const green = ui.Color(0xFF00FF00);
    final ui.Image atlas = await drawPicture((ui.Canvas canvas) {
      canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint()..color = green);
    }).toImage(4, 4);

    Future<Uint8List> drawAtlasPixels(List<ui.Color>? colors) async {
      final ui.Picture picture = drawPicture((ui.Canvas canvas) {
        canvas.drawAtlas(
          atlas,
          <ui.RSTransform>[ui.RSTransform(1, 0, 2, 2)],
          const <ui.Rect>[ui.Rect.fromLTRB(0, 0, 4, 4)],
          colors,
          null,
          null,
          ui.Paint(),
        );
      });
      final ui.Image image = await picture.toImage(8, 8);
      final ByteData bytes = (await image.toByteData())!;
      image.dispose();
      picture.dispose();
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    }

    final Uint8List withNullColors = await drawAtlasPixels(null);
    final Uint8List withEmptyColors = await drawAtlasPixels(<ui.Color>[]);
    atlas.dispose();

    // The sprite covers (2, 2)-(6, 6) and is opaque green; the corner is blank.
    int offsetOf(int x, int y) => (y * 8 + x) * 4;
    expect(withNullColors.sublist(offsetOf(3, 3), offsetOf(3, 3) + 4), <int>[0, 255, 0, 255]);
    expect(withNullColors.sublist(offsetOf(0, 0), offsetOf(0, 0) + 4), <int>[0, 0, 0, 0]);
    expect(withEmptyColors, withNullColors);
  });

  test('drawPicture retains the image sources of the drawn picture', () async {
    final ui.Image image = await _createImageWithSource();
    final ImageSource? source = (image as EngineImage).imageSource;
    expect(source, isNotNull);

    final ui.Picture inner = drawPicture((ui.Canvas canvas) {
      canvas.drawImage(image, ui.Offset.zero, ui.Paint());
    });
    final ui.Picture outer = drawPicture((ui.Canvas canvas) {
      canvas.drawPicture(inner);
    });

    final PictureImageTracker? tracker = (outer as EnginePicture).imageTracker;
    expect(tracker, isNotNull);
    expect(tracker!.isEmpty, isFalse);

    // Only the outer picture keeps the source alive now.
    image.dispose();
    inner.dispose();
    expect(source!.debugIsClosed, isFalse);

    outer.dispose();
    expect(source.debugIsClosed, isTrue);
  });

  test('a rejected call leaves the recording untouched', () async {
    final ui.Image image = await _createImageWithSource();
    final ImageSource source = (image as EngineImage).imageSource!;
    final shader = ui.ImageShader(image, ui.TileMode.clamp, ui.TileMode.clamp, _identity);
    final shaderPaint = ui.Paint()..shader = shader;
    const nanRect = ui.Rect.fromLTRB(double.nan, 0, 4, 4);
    final nanRSuperellipse = ui.RSuperellipse.fromLTRBR(
      double.nan,
      0,
      10,
      10,
      const ui.Radius.circular(2),
    );

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 8, 8));
    canvas.save();
    canvas.translate(1, 2);
    final Float64List transformBefore = canvas.getTransform();

    final rejectedCalls = <String, void Function()>{
      'transform': () => canvas.transform(Float64List(15)),
      'saveLayer': () => canvas.saveLayer(nanRect, shaderPaint),
      'clipRSuperellipse': () => canvas.clipRSuperellipse(nanRSuperellipse),
      'drawRSuperellipse': () => canvas.drawRSuperellipse(nanRSuperellipse, shaderPaint),
      'drawImage': () => canvas.drawImage(image, const ui.Offset(double.nan, 0), shaderPaint),
      'drawImageRect': () =>
          canvas.drawImageRect(image, const ui.Rect.fromLTRB(0, 0, 4, 4), nanRect, shaderPaint),
      'drawImageNine (NaN center)': () =>
          canvas.drawImageNine(image, nanRect, const ui.Rect.fromLTRB(0, 0, 4, 4), shaderPaint),
      'drawImageNine (NaN dst)': () =>
          canvas.drawImageNine(image, const ui.Rect.fromLTRB(1, 1, 3, 3), nanRect, shaderPaint),
      'drawAtlas': () => canvas.drawAtlas(
        image,
        <ui.RSTransform>[ui.RSTransform(1, 0, 0, 0)],
        const <ui.Rect>[ui.Rect.fromLTRB(0, 0, 4, 4), ui.Rect.fromLTRB(0, 0, 4, 4)],
        null,
        null,
        null,
        shaderPaint,
      ),
      'drawRawAtlas': () => canvas.drawRawAtlas(
        image,
        Float32List.fromList(<double>[1, 0, 0, 0]),
        Float32List.fromList(<double>[0, 0, 4, 4]),
        Int32List(2),
        ui.BlendMode.srcOver,
        null,
        shaderPaint,
      ),
      'drawPoints': () => canvas.drawPoints(ui.PointMode.points, const <ui.Offset>[
        ui.Offset(1, 1),
        ui.Offset(double.nan, 0),
      ], shaderPaint),
    };
    for (final MapEntry<String, void Function()>(key: String name, value: void Function() call)
        in rejectedCalls.entries) {
      expect(
        call,
        throwsA(anyOf(isA<ArgumentError>(), isA<AssertionError>())),
        reason: '$name was given invalid arguments and should be rejected upfront.',
      );
      expect(
        canvas.getSaveCount(),
        2,
        reason:
            'Validation runs before backend calls, so a rejected $name call must not alter the save stack.',
      );
      expect(
        canvas.getTransform(),
        transformBefore,
        reason:
            'Validation runs before backend calls, so a rejected $name call must not alter the transform.',
      );
    }
    canvas.restore();
    final ui.Picture picture = recorder.endRecording();

    // Nothing that was rejected may keep the image alive.
    expect((picture as EnginePicture).imageTracker, isNull);
    shader.dispose();
    image.dispose();
    expect(source.debugIsClosed, isTrue);
    picture.dispose();
  });

  group('the picture retains the image of a paint shader drawn with', () {
    late ui.Image drawnImage;

    setUpAll(() async {
      drawnImage = await drawPicture((ui.Canvas canvas) {
        canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint());
      }).toImage(4, 4);
    });

    tearDownAll(() {
      drawnImage.dispose();
    });

    const rect = ui.Rect.fromLTRB(0, 0, 4, 4);
    final cases = <String, void Function(ui.Canvas canvas, ui.Paint paint)>{
      'drawLine': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawLine(ui.Offset.zero, const ui.Offset(4, 4), paint),
      'drawPaint': (ui.Canvas canvas, ui.Paint paint) => canvas.drawPaint(paint),
      'drawRRect': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawRRect(ui.RRect.fromRectXY(rect, 1, 1), paint),
      'drawRSuperellipse': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawRSuperellipse(ui.RSuperellipse.fromRectXY(rect, 1, 1), paint),
      'drawDRRect': (ui.Canvas canvas, ui.Paint paint) => canvas.drawDRRect(
        ui.RRect.fromRectXY(rect, 1, 1),
        ui.RRect.fromRectXY(rect.deflate(1), 1, 1),
        paint,
      ),
      'drawOval': (ui.Canvas canvas, ui.Paint paint) => canvas.drawOval(rect, paint),
      'drawCircle': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawCircle(const ui.Offset(2, 2), 2, paint),
      'drawArc': (ui.Canvas canvas, ui.Paint paint) => canvas.drawArc(rect, 0, 1, true, paint),
      'drawPath': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawPath(ui.Path()..addRect(rect), paint),
      'drawPoints': (ui.Canvas canvas, ui.Paint paint) => canvas.drawPoints(
        ui.PointMode.lines,
        const <ui.Offset>[ui.Offset.zero, ui.Offset(4, 4)],
        paint,
      ),
      'drawRawPoints': (ui.Canvas canvas, ui.Paint paint) => canvas.drawRawPoints(
        ui.PointMode.polygon,
        Float32List.fromList(<double>[0, 0, 4, 4]),
        paint,
      ),
      'drawVertices': (ui.Canvas canvas, ui.Paint paint) {
        final vertices = ui.Vertices(ui.VertexMode.triangles, const <ui.Offset>[
          ui.Offset.zero,
          ui.Offset(4, 0),
          ui.Offset(0, 4),
        ]);
        canvas.drawVertices(vertices, ui.BlendMode.srcOver, paint);
        vertices.dispose();
      },
      'saveLayer without bounds': (ui.Canvas canvas, ui.Paint paint) => canvas
        ..saveLayer(null, paint)
        ..restore(),
      'saveLayerWithFilter': (ui.Canvas canvas, ui.Paint paint) => (canvas as LayerCanvas)
        ..saveLayerWithFilter(rect, paint, ui.ImageFilter.blur(sigmaX: 1, sigmaY: 1))
        ..restore(),
      'drawImage': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawImage(drawnImage, ui.Offset.zero, paint),
      'drawImageRect': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawImageRect(drawnImage, rect, rect, paint),
      'drawImageNine': (ui.Canvas canvas, ui.Paint paint) =>
          canvas.drawImageNine(drawnImage, rect.deflate(1), rect, paint),
      'drawAtlas': (ui.Canvas canvas, ui.Paint paint) => canvas.drawAtlas(
        drawnImage,
        <ui.RSTransform>[ui.RSTransform(1, 0, 0, 0)],
        const <ui.Rect>[rect],
        null,
        null,
        null,
        paint,
      ),
      'drawRawAtlas': (ui.Canvas canvas, ui.Paint paint) => canvas.drawRawAtlas(
        drawnImage,
        Float32List.fromList(<double>[1, 0, 0, 0]),
        Float32List.fromList(<double>[0, 0, 4, 4]),
        null,
        null,
        null,
        paint,
      ),
    };
    for (final MapEntry<String, void Function(ui.Canvas, ui.Paint)>(
          key: String name,
          value: void Function(ui.Canvas, ui.Paint) draw,
        )
        in cases.entries) {
      test(name, () async {
        // Only the shader's image has a source, so only the paint can retain it.
        expect((drawnImage as EngineImage).imageSource, isNull);
        final ui.Image shaderImage = await _createImageWithSource();
        final ImageSource source = (shaderImage as EngineImage).imageSource!;
        final shader = ui.ImageShader(shaderImage, ui.TileMode.clamp, ui.TileMode.clamp, _identity);

        final ui.Picture picture = drawPicture((ui.Canvas canvas) {
          draw(canvas, ui.Paint()..shader = shader);
        });
        shader.dispose();
        shaderImage.dispose();
        expect(source.debugIsClosed, isFalse);

        picture.dispose();
        expect(source.debugIsClosed, isTrue);
      });
    }
  });

  test('empty points and atlases draw nothing and leave the canvas usable', () async {
    const green = ui.Color(0xFF00FF00);
    final ui.Image atlas = await drawPicture((ui.Canvas canvas) {
      canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint()..color = green);
    }).toImage(4, 4);

    final ui.Picture picture = drawPicture((ui.Canvas canvas) {
      final paint = ui.Paint()
        ..color = const ui.Color(0xFFFF0000)
        ..strokeWidth = 4;
      for (final ui.PointMode mode in ui.PointMode.values) {
        canvas.drawPoints(mode, const <ui.Offset>[], paint);
        canvas.drawRawPoints(mode, Float32List(0), paint);
      }
      canvas.drawAtlas(
        atlas,
        const <ui.RSTransform>[],
        const <ui.Rect>[],
        const <ui.Color>[],
        null,
        null,
        paint,
      );
      canvas.drawRawAtlas(
        atlas,
        Float32List(0),
        Float32List(0),
        Int32List(0),
        ui.BlendMode.srcOver,
        null,
        paint,
      );
      expect(canvas.getSaveCount(), 1);
      canvas.drawRect(const ui.Rect.fromLTRB(4, 4, 8, 8), ui.Paint()..color = green);
    });
    final ui.Image image = await picture.toImage(8, 8);
    final ByteData bytes = (await image.toByteData())!;
    image.dispose();
    picture.dispose();
    atlas.dispose();

    expect(_pixelAt(bytes, 8, 0, 0), 0x00000000);
    expect(_pixelAt(bytes, 8, 2, 2), 0x00000000);
    expect(_pixelAt(bytes, 8, 6, 6), 0x00FF00FF);
  });

  test('empty points and atlases do not retain image sources', () async {
    final ui.Image image = await _createImageWithSource();
    final ImageSource source = (image as EngineImage).imageSource!;
    final shader = ui.ImageShader(image, ui.TileMode.clamp, ui.TileMode.clamp, _identity);
    final shaderPaint = ui.Paint()..shader = shader;

    final emptyCalls = <String, void Function(ui.Canvas)>{
      'drawPoints': (ui.Canvas canvas) =>
          canvas.drawPoints(ui.PointMode.points, const <ui.Offset>[], shaderPaint),
      'drawRawPoints': (ui.Canvas canvas) =>
          canvas.drawRawPoints(ui.PointMode.points, Float32List(0), shaderPaint),
      'drawAtlas': (ui.Canvas canvas) => canvas.drawAtlas(
        image,
        const <ui.RSTransform>[],
        const <ui.Rect>[],
        const <ui.Color>[],
        null,
        null,
        shaderPaint,
      ),
      'drawRawAtlas': (ui.Canvas canvas) => canvas.drawRawAtlas(
        image,
        Float32List(0),
        Float32List(0),
        Int32List(0),
        ui.BlendMode.srcOver,
        null,
        shaderPaint,
      ),
    };

    final pictures = <ui.Picture>[];
    for (final MapEntry<String, void Function(ui.Canvas)>(
          key: String name,
          value: void Function(ui.Canvas) call,
        )
        in emptyCalls.entries) {
      final ui.Picture picture = drawPicture(call);
      expect((picture as EnginePicture).imageTracker, isNull, reason: name);
      pictures.add(picture);
    }

    shader.dispose();
    image.dispose();
    expect(source.debugIsClosed, isTrue);
    for (final picture in pictures) {
      picture.dispose();
    }
  });

  test('calls that fail unwrapping or in the backend do not retain image sources', () async {
    final ui.Image sourceDonor = await _createImageWithSource();
    final ImageSource foreignSource = (sourceDonor as EngineImage).imageSource!;
    final foreignImage = EngineImage(ForeignBackendImage(), 4, 4, imageSource: foreignSource);
    sourceDonor.dispose();
    expect(foreignSource.debugIsClosed, isFalse);

    final ui.Image shaderImage = await _createImageWithSource();
    final ImageSource shaderSource = (shaderImage as EngineImage).imageSource!;
    final shader = ui.ImageShader(shaderImage, ui.TileMode.clamp, ui.TileMode.clamp, _identity);
    final shaderPaint = ui.Paint()..shader = shader;

    final ui.Image pictureImage = await _createImageWithSource();
    final ImageSource pictureSource = (pictureImage as EngineImage).imageSource!;
    final foreignPictureTracker = PictureImageTracker()..recordImage(pictureImage);
    pictureImage.dispose();
    expect(pictureSource.debugIsClosed, isFalse);
    final foreignPicture = EnginePicture(ForeignBackendPicture(), foreignPictureTracker);

    const rect = ui.Rect.fromLTRB(0, 0, 4, 4);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 8, 8));

    final failingCalls = <String, void Function()>{
      'drawImage': () => canvas.drawImage(foreignImage, ui.Offset.zero, shaderPaint),
      'drawImageRect': () => canvas.drawImageRect(foreignImage, rect, rect, shaderPaint),
      'drawImageNine': () => canvas.drawImageNine(foreignImage, rect.deflate(1), rect, shaderPaint),
      'drawAtlas': () => canvas.drawAtlas(
        foreignImage,
        <ui.RSTransform>[ui.RSTransform(1, 0, 0, 0)],
        const <ui.Rect>[rect],
        null,
        null,
        null,
        shaderPaint,
      ),
      'drawRawAtlas': () => canvas.drawRawAtlas(
        foreignImage,
        Float32List.fromList(<double>[1, 0, 0, 0]),
        Float32List.fromList(<double>[0, 0, 4, 4]),
        null,
        null,
        null,
        shaderPaint,
      ),
      'saveLayerWithFilter (unwrap throws)': () =>
          (canvas as LayerCanvas).saveLayerWithFilter(rect, shaderPaint, _ThrowingImageFilter()),
      'saveLayerWithFilter (backend throws)': () =>
          (canvas as LayerCanvas).saveLayerWithFilter(rect, shaderPaint, ForeignImageFilter()),
      'drawPath': () => canvas.drawPath(ForeignPath(), shaderPaint),
      'drawVertices': () =>
          canvas.drawVertices(ForeignVertices(), ui.BlendMode.srcOver, shaderPaint),
      'drawPicture': () => canvas.drawPicture(foreignPicture),
    };

    for (final MapEntry<String, void Function()>(key: String name, value: void Function() call)
        in failingCalls.entries) {
      expect(
        call,
        throwsA(anyOf(isA<ArgumentError>(), isA<StateError>(), isA<TypeError>())),
        reason: name,
      );
    }

    final superellipseTracker = PictureImageTracker();
    final throwingCanvas = EngineCanvas(ThrowingBackendCanvas(), tracker: superellipseTracker);
    expect(
      () => throwingCanvas.drawRSuperellipse(ui.RSuperellipse.fromRectXY(rect, 1, 1), shaderPaint),
      throwsStateError,
    );
    expect(superellipseTracker.isEmpty, isTrue);

    final ui.Picture picture = recorder.endRecording();
    expect((picture as EnginePicture).imageTracker, isNull);

    foreignImage.dispose();
    expect(foreignSource.debugIsClosed, isTrue);

    shader.dispose();
    shaderImage.dispose();
    expect(shaderSource.debugIsClosed, isTrue);

    foreignPicture.dispose();
    expect(pictureSource.debugIsClosed, isTrue);

    picture.dispose();
  });

  Future<Uint8List> clipAndFill({
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
    double? rotation,
  }) async {
    final ui.Picture picture = drawPicture((ui.Canvas canvas) {
      if (rotation != null) {
        canvas.translate(20, 20);
        canvas.rotate(rotation);
        canvas.clipRect(
          const ui.Rect.fromLTRB(-12, -12, 12, 12),
          clipOp: clipOp,
          doAntiAlias: doAntiAlias,
        );
      } else {
        canvas.clipRect(
          const ui.Rect.fromLTRB(5.5, 5.5, 34.5, 34.5),
          clipOp: clipOp,
          doAntiAlias: doAntiAlias,
        );
      }
      canvas.drawColor(const ui.Color(0xFFFF0000), ui.BlendMode.srcOver);
    });
    try {
      final ui.Image image = await picture.toImage(40, 40);
      try {
        final ByteData data = (await image.toByteData())!;
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  int alphaAt(Uint8List bytes, int x, int y) => bytes[(y * 40 + x) * 4 + 3];
  bool hasFractionalAlpha(Uint8List bytes) {
    for (var i = 3; i < bytes.length; i += 4) {
      if (bytes[i] != 0 && bytes[i] != 255) {
        return true;
      }
    }
    return false;
  }

  test('clipRect honors doAntiAlias', () async {
    final Matcher fractionalAlpha = allOf(greaterThan(0), lessThan(255));

    final Uint8List intersectAA = await clipAndFill();
    expect(alphaAt(intersectAA, 20, 5), fractionalAlpha);
    expect(alphaAt(intersectAA, 20, 20), 255);
    expect(alphaAt(intersectAA, 0, 0), 0);

    final Uint8List intersectAliased = await clipAndFill(doAntiAlias: false);
    expect(hasFractionalAlpha(intersectAliased), isFalse);
    expect(alphaAt(intersectAliased, 20, 20), 255);
    expect(alphaAt(intersectAliased, 0, 0), 0);

    final Uint8List differenceAA = await clipAndFill(clipOp: ui.ClipOp.difference);
    expect(alphaAt(differenceAA, 20, 5), fractionalAlpha);
    expect(alphaAt(differenceAA, 20, 20), 0);
    expect(alphaAt(differenceAA, 0, 0), 255);

    final Uint8List differenceAliased = await clipAndFill(
      clipOp: ui.ClipOp.difference,
      doAntiAlias: false,
    );
    expect(alphaAt(differenceAliased, 20, 20), 0);
    expect(alphaAt(differenceAliased, 0, 0), 255);
    // Impeller always renders difference clips with MSAA, even when aliased.
    if (!isWimp) {
      expect(hasFractionalAlpha(differenceAliased), isFalse);
    }
  });

  // Impeller always renders non-axis-aligned clips with MSAA.
  test('clipRect honors doAntiAlias on rotated bounds', () async {
    final Uint8List rotatedAA = await clipAndFill(rotation: math.pi / 6);
    expect(hasFractionalAlpha(rotatedAA), isTrue);
    expect(alphaAt(rotatedAA, 20, 20), 255);
    expect(alphaAt(rotatedAA, 0, 0), 0);

    final Uint8List rotatedAliased = await clipAndFill(rotation: math.pi / 6, doAntiAlias: false);
    expect(hasFractionalAlpha(rotatedAliased), isFalse);
    expect(alphaAt(rotatedAliased, 20, 20), 255);
    expect(alphaAt(rotatedAliased, 0, 0), 0);
  }, skip: isWimp);

  test('saveLayerWithFilter honors blur backdrop tileMode', () async {
    Future<List<int>> blurredLeftEdge(ui.TileMode? tileMode) async {
      final ui.Picture picture = drawPicture((ui.Canvas canvas) {
        canvas.drawRect(
          const ui.Rect.fromLTRB(0, 0, 80, 80),
          ui.Paint()..color = const ui.Color(0xFF00FF00),
        );
        final redPaint = ui.Paint()..color = const ui.Color(0xFFFF0000);
        canvas.drawRect(const ui.Rect.fromLTRB(64, 0, 80, 80), redPaint);
        canvas.drawRect(const ui.Rect.fromLTRB(0, 64, 80, 80), redPaint);
        final bluePaint = ui.Paint()..color = const ui.Color(0xFF0000FF);
        canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 16, 80), bluePaint);
        canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 80, 16), bluePaint);
        (canvas as LayerCanvas).saveLayerWithFilter(
          const ui.Rect.fromLTRB(0, 0, 80, 80),
          ui.Paint()..blendMode = ui.BlendMode.src,
          ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12, tileMode: tileMode),
        );
        canvas.restore();
      });
      try {
        final ui.Image image = await picture.toImage(80, 80);
        try {
          final ByteData data = (await image.toByteData())!;
          const int offset = (40 * 80) * 4;
          return List<int>.generate(4, (int i) => data.getUint8(offset + i));
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    }

    final List<int> decal = await blurredLeftEdge(ui.TileMode.decal);
    expect(decal[3], lessThan(210), reason: 'decal samples transparent black past the edge');

    final List<int> clamp = await blurredLeftEdge(ui.TileMode.clamp);
    expect(clamp[3], 255, reason: 'clamp samples the opaque edge');
    expect(clamp[0], lessThan(20), reason: 'clamp repeats the blue edge, not the red one');
    expect(clamp[2], greaterThan(clamp[0]), reason: 'clamp repeats the blue edge');

    final List<int> repeated = await blurredLeftEdge(ui.TileMode.repeated);
    expect(repeated[3], 255, reason: 'repeated samples the opaque opposite edge');
    expect(repeated[0], greaterThan(40), reason: 'repeated wraps around to the red right edge');

    final List<int> mirror = await blurredLeftEdge(ui.TileMode.mirror);
    expect(mirror[3], 255, reason: 'mirror samples the opaque edge');
    expect(mirror[2], greaterThan(mirror[0]), reason: 'mirror reflects the blue edge');

    final List<int> defaultMode = await blurredLeftEdge(null);
    for (var i = 0; i < 4; i++) {
      expect(defaultMode[i], closeTo(mirror[i], 1), reason: 'backdrop blurs default to mirror');
    }
  });

  test('drawImageNine rounds fractional center coordinates to nearest integer', () async {
    final ui.Image sourceImage = await _createConcentricRingsImage();

    Future<ByteData> renderNineSlice(ui.Rect center) async {
      final ui.Picture picture = drawPicture((ui.Canvas canvas) {
        canvas.drawImageNine(
          sourceImage,
          center,
          const ui.Rect.fromLTRB(0, 0, 16, 16),
          ui.Paint()
            ..filterQuality = ui.FilterQuality.none
            ..isAntiAlias = false,
        );
      });
      final ui.Image image = await picture.toImage(16, 16);
      final ByteData bytes = (await image.toByteData())!;
      image.dispose();
      picture.dispose();
      return bytes;
    }

    try {
      // (1.6, 1.6, 6.4, 6.4) rounds to (2, 2, 6, 6): 2px fixed border on all sides
      // (red + green) and the 4x4 inner region (blue ring + yellow core) stretched 3x.
      final ByteData rounded2266 = await renderNineSlice(
        const ui.Rect.fromLTRB(1.6, 1.6, 6.4, 6.4),
      );
      final ByteData expected2266 = await renderNineSlice(const ui.Rect.fromLTRB(2, 2, 6, 6));

      expect(_pixelAt(rounded2266, 16, 0, 0), _redRgba);
      expect(_pixelAt(rounded2266, 16, 1, 8), _greenRgba);
      expect(_pixelAt(rounded2266, 16, 2, 8), _blueRgba);
      expect(_pixelAt(rounded2266, 16, 13, 8), _blueRgba);
      expect(_pixelAt(rounded2266, 16, 8, 8), _yellowRgba);
      expect(Uint8List.sublistView(rounded2266), Uint8List.sublistView(expected2266));

      // Halfway values (.5) round away from zero: (1.5, 1.5, 6.5, 6.5) -> (2, 2, 7, 7).
      final ByteData roundedHalf = await renderNineSlice(
        const ui.Rect.fromLTRB(1.5, 1.5, 6.5, 6.5),
      );
      final ByteData expected2277 = await renderNineSlice(const ui.Rect.fromLTRB(2, 2, 7, 7));

      expect(_pixelAt(roundedHalf, 16, 2, 8), _blueRgba);
      expect(_pixelAt(roundedHalf, 16, 13, 8), _greenRgba);
      expect(Uint8List.sublistView(roundedHalf), Uint8List.sublistView(expected2277));
    } finally {
      sourceImage.dispose();
    }
  });

  test('drawImageNine forwards rounded and saturated Int32List center rects to backend', () {
    final backend = _RecordingDrawImageNineCanvas();
    final canvas = EngineCanvas(backend);
    final image = EngineImage(ForeignBackendImage(), 8, 8);
    const dst = ui.Rect.fromLTRB(0, 0, 16, 16);
    final paint = ui.Paint();

    final cases = <({ui.Rect input, List<int> expected})>[
      (input: const ui.Rect.fromLTRB(1.4, 1.5, 2.5, 3.6), expected: const <int>[1, 2, 3, 4]),
      (input: const ui.Rect.fromLTRB(-1.5, -0.5, -0.4, -1.4), expected: const <int>[-2, -1, 0, -1]),
      (input: ui.Rect.zero, expected: const <int>[0, 0, 0, 0]),
      (input: const ui.Rect.fromLTRB(-0.0, -0.0, -0.0, -0.0), expected: const <int>[0, 0, 0, 0]),
      (input: const ui.Rect.fromLTRB(3.6, 3.6, 4.4, 4.4), expected: const <int>[4, 4, 4, 4]),
      (input: const ui.Rect.fromLTRB(6.4, 5.6, 1.6, 2.4), expected: const <int>[6, 6, 2, 2]),
      (
        input: const ui.Rect.fromLTRB(-2147483648.0, -2147483647.4, 2147483646.4, 2147483647.0),
        expected: const <int>[-2147483648, -2147483647, 2147483646, 2147483647],
      ),
      (
        input: const ui.Rect.fromLTRB(-2147483648.6, -2147483647.5, 2147483646.5, 2147483647.6),
        expected: const <int>[-2147483648, -2147483648, 2147483647, 2147483647],
      ),
      (
        input: const ui.Rect.fromLTRB(double.negativeInfinity, -1e20, double.infinity, 1e20),
        expected: const <int>[-2147483648, -2147483648, 2147483647, 2147483647],
      ),
    ];

    try {
      for (final (:ui.Rect input, :List<int> expected) in cases) {
        canvas.drawImageNine(image, input, dst, paint);
        expect(backend.recordedCenters.last, orderedEquals(expected), reason: '$input');
      }
      // Every previously forwarded buffer retains its own values (no shared scratch aliasing).
      expect(backend.recordedCenters, hasLength(cases.length));
      for (var i = 0; i < cases.length; i++) {
        expect(
          backend.recordedCenters[i],
          orderedEquals(cases[i].expected),
          reason: 'call $i (${cases[i].input}) was overwritten by a later call',
        );
      }
    } finally {
      image.dispose();
    }
  });
}

const int _redRgba = 0xFF0000FF;
const int _greenRgba = 0x00FF00FF;
const int _blueRgba = 0x0000FFFF;
const int _yellowRgba = 0xFFFF00FF;

int _pixelAt(ByteData bytes, int width, int x, int y) => bytes.getUint32((y * width + x) * 4);

/// Creates an 8x8 image with distinct 1px concentric rings:
/// ring 0 (outer border) red, ring 1 green, ring 2 blue, and 2x2 core yellow.
Future<ui.Image> _createConcentricRingsImage() async {
  final ui.Picture sourcePicture = drawPicture((ui.Canvas canvas) {
    final paint = ui.Paint()..isAntiAlias = false;
    canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 8, 8), paint..color = const ui.Color(0xFFFF0000));
    canvas.drawRect(const ui.Rect.fromLTRB(1, 1, 7, 7), paint..color = const ui.Color(0xFF00FF00));
    canvas.drawRect(const ui.Rect.fromLTRB(2, 2, 6, 6), paint..color = const ui.Color(0xFF0000FF));
    canvas.drawRect(const ui.Rect.fromLTRB(3, 3, 5, 5), paint..color = const ui.Color(0xFFFFFF00));
  });
  final ui.Image sourceImage = await sourcePicture.toImage(8, 8);
  sourcePicture.dispose();
  return sourceImage;
}

class _RecordingDrawImageNineCanvas implements BackendCanvas {
  final List<Int32List> recordedCenters = <Int32List>[];

  @override
  void drawImageNine(
    BackendImage image,
    Int32List center,
    ui.Rect dst,
    BackendPaint paint,
    ui.FilterQuality filterQuality,
  ) {
    recordedCenters.add(center);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingImageFilter extends EngineImageFilter {
  @override
  BackendImageFilter getBackendFilter({required ui.TileMode defaultBlurTileMode}) {
    throw StateError('filter failed');
  }
}

final Float64List _identity = Float64List.fromList(<double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
]);

/// Creates an image backed by an [ImageSource], which pictures retain.
Future<ui.Image> _createImageWithSource() async {
  final ui.Image image = renderer.createImageFromImageBitmap(
    await createImageBitmap(createBlankDomImageData(4, 4)),
  );
  expect((image as EngineImage).imageSource, isNotNull);
  return image;
}
