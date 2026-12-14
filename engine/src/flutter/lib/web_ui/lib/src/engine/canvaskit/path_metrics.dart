// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

class CkContourMeasureIter implements BackendPathMetricIterator {
  CkContourMeasureIter(this._path, bool forceClosed)
    : skiaObject = SkContourMeasureIter(_path.skiaObject, forceClosed, 1.0);

  @override
  void dispose() {
    skiaObject.delete();
  }

  final CkPath _path;

  final SkContourMeasureIter skiaObject;

  @override
  CkContourMeasure get current {
    final CkContourMeasure? currentMetric = _current;
    if (currentMetric == null) {
      throw RangeError(
        'PathMetricIterator is not pointing to a PathMetric. This can happen in two situations:\n'
        '- The iteration has not started yet. If so, call "moveNext" to start iteration.\n'
        '- The iterator ran out of elements. If so, check that "moveNext" returns true prior to calling "current".',
      );
    }
    return currentMetric;
  }

  CkContourMeasure? _current;

  @override
  bool moveNext() {
    final SkContourMeasure? skContourMeasure = skiaObject.next();
    if (skContourMeasure == null) {
      _current = null;
      return false;
    }

    _current = CkContourMeasure(_path.fillType, skContourMeasure);
    return true;
  }
}

/// The CanvasKit [BackendPathMetric], wrapping an [SkContourMeasure].
///
/// Owned by [EnginePathMetricIterator] and disposed when
/// [EnginePlatformDispatcher.frameArena] collects at the end of the frame.
class CkContourMeasure implements BackendPathMetric {
  /// Wraps [skiaObject] for a path with the given fill type.
  ///
  /// This instance owns [skiaObject] and deletes it in [dispose].
  CkContourMeasure(this._fillType, this.skiaObject);

  final ui.PathFillType _fillType;

  /// The underlying CanvasKit contour measure.
  final SkContourMeasure skiaObject;

  bool _isDisposed = false;

  @override
  void dispose() {
    assert(!_isDisposed, 'CkContourMeasure has already been disposed.');
    // SkContourMeasure does not implement SkDeletable in canvaskit_api.dart;
    // guard against deleting an already-deleted Embind handle.
    if (!(skiaObject as SkDeletable).isDeleted()) {
      skiaObject.delete();
    }
    _isDisposed = true;
  }

  @override
  CkPathBuilder extractPath(double start, double end, {bool startWithMoveTo = true}) {
    assert(!_isDisposed, 'Cannot use a disposed CkContourMeasure.');
    // `getSegment` allocates a new WASM-heap SkPath; `CkPathBuilder.fromSkPath`
    // copies its geometry into a new SkPathBuilder without taking ownership.
    final SkPath skPath = skiaObject.getSegment(start, end, startWithMoveTo);
    try {
      return CkPathBuilder.fromSkPath(skPath, _fillType);
    } finally {
      skPath.delete();
    }
  }

  @override
  ui.Tangent getTangentForOffset(double distance) {
    assert(!_isDisposed, 'Cannot use a disposed CkContourMeasure.');
    final Float32List posTan = skiaObject.getPosTan(distance);
    return ui.Tangent(ui.Offset(posTan[0], posTan[1]), ui.Offset(posTan[2], posTan[3]));
  }

  @override
  bool get isClosed {
    assert(!_isDisposed, 'Cannot use a disposed CkContourMeasure.');
    return skiaObject.isClosed();
  }

  @override
  double get length {
    assert(!_isDisposed, 'Cannot use a disposed CkContourMeasure.');
    return skiaObject.length();
  }
}

class CkPathMetricIteratorEmpty implements BackendPathMetricIterator {
  const CkPathMetricIteratorEmpty();

  @override
  CkContourMeasure get current {
    throw RangeError('PathMetric iterator is empty.');
  }

  @override
  bool moveNext() {
    return false;
  }

  @override
  void dispose() {}
}
