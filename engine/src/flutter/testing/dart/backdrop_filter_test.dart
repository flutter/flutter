// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui';

import 'package:test/test.dart';

const Color white = Color(0xFFFFFFFF);
const Color red = Color(0xFFFF0000);

const int size = 100;

/// Scales everything by [scale] and then moves it by [offset].
ImageFilter matrix(double scale, [Offset offset = Offset.zero]) => ImageFilter.matrix(
  Float64List.fromList(<double>[
    ...<double>[scale, 0, 0, 0],
    ...<double>[0, scale, 0, 0],
    ...<double>[0, 0, 1, 0],
    ...<double>[offset.dx, offset.dy, 0, 1],
  ]),
  // Keeps the edges hard, so that the bounds are exact.
  filterQuality: FilterQuality.none,
);

/// A white picture with a red square.
Picture content(Rect square) {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawPaint(Paint()..color = white);
  canvas.drawRect(square, Paint()..color = red);
  return recorder.endRecording();
}

/// Adds a backdrop filter that covers [clip].
void addFilter(SceneBuilder builder, Rect clip, ImageFilter filter, {int? backdropId}) {
  builder.pushClipRect(clip);
  builder.pushBackdropFilter(filter, blendMode: BlendMode.src, backdropId: backdropId);
  builder.pop();
  builder.pop();
}

/// The pixels of the scene that [build] builds.
Future<ByteData> render(void Function(SceneBuilder builder) build) async {
  final builder = SceneBuilder();
  build(builder);
  final Scene scene = builder.build();
  final Image image = await scene.toImage(size, size);
  scene.dispose();
  final ByteData data = (await image.toByteData())!;
  image.dispose();
  return data;
}

/// The bounds of everything red in the scene that [build] builds, or null if
/// nothing is red.
Future<Rect?> redBounds(void Function(SceneBuilder builder) build) async {
  final ByteData data = await render(build);

  Rect? bounds;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final int offset = (y * size + x) * 4;
      final bool isRed = data.getUint8(offset) > 200 && data.getUint8(offset + 1) < 50;
      if (isRed) {
        final pixel = Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1);
        bounds = bounds?.expandToInclude(pixel) ?? pixel;
      }
    }
  }
  return bounds;
}

void main() {
  // The square is 10 to 20 pixels away from the origin of the layer in every
  // test below, so a scale of two moves it to 20 to 40 pixels away.

  test('a matrix scales the backdrop around the origin of the layer tree', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(10, 10, 20, 20)));
      // The clip begins somewhere else.
      addFilter(builder, const Rect.fromLTRB(5, 5, 60, 60), matrix(2));
    });
    expect(bounds, const Rect.fromLTRB(20, 20, 40, 40));
  });

  test('a matrix scales the backdrop around the origin of an offset layer', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(40, 40, 50, 50)));
      builder.pushOffset(30, 30);
      addFilter(builder, const Rect.fromLTRB(5, 5, 60, 60), matrix(2));
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(50, 50, 70, 70));
  });

  // Regression test for https://github.com/flutter/flutter/issues/181659.
  test('a matrix scales the backdrop around an origin outside of the scene', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(5, 5, 10, 10)));
      builder.pushOffset(-20, -20);
      addFilter(builder, const Rect.fromLTRB(0, 0, 90, 90), matrix(2));
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(30, 30, 40, 40));
  });

  test('a matrix scales the backdrop of a save layer around the origin of its layer', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(Rect.zero));
      builder.pushClipRect(
        const Rect.fromLTRB(25, 25, 100, 100),
        clipBehavior: Clip.antiAliasWithSaveLayer,
      );
      builder.pushOffset(30, 30);
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(10, 10, 20, 20)));
      addFilter(builder, const Rect.fromLTRB(5, 5, 60, 60), matrix(2));
      builder.pop();
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(50, 50, 70, 70));
  });

  test('a matrix scales the backdrop in a scaled layer', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(40, 40, 50, 50)));
      builder.pushTransform(
        Float64List.fromList(<double>[
          ...<double>[0.5, 0, 0, 0],
          ...<double>[0, 0.5, 0, 0],
          ...<double>[0, 0, 1, 0],
          ...<double>[30, 30, 0, 1],
        ]),
      );
      addFilter(builder, const Rect.fromLTRB(10, 10, 120, 120), matrix(2));
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(50, 50, 70, 70));
  });

  test('the outer filter of a composed backdrop filter is applied last', () async {
    Future<Rect?> compose({required ImageFilter outer, required ImageFilter inner}) =>
        redBounds((SceneBuilder builder) {
          builder.addPicture(Offset.zero, content(const Rect.fromLTRB(10, 10, 20, 20)));
          addFilter(
            builder,
            const Rect.fromLTRB(5, 5, 90, 90),
            ImageFilter.compose(outer: outer, inner: inner),
          );
        });

    final ImageFilter scale = matrix(2);
    final ImageFilter move = matrix(1, const Offset(5, 5));
    expect(await compose(outer: move, inner: scale), const Rect.fromLTRB(25, 25, 45, 45));
    expect(await compose(outer: scale, inner: move), const Rect.fromLTRB(30, 30, 50, 50));
  });

  test('grouped matrix filters each scale around the origin of their own layer', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(40, 40, 50, 50)));
      addFilter(builder, const Rect.fromLTRB(0, 0, 20, 20), matrix(2), backdropId: 1);
      builder.pushOffset(30, 30);
      addFilter(builder, const Rect.fromLTRB(0, 0, 60, 60), matrix(2), backdropId: 1);
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(50, 50, 70, 70));
  });

  // Regression test for https://github.com/flutter/flutter/issues/199265.
  test('grouped blurs in differently scaled layers each keep their strength', () async {
    Future<ByteData> blurs({required int? backdropId}) => render((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(0, 45, 100, 55)));
      final blur = ImageFilter.blur(sigmaX: 2, sigmaY: 2);
      addFilter(builder, const Rect.fromLTRB(0, 0, 40, 100), blur, backdropId: backdropId);
      builder.pushTransform(
        Float64List.fromList(<double>[
          ...<double>[3, 0, 0, 0],
          ...<double>[0, 3, 0, 0],
          ...<double>[0, 0, 1, 0],
          ...<double>[0, 0, 0, 1],
        ]),
      );
      addFilter(builder, const Rect.fromLTRB(20, 0, 34, 34), blur, backdropId: backdropId);
      builder.pop();
    });

    final ByteData grouped = await blurs(backdropId: 1);
    final ByteData separate = await blurs(backdropId: null);
    expect(grouped.buffer.asUint8List(), separate.buffer.asUint8List());
  });
}
