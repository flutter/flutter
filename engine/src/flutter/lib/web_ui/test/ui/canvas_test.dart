// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/matchers.dart';
import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests(setUpTestViewDimensions: false);

  setUp(() {
    EngineSemantics.debugResetSemantics();
  });

  group('ui.Canvas transform tests', () {
    void transformsClose(Float64List value, Float64List expected) {
      expect(expected.length, equals(16));
      expect(value.length, equals(16));
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 4; c++) {
          expect(value[r * 4 + c], within(from: expected[r * 4 + c]));
        }
      }
    }

    void transformsNotClose(Float64List value, Float64List expected) {
      // We check the lengths here even though [transformsClose] will
      // check them so that the [TestFailure] we catch below can only
      // be due to a difference in matrix values.
      expect(expected.length, equals(16));
      expect(value.length, equals(16));
      try {
        transformsClose(value, expected);
      } on TestFailure {
        return;
      }
      throw TestFailure('transforms were too close to equal');
    }

    test('ui.Canvas.translate affects canvas.getTransform', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.translate(12, 14.5);
      final Float64List matrix = Matrix4.translationValues(12, 14.5, 0).toFloat64();
      final Float64List curMatrix = canvas.getTransform();
      transformsClose(curMatrix, matrix);
      canvas.translate(10, 10);
      final Float64List newCurMatrix = canvas.getTransform();
      transformsNotClose(newCurMatrix, matrix);
      transformsClose(curMatrix, matrix);
    });

    test('ui.Canvas.scale affects canvas.getTransform', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.scale(12, 14.5);
      final Float64List matrix = Matrix4.diagonal3Values(12, 14.5, 1).toFloat64();
      final Float64List curMatrix = canvas.getTransform();
      transformsClose(curMatrix, matrix);
      canvas.scale(10, 10);
      final Float64List newCurMatrix = canvas.getTransform();
      transformsNotClose(newCurMatrix, matrix);
      transformsClose(curMatrix, matrix);
    });

    test('Canvas.rotate affects canvas.getTransform', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.rotate(pi);
      final Float64List matrix = Matrix4.rotationZ(pi).toFloat64();
      final Float64List curMatrix = canvas.getTransform();
      transformsClose(curMatrix, matrix);
      canvas.rotate(pi / 2);
      final Float64List newCurMatrix = canvas.getTransform();
      transformsNotClose(newCurMatrix, matrix);
      transformsClose(curMatrix, matrix);
    });

    test('Canvas.skew affects canvas.getTransform', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.skew(12, 14.5);
      final Float64List matrix =
          (Matrix4.identity()
                ..setEntry(0, 1, 12)
                ..setEntry(1, 0, 14.5))
              .toFloat64();
      final Float64List curMatrix = canvas.getTransform();
      transformsClose(curMatrix, matrix);
      canvas.skew(10, 10);
      final Float64List newCurMatrix = canvas.getTransform();
      transformsNotClose(newCurMatrix, matrix);
      transformsClose(curMatrix, matrix);
    });

    test('Canvas.transform affects canvas.getTransform', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final Float64List matrix =
          (Matrix4.identity()
                ..translate(12.0, 14.5)
                ..scale(12.0, 14.5))
              .toFloat64();
      canvas.transform(matrix);
      final Float64List curMatrix = canvas.getTransform();
      transformsClose(curMatrix, matrix);
      canvas.translate(10, 10);
      final Float64List newCurMatrix = canvas.getTransform();
      transformsNotClose(newCurMatrix, matrix);
      transformsClose(curMatrix, matrix);
    });
  });

  void rectsClose(ui.Rect value, ui.Rect expected) {
    expect(value.left, closeTo(expected.left, 1e-6));
    expect(value.top, closeTo(expected.top, 1e-6));
    expect(value.right, closeTo(expected.right, 1e-6));
    expect(value.bottom, closeTo(expected.bottom, 1e-6));
  }

  void rectsNotClose(ui.Rect value, ui.Rect expected) {
    try {
      rectsClose(value, expected);
    } on TestFailure {
      return;
    }
    throw TestFailure('transforms were too close to equal');
  }

  group('ui.Canvas clip tests', () {
    test('Canvas.clipRect affects canvas.getClipBounds', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      const clipRawBounds = ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7);
      const clipExpandedBounds = ui.Rect.fromLTRB(10, 11, 21, 26);
      canvas.clipRect(clipRawBounds);

      // Save initial return values for testing restored values
      final ui.Rect initialLocalBounds = canvas.getLocalClipBounds();
      final ui.Rect initialDestinationBounds = canvas.getDestinationClipBounds();
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);

      canvas.save();
      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 15, 15));
      // Both clip bounds have changed
      rectsNotClose(canvas.getLocalClipBounds(), clipExpandedBounds);
      rectsNotClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      // Previous return values have not changed
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);

      canvas.save();
      canvas.scale(2, 2);
      const scaledExpandedBounds = ui.Rect.fromLTRB(5, 5.5, 10.5, 13);
      rectsClose(canvas.getLocalClipBounds(), scaledExpandedBounds);
      // Destination bounds are unaffected by transform
      rectsClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);
    });

    test('Canvas.clipRRect affects canvas.getClipBounds', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      const clipRawBounds = ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7);
      const clipExpandedBounds = ui.Rect.fromLTRB(10, 11, 21, 26);
      final clip = ui.RRect.fromRectAndRadius(clipRawBounds, const ui.Radius.circular(3));
      canvas.clipRRect(clip);

      // Save initial return values for testing restored values
      final ui.Rect initialLocalBounds = canvas.getLocalClipBounds();
      final ui.Rect initialDestinationBounds = canvas.getDestinationClipBounds();
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);

      canvas.save();
      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 15, 15));
      // Both clip bounds have changed
      rectsNotClose(canvas.getLocalClipBounds(), clipExpandedBounds);
      rectsNotClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      // Previous return values have not changed
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);

      canvas.save();
      canvas.scale(2, 2);
      const scaledExpandedBounds = ui.Rect.fromLTRB(5, 5.5, 10.5, 13);
      rectsClose(canvas.getLocalClipBounds(), scaledExpandedBounds);
      // Destination bounds are unaffected by transform
      rectsClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);
    });

    test('Canvas.clipPath affects canvas.getClipBounds', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      const clipRawBounds = ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7);
      const clipExpandedBounds = ui.Rect.fromLTRB(10, 11, 21, 26);
      final clip = ui.Path()
        ..addRect(clipRawBounds)
        ..addOval(clipRawBounds);
      canvas.clipPath(clip);

      // Save initial return values for testing restored values
      final ui.Rect initialLocalBounds = canvas.getLocalClipBounds();
      final ui.Rect initialDestinationBounds = canvas.getDestinationClipBounds();
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);

      canvas.save();
      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 15, 15));
      // Both clip bounds have changed
      rectsNotClose(canvas.getLocalClipBounds(), clipExpandedBounds);
      rectsNotClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      // Previous return values have not changed
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);

      canvas.save();
      canvas.scale(2, 2);
      const scaledExpandedBounds = ui.Rect.fromLTRB(5, 5.5, 10.5, 13);
      rectsClose(canvas.getLocalClipBounds(), scaledExpandedBounds);
      // Destination bounds are unaffected by transform
      rectsClose(canvas.getDestinationClipBounds(), clipExpandedBounds);
      canvas.restore();

      // save/restore returned the values to their original values
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);
    });

    test('Canvas.clipRect(diff) does not affect canvas.getClipBounds', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      const clipRawBounds = ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7);
      const clipExpandedBounds = ui.Rect.fromLTRB(10, 11, 21, 26);
      canvas.clipRect(clipRawBounds);

      // Save initial return values for testing restored values
      final ui.Rect initialLocalBounds = canvas.getLocalClipBounds();
      final ui.Rect initialDestinationBounds = canvas.getDestinationClipBounds();
      rectsClose(initialLocalBounds, clipExpandedBounds);
      rectsClose(initialDestinationBounds, clipExpandedBounds);

      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 15, 15), clipOp: ui.ClipOp.difference);
      expect(canvas.getLocalClipBounds(), initialLocalBounds);
      expect(canvas.getDestinationClipBounds(), initialDestinationBounds);
    });

    test('Canvas.getLocalClipBounds maps the rounded-out device clip to local space', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      canvas.scale(2);
      // The device clip (2.4, 4.6, 20.8, 41.2) rounds out to (2, 4, 21, 42).
      canvas.clipRect(const ui.Rect.fromLTRB(1.2, 2.3, 10.4, 20.6));
      expect(canvas.getLocalClipBounds(), const ui.Rect.fromLTRB(1, 2, 10.5, 21));
      recorder.endRecording().dispose();
    });

    test('Canvas.getLocalClipBounds bounds all four corners of a rotated clip', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 100, 100));
      canvas.rotate(pi / 4);
      // The device corners map back to (0, 0), (70.7, -70.7), (70.7, 70.7) and
      // (141.4, 0). The transform is single precision, hence the tolerance.
      final ui.Rect local = canvas.getLocalClipBounds();
      expect(local.left, closeTo(0, 1e-3));
      expect(local.top, closeTo(-70.71068, 1e-3));
      expect(local.right, closeTo(141.42136, 1e-3));
      expect(local.bottom, closeTo(70.71068, 1e-3));
      recorder.endRecording().dispose();
    });

    test('Canvas.getLocalClipBounds returns Rect.zero for non-invertible transforms', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, const ui.Rect.fromLTRB(0, 0, 100, 100));
      canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 100, 100));
      canvas.scale(0);
      expect(canvas.getLocalClipBounds(), ui.Rect.zero);
      recorder.endRecording().dispose();
    });

    for (final inSaveLayer in <bool>[false, true]) {
      final context = inSaveLayer ? 'inside unbounded saveLayer' : 'at root';
      test('Canvas clip bounds and quickReject are exact without explicit cullRect $context', () {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder) as EngineCanvas;
        try {
          if (inSaveLayer) {
            canvas.saveLayer(null, ui.Paint());
          }

          expect(canvas.getDestinationClipBounds(), ui.Rect.largest);
          expect(canvas.getLocalClipBounds(), ui.Rect.largest);
          expect(canvas.quickReject(const ui.Rect.fromLTRB(12, 12, 18, 20)), isFalse);

          canvas.save();
          canvas.clipRect(const ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7));
          const expectedSmallClip = ui.Rect.fromLTRB(10, 11, 21, 26);
          rectsClose(canvas.getDestinationClipBounds(), expectedSmallClip);
          rectsClose(canvas.getLocalClipBounds(), expectedSmallClip);
          expect(canvas.quickReject(const ui.Rect.fromLTRB(12, 12, 18, 20)), isFalse);
          expect(canvas.quickReject(const ui.Rect.fromLTRB(30, 30, 40, 40)), isTrue);
          canvas.restore();

          expect(canvas.getDestinationClipBounds(), ui.Rect.largest);
          expect(canvas.getLocalClipBounds(), ui.Rect.largest);

          canvas.save();
          canvas.scale(0.5);
          canvas.clipRect(const ui.Rect.fromLTWH(0, 0, 1724, 1218));
          rectsClose(canvas.getDestinationClipBounds(), const ui.Rect.fromLTWH(0, 0, 862, 609));
          rectsClose(canvas.getLocalClipBounds(), const ui.Rect.fromLTWH(0, 0, 1724, 1218));
          expect(canvas.quickReject(const ui.Rect.fromLTWH(1680, 10, 16, 16)), isFalse);
          expect(canvas.quickReject(const ui.Rect.fromLTWH(1700, 10, 16, 16)), isFalse);
          expect(canvas.quickReject(const ui.Rect.fromLTWH(1740, 10, 16, 16)), isTrue);
          canvas.restore();

          if (inSaveLayer) {
            canvas.restore();
          }
        } finally {
          recorder.endRecording().dispose();
        }
      });
    }

    test('Canvas.clipRect(diff) preserves unbounded clip bounds until intersected', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder) as EngineCanvas;
      try {
        canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 15, 15), clipOp: ui.ClipOp.difference);
        expect(canvas.getDestinationClipBounds(), ui.Rect.largest);
        expect(canvas.getLocalClipBounds(), ui.Rect.largest);

        canvas.clipRect(const ui.Rect.fromLTRB(10.2, 11.3, 20.4, 25.7));
        const expectedClip = ui.Rect.fromLTRB(10, 11, 21, 26);
        rectsClose(canvas.getDestinationClipBounds(), expectedClip);
        rectsClose(canvas.getLocalClipBounds(), expectedClip);
        expect(canvas.quickReject(const ui.Rect.fromLTRB(16, 16, 19, 20)), isFalse);
        expect(canvas.quickReject(const ui.Rect.fromLTRB(30, 30, 40, 40)), isTrue);
      } finally {
        recorder.endRecording().dispose();
      }
    });

    test('Canvas clip bounds handle bounded saveLayer without explicit cullRect', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder) as EngineCanvas;
      try {
        const layerBounds = ui.Rect.fromLTRB(5, 6, 40, 50);
        canvas.saveLayer(layerBounds, ui.Paint());
        rectsClose(canvas.getDestinationClipBounds(), layerBounds);
        rectsClose(canvas.getLocalClipBounds(), layerBounds);
        expect(canvas.quickReject(const ui.Rect.fromLTRB(10, 10, 20, 20)), isFalse);
        expect(canvas.quickReject(const ui.Rect.fromLTRB(60, 60, 70, 70)), isTrue);
        canvas.restore();

        expect(canvas.getDestinationClipBounds(), ui.Rect.largest);
        expect(canvas.getLocalClipBounds(), ui.Rect.largest);
      } finally {
        recorder.endRecording().dispose();
      }
    });

    test('Canvas preserves explicit cullRect bounds', () {
      final finiteRecorder = ui.PictureRecorder();
      const finiteCull = ui.Rect.fromLTRB(0, 0, 100, 100);
      final finiteCanvas = ui.Canvas(finiteRecorder, finiteCull) as EngineCanvas;
      try {
        expect(finiteCanvas.getDestinationClipBounds(), finiteCull);
        expect(finiteCanvas.getLocalClipBounds(), finiteCull);
        expect(finiteCanvas.quickReject(const ui.Rect.fromLTRB(10, 10, 20, 20)), isFalse);
        expect(finiteCanvas.quickReject(const ui.Rect.fromLTRB(120, 0, 140, 20)), isTrue);
      } finally {
        finiteRecorder.endRecording().dispose();
      }

      const skILargeExtent = 536870912.0; // 1 << 29
      const sentinelCull = ui.Rect.fromLTRB(
        -skILargeExtent,
        -skILargeExtent,
        skILargeExtent,
        skILargeExtent,
      );
      final sentinelRecorder = ui.PictureRecorder();
      final sentinelCanvas = ui.Canvas(sentinelRecorder, sentinelCull);
      try {
        expect(sentinelCanvas.getDestinationClipBounds(), sentinelCull);
        expect(sentinelCanvas.getLocalClipBounds(), sentinelCull);
      } finally {
        sentinelRecorder.endRecording().dispose();
      }
    });

    test('Canvas treats explicit Rect.largest like omitted cullRect', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, ui.Rect.largest) as EngineCanvas;
      try {
        expect(canvas.getDestinationClipBounds(), ui.Rect.largest);
        expect(canvas.getLocalClipBounds(), ui.Rect.largest);

        canvas.scale(0.5);
        canvas.clipRect(const ui.Rect.fromLTWH(0, 0, 1724, 1218));
        rectsClose(canvas.getDestinationClipBounds(), const ui.Rect.fromLTWH(0, 0, 862, 609));
        rectsClose(canvas.getLocalClipBounds(), const ui.Rect.fromLTWH(0, 0, 1724, 1218));
        expect(canvas.quickReject(const ui.Rect.fromLTWH(1680, 10, 16, 16)), isFalse);
        expect(canvas.quickReject(const ui.Rect.fromLTWH(1740, 10, 16, 16)), isTrue);
      } finally {
        recorder.endRecording().dispose();
      }
    });

    test('Canvas clamps oversized clips on unbounded canvas to Rect.largest', () {
      final oversizedRecorder = ui.PictureRecorder();
      final oversizedCanvas = ui.Canvas(oversizedRecorder);
      try {
        oversizedCanvas.clipRect(const ui.Rect.fromLTRB(0, -2e9, 100, 2e9));
        const expectedClamped = ui.Rect.fromLTRB(0, -1e9, 100, 1e9);
        expect(oversizedCanvas.getDestinationClipBounds(), expectedClamped);
        expect(oversizedCanvas.getLocalClipBounds(), expectedClamped);
      } finally {
        oversizedRecorder.endRecording().dispose();
      }

      final disjointRecorder = ui.PictureRecorder();
      final disjointCanvas = ui.Canvas(disjointRecorder);
      try {
        disjointCanvas.clipRect(const ui.Rect.fromLTRB(1.05e9, 0, 1.06e9, 100));
        expect(disjointCanvas.getDestinationClipBounds(), ui.Rect.zero);
        expect(disjointCanvas.getLocalClipBounds(), ui.Rect.zero);
      } finally {
        disjointRecorder.endRecording().dispose();
      }
    });
  });

  group('RestoreToCount function tests', () {
    test('RestoreToCount can work', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      expect(canvas.getSaveCount(), 6);
      canvas.restoreToCount(2);
      expect(canvas.getSaveCount(), 2);
      canvas.restore();
      expect(canvas.getSaveCount(), 1);
    });

    test('RestoreToCount count less than 1, the stack should be reset', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      expect(canvas.getSaveCount(), equals(6));
      canvas.restoreToCount(0);
      expect(canvas.getSaveCount(), equals(1));
    });

    test('RestoreToCount count greater than current [getSaveCount]', () async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      canvas.save();
      expect(canvas.getSaveCount(), equals(6));
      canvas.restoreToCount(canvas.getSaveCount() + 1);
      expect(canvas.getSaveCount(), equals(6));
    });
  });
}
