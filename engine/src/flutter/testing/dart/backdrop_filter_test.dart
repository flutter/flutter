// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';
import 'dart:ui';

import 'package:test/test.dart';

const Color white = Color(0xFFFFFFFF);
const Color red = Color(0xFFFF0000);

const int size = 100;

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

/// The bounds of everything red in the scene that [build] builds, or null if
/// nothing is red.
Future<Rect?> redBounds(void Function(SceneBuilder builder) build) async {
  final builder = SceneBuilder();
  build(builder);
  final Scene scene = builder.build();
  final Image image = await scene.toImage(size, size);
  scene.dispose();
  final ByteData data = (await image.toByteData())!;
  image.dispose();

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

/// Swaps green and blue, which changes neither red nor white.
const ImageFilter swap = ColorFilter.matrix(<double>[
  ...<double>[1, 0, 0, 0, 0],
  ...<double>[0, 0, 1, 0, 0],
  ...<double>[0, 1, 0, 0, 0],
  ...<double>[0, 0, 0, 1, 0],
]);

void main() {
  test('grouped filters read the backdrop of the save layer they are in', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(Rect.zero));
      builder.pushClipRect(
        const Rect.fromLTRB(30, 30, 100, 100),
        clipBehavior: Clip.antiAliasWithSaveLayer,
      );
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(50, 50, 60, 60)));
      addFilter(builder, const Rect.fromLTRB(32, 32, 40, 40), swap, backdropId: 1);
      addFilter(builder, const Rect.fromLTRB(42, 42, 90, 90), swap, backdropId: 1);
      builder.pop();
    });
    expect(bounds, const Rect.fromLTRB(50, 50, 60, 60));
  });

  test('grouped filters after a save layer do not read its backdrop', () async {
    final Rect? bounds = await redBounds((SceneBuilder builder) {
      builder.addPicture(Offset.zero, content(const Rect.fromLTRB(70, 70, 80, 80)));
      builder.pushClipRect(
        const Rect.fromLTRB(0, 0, 50, 50),
        clipBehavior: Clip.antiAliasWithSaveLayer,
      );
      builder.addPicture(Offset.zero, content(Rect.zero));
      addFilter(builder, const Rect.fromLTRB(10, 10, 40, 40), swap, backdropId: 1);
      builder.pop();
      addFilter(builder, const Rect.fromLTRB(60, 60, 90, 90), swap, backdropId: 1);
    });
    expect(bounds, const Rect.fromLTRB(70, 70, 80, 80));
  });
}
