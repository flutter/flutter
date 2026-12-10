// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import 'common.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

/// Intercepts `flutterCanvasKit.ContourMeasure.prototype.getSegment` to record
/// every WASM-heap `SkPath` returned during the current test, restoring the
/// original prototype method in [addTearDown].
List<SkDeletable> _spyOnGetSegment() {
  final canvasKit = globalContext['flutterCanvasKit']! as JSObject;
  final contourMeasure = canvasKit['ContourMeasure']! as JSObject;
  final prototype = contourMeasure['prototype']! as JSObject;
  final originalGetSegment = prototype['getSegment']! as JSFunction;
  final segments = <SkDeletable>[];

  JSObject wrappedGetSegment(
    JSObject self,
    JSNumber start,
    JSNumber end,
    JSBoolean startWithMoveTo,
  ) {
    final segment =
        originalGetSegment.callAsFunction(self, start, end, startWithMoveTo)! as SkDeletable;
    segments.add(segment);
    return segment;
  }

  prototype['getSegment'] = wrappedGetSegment.toJSCaptureThis;
  addTearDown(() {
    prototype['getSegment'] = originalGetSegment;
  });
  return segments;
}

/// Intercepts `flutterCanvasKit.ContourMeasure.prototype.delete` to record
/// every WASM-heap `SkContourMeasure` deleted during the current test,
/// restoring the original prototype property in [addTearDown].
List<SkDeletable> _spyOnContourMeasureDelete() {
  final canvasKit = globalContext['flutterCanvasKit']! as JSObject;
  final contourMeasure = canvasKit['ContourMeasure']! as JSObject;
  final prototype = contourMeasure['prototype']! as JSObject;
  final originalDelete = prototype['delete']! as JSFunction;
  final bool hasOwnDelete = (globalContext['Object']! as JSObject)
      .callMethod<JSBoolean>('hasOwn'.toJS, prototype, 'delete'.toJS)
      .toDart;
  final deletedMeasures = <SkDeletable>[];

  void wrappedDelete(JSObject self) {
    deletedMeasures.add(self as SkDeletable);
    originalDelete.callAsFunction(self);
  }

  prototype['delete'] = wrappedDelete.toJSCaptureThis;
  addTearDown(() {
    if (hasOwnDelete) {
      prototype['delete'] = originalDelete;
    } else {
      prototype.delete('delete'.toJS);
    }
  });
  return deletedMeasures;
}

/// A [Finalizer] that records every [attach] call in an append-only list so
/// even transient attach-then-detach pairs are detected.
class _AttachTrackingFinalizer implements Finalizer {
  final List<Object> attachedTargets = <Object>[];

  @override
  void attach(Object target, Object value, {Object? detach}) {
    attachedTargets.add(target);
  }

  @override
  void detach(Object detach) {}
}

_AttachTrackingFinalizer _spyOnUniqueRefFinalizer() {
  final Finalizer originalFinalizer = UniqueRef.finalizer;
  final finalizer = _AttachTrackingFinalizer();
  UniqueRef.finalizer = finalizer;
  addTearDown(() {
    UniqueRef.finalizer = originalFinalizer;
  });
  return finalizer;
}

void testMain() {
  group('CkContourMeasure', () {
    setUpCanvasKitTest();

    test('extractPath deletes temporary SkPath and preserves extracted segment', () {
      final List<SkDeletable> segments = _spyOnGetSegment();

      final path = ui.Path()
        ..fillType = ui.PathFillType.evenOdd
        ..addRect(const ui.Rect.fromLTRB(10, 10, 20, 20));
      final ui.PathMetric metric = path.computeMetrics().single;

      // Extract the top-right corner: (15, 10) -> (20, 10) -> (20, 15).
      final ui.Path extracted = metric.extractPath(5, 15);
      expect(segments, isEmpty, reason: 'EnginePath.extracted is lazy until materialized.');

      final ui.Rect bounds = extracted.getBounds();
      expect(segments, hasLength(1));
      expect(segments.single.isDeleted(), isTrue);

      expect(bounds, const ui.Rect.fromLTRB(15, 10, 20, 15));
      expect(extracted.fillType, ui.PathFillType.evenOdd);
      final ui.PathMetric extractedMetric = extracted.computeMetrics().single;
      expect(extractedMetric.length, 10);
      expect(extractedMetric.isClosed, isFalse);
    });

    test('repeated extractPath calls over varied ranges delete every temporary SkPath', () {
      final List<SkDeletable> segments = _spyOnGetSegment();

      final path = ui.Path()
        ..moveTo(0, 0)
        ..lineTo(600, 0)
        ..lineTo(600, 400);
      final ui.PathMetric metric = path.computeMetrics().single;

      const dashCount = 100;
      for (var i = 0; i < dashCount; i++) {
        final double start = i * 10.0;
        final double end = start + 4.0 + (i % 5);
        final ui.Path dash = metric.extractPath(start, end);
        final ui.Rect dashBounds = dash.getBounds();
        expect(dashBounds.width + dashBounds.height, closeTo(end - start, 1e-3));
      }

      expect(segments, hasLength(dashCount));
      for (var i = 0; i < segments.length; i++) {
        expect(segments[i].isDeleted(), isTrue, reason: 'Segment $i was not deleted.');
      }
    });

    test('registers zero UniqueRef.finalizer entries across iteration, reads, and collection', () {
      EnginePlatformDispatcher.instance.frameArena.collect();
      addTearDown(EnginePlatformDispatcher.instance.frameArena.collect);
      final _AttachTrackingFinalizer finalizer = _spyOnUniqueRefFinalizer();

      final path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 20))
        ..addRect(const ui.Rect.fromLTRB(30, 0, 50, 20));
      final List<ui.PathMetric> metrics = path.computeMetrics().toList();
      expect(metrics, hasLength(2));
      for (final metric in metrics) {
        expect(metric.length, greaterThan(0));
        expect(metric.isClosed, isTrue);
        expect(metric.getTangentForOffset(5), isNotNull);
        expect(metric.extractPath(0, 5).getBounds(), isNotNull);
      }

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(
        finalizer.attachedTargets,
        isEmpty,
        reason: 'CkContourMeasure must not register with UniqueRef.finalizer.',
      );

      // Re-materialize across frames and collect again.
      expect(metrics[0].length, 60);
      expect(metrics[1].length, 80);
      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(
        finalizer.attachedTargets,
        isEmpty,
        reason: 'Re-materialized CkContourMeasure must not register with UniqueRef.finalizer.',
      );
    });

    test(
      'FrameArena.collect deletes every SkContourMeasure including after re-materialization',
      () {
        EnginePlatformDispatcher.instance.frameArena.collect();
        addTearDown(EnginePlatformDispatcher.instance.frameArena.collect);
        final List<SkDeletable> deletedMeasures = _spyOnContourMeasureDelete();

        final path = ui.Path()
          ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 20))
          ..addRect(const ui.Rect.fromLTRB(30, 0, 50, 20));
        final List<ui.PathMetric> metrics = path.computeMetrics().toList();
        expect(metrics, hasLength(2));
        expect(metrics[0].length, 60);
        expect(metrics[1].length, 80);
        expect(deletedMeasures, isEmpty);

        // End of frame 1: both initial SkContourMeasure handles are deleted.
        EnginePlatformDispatcher.instance.frameArena.collect();
        expect(deletedMeasures, hasLength(2));
        for (final measure in deletedMeasures) {
          expect(measure.isDeleted(), isTrue);
        }

        // Frame 2: reading retained PathMetrics re-materializes the contours.
        expect(metrics[0].length, 60);
        expect(metrics[0].isClosed, isTrue);
        final ui.Tangent? tangent = metrics[0].getTangentForOffset(5);
        expect(tangent, isNotNull);
        expect(tangent!.position, const ui.Offset(5, 0));
        expect(tangent.vector, const ui.Offset(1, 0));
        expect(metrics[1].extractPath(0, 25).getBounds(), const ui.Rect.fromLTRB(30, 0, 50, 5));
        expect(deletedMeasures, hasLength(2));

        // End of frame 2: both re-materialized SkContourMeasure handles are deleted.
        EnginePlatformDispatcher.instance.frameArena.collect();
        expect(deletedMeasures, hasLength(4));
        for (final measure in deletedMeasures) {
          expect(measure.isDeleted(), isTrue);
        }

        // Collecting again with no new accesses is a no-op.
        EnginePlatformDispatcher.instance.frameArena.collect();
        expect(deletedMeasures, hasLength(4));
      },
    );

    test(
      'dispose deletes SkContourMeasure and asserts on double-dispose and post-dispose access',
      () {
        final builder = CkPathBuilder()..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10));
        final CkPath ckPath = builder.build();
        final iter = CkContourMeasureIter(ckPath, false);
        addTearDown(() {
          iter.dispose();
          ckPath.dispose();
          builder.dispose();
        });

        expect(iter.moveNext(), isTrue);
        final CkContourMeasure measure = iter.current;
        final skDeletable = measure.skiaObject as SkDeletable;
        expect(measure.length, 40);
        expect(measure.isClosed, isTrue);
        expect(skDeletable.isDeleted(), isFalse);

        measure.dispose();
        expect(skDeletable.isDeleted(), isTrue);

        expect(() => measure.dispose(), throwsA(isA<AssertionError>()));
        expect(() => measure.extractPath(0, 5), throwsA(isA<AssertionError>()));
        expect(() => measure.getTangentForOffset(5), throwsA(isA<AssertionError>()));
        expect(() => measure.isClosed, throwsA(isA<AssertionError>()));
        expect(() => measure.length, throwsA(isA<AssertionError>()));
      },
    );

    test('dispose skips native delete when SkContourMeasure is already deleted', () {
      final List<SkDeletable> deletedMeasures = _spyOnContourMeasureDelete();
      final builder = CkPathBuilder()..addRect(const ui.Rect.fromLTRB(0, 0, 10, 10));
      final CkPath ckPath = builder.build();
      final iter = CkContourMeasureIter(ckPath, false);
      addTearDown(() {
        iter.dispose();
        ckPath.dispose();
        builder.dispose();
      });

      expect(iter.moveNext(), isTrue);
      final CkContourMeasure measure = iter.current;
      final skDeletable = measure.skiaObject as SkDeletable;

      skDeletable.delete();
      expect(skDeletable.isDeleted(), isTrue);
      expect(deletedMeasures, hasLength(1));

      measure.dispose();
      expect(deletedMeasures, hasLength(1));
      expect(() => measure.dispose(), throwsA(isA<AssertionError>()));
      expect(() => measure.extractPath(0, 5), throwsA(isA<AssertionError>()));
      expect(() => measure.getTangentForOffset(5), throwsA(isA<AssertionError>()));
      expect(() => measure.isClosed, throwsA(isA<AssertionError>()));
      expect(() => measure.length, throwsA(isA<AssertionError>()));
    });

    test('FrameArena.collect mid-iteration deletes active handles and resumes cleanly', () {
      EnginePlatformDispatcher.instance.frameArena.collect();
      addTearDown(EnginePlatformDispatcher.instance.frameArena.collect);
      final _AttachTrackingFinalizer finalizer = _spyOnUniqueRefFinalizer();
      final List<SkDeletable> deletedMeasures = _spyOnContourMeasureDelete();

      final path = ui.Path()
        ..addRect(const ui.Rect.fromLTRB(0, 0, 10, 20))
        ..addRect(const ui.Rect.fromLTRB(30, 0, 50, 20));
      final Iterator<ui.PathMetric> iterator = path.computeMetrics().iterator;

      expect(iterator.moveNext(), isTrue);
      final ui.PathMetric first = iterator.current;
      expect(first.length, 60);
      expect(deletedMeasures, isEmpty);

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(deletedMeasures, hasLength(1));
      expect(deletedMeasures.single.isDeleted(), isTrue);

      expect(iterator.moveNext(), isTrue);
      final ui.PathMetric second = iterator.current;
      expect(first.length, 60);
      expect(second.length, 80);
      expect(iterator.moveNext(), isFalse);
      expect(deletedMeasures, hasLength(1));

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(deletedMeasures, hasLength(3));
      for (final measure in deletedMeasures) {
        expect(measure.isDeleted(), isTrue);
      }
      expect(finalizer.attachedTargets, isEmpty);
    });

    test('empty and degenerate paths register zero finalizers and delete zero handles', () {
      EnginePlatformDispatcher.instance.frameArena.collect();
      addTearDown(EnginePlatformDispatcher.instance.frameArena.collect);
      final _AttachTrackingFinalizer finalizer = _spyOnUniqueRefFinalizer();
      final List<SkDeletable> deletedMeasures = _spyOnContourMeasureDelete();

      final emptyPath = ui.Path();
      expect(emptyPath.computeMetrics().toList(), isEmpty);

      final degeneratePath = ui.Path()..moveTo(10, 10);
      expect(degeneratePath.computeMetrics().toList(), isEmpty);

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(finalizer.attachedTargets, isEmpty);
      expect(deletedMeasures, isEmpty);
    });
  });
}
