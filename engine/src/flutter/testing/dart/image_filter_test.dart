// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:test/test.dart';

import 'goldens.dart';
import 'impeller_enabled.dart';

const Color red = Color(0xFFAA0000);
const Color green = Color(0xFF00AA00);

const int greenCenterBlurred = 0x29001B00;
const int greenSideBlurred = 0x19001000;
const int greenCornerBlurred = 0x0F000A00;

const int greenCenterScaled = 0xFF00AA00;
const int greenSideScaled = 0x80005500;
const int greenCornerScaled = 0x40002B00;

const List<double> grayscaleColorMatrix = <double>[
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
];

const List<double> constValueColorMatrix = <double>[
  0,
  0,
  0,
  0,
  2,
  0,
  0,
  0,
  0,
  2,
  0,
  0,
  0,
  0,
  2,
  0,
  0,
  0,
  0,
  255,
];

const List<double> halvesBrightnessColorMatrix = <double>[
  0.5,
  0,
  0,
  0,
  0,
  0,
  0.5,
  0,
  0,
  0,
  0,
  0,
  0.5,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
];

void main() async {
  Future<Uint32List> getBytesForPaint(Paint paint, {int width = 3, int height = 3}) async {
    final recorder = PictureRecorder();
    final recorderCanvas = Canvas(recorder);
    recorderCanvas.drawRect(const Rect.fromLTRB(1.0, 1.0, 2.0, 2.0), paint);
    final Picture picture = recorder.endRecording();
    final Image image = await picture.toImage(width, height);
    final ByteData bytes = (await image.toByteData())!;

    expect(bytes.lengthInBytes, equals(width * height * 4));
    return bytes.buffer.asUint32List();
  }

  Future<Uint32List> getBytesForColorPaint(Paint paint, {int width = 1, int height = 1}) async {
    final recorder = PictureRecorder();
    final recorderCanvas = Canvas(recorder);
    recorderCanvas.drawPaint(paint);
    final Picture picture = recorder.endRecording();
    final Image image = await picture.toImage(width, height);
    final ByteData bytes = (await image.toByteData())!;

    expect(bytes.lengthInBytes, width * height * 4);
    return bytes.buffer.asUint32List();
  }

  ImageFilter makeBlur(double sigmaX, double sigmaY, [TileMode? tileMode]) =>
      ImageFilter.blur(sigmaX: sigmaX, sigmaY: sigmaY, tileMode: tileMode);

  ImageFilter makeDilate(double radiusX, double radiusY) =>
      ImageFilter.dilate(radiusX: radiusX, radiusY: radiusY);

  ImageFilter makeErode(double radiusX, double radiusY) =>
      ImageFilter.erode(radiusX: radiusX, radiusY: radiusY);

  ImageFilter makeScale(
    double scX,
    double scY, [
    double trX = 0.0,
    double trY = 0.0,
    FilterQuality quality = FilterQuality.low,
  ]) {
    trX *= 1.0 - scX;
    trY *= 1.0 - scY;
    return ImageFilter.matrix(
      Float64List.fromList(<double>[
        scX,
        0.0,
        0.0,
        0.0,
        0.0,
        scY,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        trX,
        trY,
        0.0,
        1.0,
      ]),
      filterQuality: quality,
    );
  }

  List<ColorFilter> colorFilters() {
    // Create new color filter instances on each invocation.
    return <ColorFilter>[
      ColorFilter.mode(green, BlendMode.color), // ignore: prefer_const_constructors
      ColorFilter.mode(red, BlendMode.color), // ignore: prefer_const_constructors
      ColorFilter.mode(red, BlendMode.screen), // ignore: prefer_const_constructors
      ColorFilter.matrix(grayscaleColorMatrix), // ignore: prefer_const_constructors
      ColorFilter.linearToSrgbGamma(), // ignore: prefer_const_constructors
      ColorFilter.srgbToLinearGamma(), // ignore: prefer_const_constructors
    ];
  }

  List<ImageFilter> makeList() {
    return <ImageFilter>[
      makeBlur(10.0, 10.0),
      makeBlur(10.0, 10.0, TileMode.decal),
      makeBlur(10.0, 10.0, TileMode.clamp),
      makeBlur(10.0, 10.0, TileMode.mirror),
      makeBlur(10.0, 10.0, TileMode.repeated),
      makeBlur(10.0, 20.0),
      makeBlur(20.0, 20.0),
      makeDilate(10.0, 20.0),
      makeDilate(20.0, 20.0),
      makeDilate(20.0, 10.0),
      makeErode(10.0, 20.0),
      makeErode(20.0, 20.0),
      makeErode(20.0, 10.0),
      makeScale(10.0, 10.0),
      makeScale(10.0, 20.0),
      makeScale(20.0, 10.0),
      makeScale(10.0, 10.0, 1.0, 1.0),
      makeScale(10.0, 10.0, 0.0, 0.0, FilterQuality.medium),
      makeScale(10.0, 10.0, 0.0, 0.0, FilterQuality.high),
      makeScale(10.0, 10.0, 0.0, 0.0, FilterQuality.none),
      ...colorFilters(),
    ];
  }

  void checkEquality(List<ImageFilter> a, List<ImageFilter> b) {
    for (var i = 0; i < a.length; i++) {
      for (var j = 0; j < a.length; j++) {
        if (i == j) {
          expect(a[i], equals(b[j]));
          expect(a[i].hashCode, equals(b[j].hashCode));
          expect(a[i].toString(), equals(b[j].toString()));
        } else {
          expect(a[i], isNot(b[j]));
          // No expectations on hashCode if objects are not equal
          expect(a[i].toString(), isNot(b[j].toString()));
        }
      }
    }
  }

  List<ImageFilter> composed(List<ImageFilter> a, List<ImageFilter> b) {
    return <ImageFilter>[
      for (final ImageFilter x in a)
        for (final ImageFilter y in b) ImageFilter.compose(outer: x, inner: y),
    ];
  }

  test('ImageFilter - equals', () async {
    final List<ImageFilter> A = makeList();
    final List<ImageFilter> B = makeList();
    checkEquality(A, A);
    checkEquality(A, B);
    checkEquality(B, B);
    checkEquality(composed(A, A), composed(A, A));
    checkEquality(composed(A, B), composed(B, A));
    checkEquality(composed(B, B), composed(B, B));
  });

  void checkBytes(Uint32List bytes, int center, int side, int corner) {
    expect(bytes[0], equals(corner));
    expect(bytes[1], equals(side));
    expect(bytes[2], equals(corner));

    expect(bytes[3], equals(side));
    expect(bytes[4], equals(center));
    expect(bytes[5], equals(side));

    expect(bytes[6], equals(corner));
    expect(bytes[7], equals(side));
    expect(bytes[8], equals(corner));
  }

  test('ImageFilter - blur', () async {
    if (impellerEnabled) {
      print('Disabled - see https://github.com/flutter/flutter/issues/135712');
      return;
    }
    final paint = Paint()
      ..color = green
      ..imageFilter = makeBlur(1.0, 1.0, TileMode.decal);

    final Uint32List bytes = await getBytesForPaint(paint);
    checkBytes(bytes, greenCenterBlurred, greenSideBlurred, greenCornerBlurred);
  });

  test('ImageFilter - blur toString', () async {
    ImageFilter filter = makeBlur(1.9, 2.1);
    expect(filter.toString(), 'ImageFilter.blur(1.9, 2.1, unspecified)');

    filter = makeBlur(1.9, 2.1, TileMode.decal);
    expect(filter.toString(), 'ImageFilter.blur(1.9, 2.1, decal)');

    filter = makeBlur(1.9, 2.1, TileMode.clamp);
    expect(filter.toString(), 'ImageFilter.blur(1.9, 2.1, clamp)');

    filter = makeBlur(1.9, 2.1, TileMode.mirror);
    expect(filter.toString(), 'ImageFilter.blur(1.9, 2.1, mirror)');

    filter = makeBlur(1.9, 2.1, TileMode.repeated);
    expect(filter.toString(), 'ImageFilter.blur(1.9, 2.1, repeated)');
  });

  group('The strength of a blur', () {
    // A picture of 10x10 squares, each with a size of [squareSize] pixels.
    Image drawSquares(int squareSize) {
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder);
      final double size = squareSize.toDouble();
      for (var x = 0; x < 10; x++) {
        for (var y = 0; y < 10; y++) {
          canvas.drawRect(
            Rect.fromLTWH(x * size, y * size, size, size),
            Paint()
              ..isAntiAlias = false
              ..color = (x * 3 + y * 5) % 4 < 2 ? red : green,
          );
        }
      }
      return recorder.endRecording().toImageSync(10 * squareSize, 10 * squareSize);
    }

    Future<Uint8List> render(void Function(Canvas canvas) draw) async {
      final recorder = PictureRecorder();
      draw(Canvas(recorder));
      final Image image = await recorder.endRecording().toImage(200, 200);
      final ByteData bytes = (await image.toByteData())!;
      image.dispose();
      return bytes.buffer.asUint8List();
    }

    int getMaxDifference(Uint8List a, Uint8List b) {
      var result = 0;
      for (var i = 0; i < a.length; i++) {
        result = math.max(result, (a[i] - b[i]).abs());
      }
      return result;
    }

    test('does not depend on the size of the image', () async {
      for (final (int squareSize, Rect destination) in const <(int, Rect)>[
        (10, Rect.fromLTWH(50, 50, 100, 100)),
        // Only a part of it is visible.
        (60, Rect.fromLTWH(-230, -70, 600, 600)),
      ]) {
        final images = <Image>[
          // This one has as many pixels as it covers.
          drawSquares(squareSize),
          // One pixel per square, which is smaller.
          drawSquares(1),
          // This one is larger.
          drawSquares(squareSize * 4),
        ];
        for (final TileMode tileMode in TileMode.values) {
          for (final sigma in <double>[2, 10]) {
            final results = <Uint8List>[
              for (final image in images)
                await render((Canvas canvas) {
                  canvas.drawImageRect(
                    image,
                    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
                    destination,
                    Paint()..imageFilter = makeBlur(sigma, sigma, tileMode),
                  );
                }),
            ];
            final reason = 'tile mode: $tileMode, sigma: $sigma, destination: $destination';
            expect(getMaxDifference(results[1], results[0]), lessThan(4), reason: 'small, $reason');
            expect(getMaxDifference(results[2], results[0]), lessThan(4), reason: 'large, $reason');
          }
        }
        for (final image in images) {
          image.dispose();
        }
      }
    });

    // An image that is flipped gets squeezed along one axis, and so does its
    // blur. It must not lose its pixels there because of the blur along the other
    // axis.
    test('does not change while an image is flipped', () async {
      final Image image = drawSquares(40);
      for (final tileMode in <TileMode>[TileMode.decal, TileMode.clamp]) {
        for (final size in <int>[1, 2, 5, 12]) {
          for (final squeezesX in <bool>[false, true]) {
            final double scale = size / image.width;
            final Uint8List bytes = await render((Canvas canvas) {
              canvas
                ..translate(squeezesX ? 100 : -100, squeezesX ? -100 : 100)
                ..scale(squeezesX ? scale : 1, squeezesX ? 1 : scale)
                ..drawImage(image, Offset.zero, Paint()..imageFilter = makeBlur(30, 30, tileMode));
            });
            // The image goes from 100 to 100 + size.
            int getAlpha(int position) =>
                bytes[(squeezesX ? 100 * 200 + position : position * 200 + 100) * 4 + 3];
            final reason = 'tile mode: $tileMode, size: $size, squeezes x: $squeezesX';
            expect(getAlpha(100 + size ~/ 2), greaterThan(250), reason: reason);
            expect(getAlpha(100 - 4), 0, reason: reason);
            expect(getAlpha(100 + size + 4), 0, reason: reason);
          }
        }
      }
      image.dispose();
    });

    // The blur gets squeezed together with the image, also if the image is larger
    // than the screen.
    test('is weaker along an axis that is squeezed', () async {
      final Image image = drawSquares(80);
      for (final scale in <double>[0.8, 0.6, 0.4]) {
        for (final squeezesX in <bool>[false, true]) {
          final double scaleX = squeezesX ? scale : 1;
          final double scaleY = squeezesX ? 1 : scale;
          void drawImage(Canvas canvas, Paint paint) {
            canvas
              ..translate(100, 100)
              ..scale(scaleX, scaleY)
              ..translate(-400, -400)
              ..drawImage(image, Offset.zero, paint);
          }

          final Uint8List actual = await render((Canvas canvas) {
            drawImage(canvas, Paint()..imageFilter = makeBlur(4, 4, TileMode.clamp));
          });
          // A layer only has the pixels of the screen, so it gets the blur that
          // is visible.
          final Uint8List expected = await render((Canvas canvas) {
            canvas
              ..saveLayer(
                null,
                Paint()..imageFilter = makeBlur(4 * scaleX, 4 * scaleY, TileMode.clamp),
              )
              ..save();
            drawImage(canvas, Paint());
            canvas
              ..restore()
              ..restore();
          });
          // The layer ends at the edges of the screen, so they look different.
          var maxDifference = 0;
          for (var y = 30; y < 170; y++) {
            for (int i = (y * 200 + 30) * 4; i < (y * 200 + 170) * 4; i++) {
              maxDifference = math.max(maxDifference, (actual[i] - expected[i]).abs());
            }
          }
          expect(maxDifference, lessThan(8), reason: 'scale: $scale, squeezes x: $squeezesX');
        }
      }
      image.dispose();
    });

    test('does not depend on the filter under it', () async {
      final ImageFilter blur = makeBlur(6, 6, TileMode.decal);
      for (final inner in <ImageFilter>[
        makeBlur(10, 10, TileMode.decal),
        makeBlur(30, 30, TileMode.decal),
        makeScale(0.5, 0.5, 100, 100),
        makeScale(2, 2, 100, 100),
      ]) {
        final Paint content = Paint()..color = green;
        const contentRect = Rect.fromLTRB(80, 80, 120, 120);
        final Uint8List composed = await render((Canvas canvas) {
          canvas
            ..saveLayer(null, Paint()..imageFilter = ImageFilter.compose(outer: blur, inner: inner))
            ..drawRect(contentRect, content)
            ..restore();
        });
        // With a layer for each of the filters, it's the same picture.
        final Uint8List nested = await render((Canvas canvas) {
          canvas
            ..saveLayer(null, Paint()..imageFilter = blur)
            ..saveLayer(null, Paint()..imageFilter = inner)
            ..drawRect(contentRect, content)
            ..restore()
            ..restore();
        });
        expect(getMaxDifference(composed, nested), lessThan(4), reason: 'over $inner');
      }
    });

    // The blur also needs what is past the edge of the screen.
    test('does not fade at the edge of the screen when it is scaled', () async {
      for (final scale in <double>[0.1, 0.5, 1, 3]) {
        final Uint8List bytes = await render((Canvas canvas) {
          canvas.scale(scale);
          canvas.drawOval(
            Rect.fromCircle(center: Offset(100 / scale, 100 / scale), radius: 300 / scale),
            Paint()
              ..color = green
              ..imageFilter = makeBlur(10 / scale, 10 / scale, TileMode.decal),
          );
        });
        for (var i = 3; i < bytes.length; i += 4) {
          if (bytes[i] < 250) {
            final int pixel = i ~/ 4;
            fail('With a scale of $scale, (${pixel % 200}, ${pixel ~/ 200}) is not opaque.');
          }
        }
      }
    });
  });

  test('ImageFilter - dilate', () async {
    final paint = Paint()
      ..color = green
      ..imageFilter = makeDilate(1.0, 1.0);

    final Uint32List bytes = await getBytesForPaint(paint);
    checkBytes(bytes, green.value, green.value, green.value);
  });

  test('ImageFilter - erode', () async {
    final paint = Paint()
      ..color = green
      ..imageFilter = makeErode(1.0, 1.0);

    final Uint32List bytes = await getBytesForPaint(paint);
    checkBytes(bytes, 0, 0, 0);
  });

  test('ImageFilter - matrix', () async {
    if (impellerEnabled) {
      print('Disabled - see https://github.com/flutter/flutter/issues/135712');
      return;
    }

    final paint = Paint()
      ..color = green
      ..imageFilter = makeScale(2.0, 2.0, 1.5, 1.5);

    final Uint32List bytes = await getBytesForPaint(paint);
    checkBytes(bytes, greenCenterScaled, greenSideScaled, greenCornerScaled);
  });

  test('ImageFilter - matrix: copies the list', () async {
    final matrix = Float64List.fromList(<double>[
      1.0,
      0.0,
      0.0,
      0.0,
      0.0,
      1.0,
      0.0,
      0.0,
      0.0,
      0.0,
      1.0,
      0.0,
      0.0,
      0.0,
      0.0,
      1.0,
    ]);

    final filter = ImageFilter.matrix(matrix);
    final originalDescription = filter.toString();

    // Modify the matrix.
    matrix[0] = 12345;
    expect(
      filter.toString(),
      contains('[1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]'),
    );
    expect(filter.toString(), originalDescription);
  });

  test('ImageFilter - from color filters', () async {
    if (impellerEnabled) {
      print('Disabled - see https://github.com/flutter/flutter/issues/135712');
      return;
    }

    final paint = Paint()
      ..color = green
      ..imageFilter = const ColorFilter.matrix(constValueColorMatrix);

    final Uint32List bytes = await getBytesForColorPaint(paint);
    expect(bytes[0], 0xFF020202);
  });

  test('ImageFilter - color filter composition', () async {
    if (impellerEnabled) {
      print('Disabled - see https://github.com/flutter/flutter/issues/135712');
      return;
    }

    final compOrder1 = ImageFilter.compose(
      outer: const ColorFilter.matrix(halvesBrightnessColorMatrix),
      inner: const ColorFilter.matrix(constValueColorMatrix),
    );

    final compOrder2 = ImageFilter.compose(
      outer: const ColorFilter.matrix(constValueColorMatrix),
      inner: const ColorFilter.matrix(halvesBrightnessColorMatrix),
    );

    final paint = Paint()
      ..color = green
      ..imageFilter = compOrder1;

    Uint32List bytes = await getBytesForColorPaint(paint);
    expect(bytes[0], 0xFF010101);

    paint
      ..color = green
      ..imageFilter = compOrder2;
    bytes = await getBytesForColorPaint(paint);
    expect(bytes[0], 0xFF020202);
  });

  test('Composite ImageFilter toString', () {
    expect(
      ImageFilter.compose(
        outer: makeBlur(20.0, 20.0, TileMode.decal),
        inner: makeBlur(10.0, 10.0),
      ).toString(),
      contains('blur(10.0, 10.0, unspecified) -> blur(20.0, 20.0, decal)'),
    );

    // Produces a flat list of filters
    expect(
      ImageFilter.compose(
        outer: ImageFilter.compose(
          outer: makeBlur(30.0, 30.0, TileMode.mirror),
          inner: makeBlur(20.0, 20.0, TileMode.repeated),
        ),
        inner: ImageFilter.compose(
          outer: const ColorFilter.mode(Color(0xFFABCDEF), BlendMode.color),
          inner: makeScale(10.0, 10.0),
        ),
      ).toString(),
      contains(
        'matrix([10.0, 0.0, 0.0, 0.0, 0.0, 10.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -0.0, -0.0, 0.0, 1.0], FilterQuality.low) -> '
        'ColorFilter.mode(${const Color(0xFFABCDEF)}, BlendMode.color) -> '
        'blur(20.0, 20.0, repeated) -> '
        'blur(30.0, 30.0, mirror)',
      ),
    );
  });

  // Tests that FilterQuality.<value> produces the expected golden file.
  group('ImageFilter|FilterQuality', () {
    /// Draw a red-green checkerboard pattern with 1x1 squares (pixels).
    Future<Image> drawCheckerboard({int width = 100, int height = 100}) async {
      final completer = Completer<Image>();
      final pixels = Uint32List.fromList(
        List<int>.generate(width * height, (int index) {
          final int x = index % width;
          final int y = index ~/ width;
          return (x % 2 == y % 2) ? red.value : green.value;
        }),
      );
      decodeImageFromPixels(
        Uint8List.view(pixels.buffer),
        width,
        height,
        PixelFormat.rgba8888,
        completer.complete,
      );
      return completer.future;
    }

    final Future<Image> redGreenCheckerboard = drawCheckerboard();

    /// Return the [image] shrunk and then scaled.
    Future<Image> shrinkAndScaleImage(
      Image image,
      FilterQuality quality, {
      double factorDown = 0.25,
      double factorUp = 10,
    }) async {
      Future<Image> scale(Image image, double factor) async {
        final paint = Paint()..filterQuality = quality;
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder);

        final input = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
        final output = Rect.fromLTWH(0, 0, input.width * factor, input.height * factor);

        canvas.drawImageRect(image, input, output, paint);
        final Picture picture = recorder.endRecording();
        return picture.toImage(output.width.toInt(), output.height.toInt());
      }

      final Image shrunk = await scale(image, factorDown);
      return scale(shrunk, factorUp);
    }

    test('Scaling a checkerboard of 1x1 red-green pixels with FilterQuality.none', () async {
      final ImageComparer comparer = await ImageComparer.create();
      final Image base = await redGreenCheckerboard;
      final Image scaled = await shrinkAndScaleImage(base, FilterQuality.none);
      await comparer.addGoldenImage(
        scaled,
        'dart_ui_filter_quality_none_scale_1x1_red_green_checkerboard.png',
      );
    });
  });
}
