// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

enum PathDirection { clockwise, counterClockwise }

enum PathArcSize { small, large }

class SkwasmPath implements BackendPath {
  SkwasmPath.fromHandle(this.handle);

  final PathHandle handle;
  bool _isDisposed = false;

  @override
  void dispose() {
    assert(!_isDisposed, 'SkwasmPath has already been disposed.');
    if (!_isDisposed) {
      pathDispose(handle);
      _isDisposed = true;
    }
  }

  bool contains(ui.Offset point) => pathContains(handle, point.dx, point.dy);
  ui.PathFillType get fillType => ui.PathFillType.values[pathGetFillType(handle)];

  @override
  ui.Rect getBounds() {
    return withStackScope((StackScope s) {
      final Pointer<Float> rectBuffer = s.allocFloatArray(4);
      pathGetBounds(handle, rectBuffer);
      return s.convertRectFromNative(rectBuffer);
    });
  }

  @override
  SkwasmPathMetricIterator computeMetrics({bool forceClosed = false}) {
    return SkwasmPathMetricIterator(this, forceClosed);
  }

  @override
  String toSvgString() {
    final SkStringHandle skString = pathGetSvgString(handle);
    final String svgString = skStringToDartString(skString);
    skStringFree(skString);
    return svgString;
  }
}

class SkwasmPathBuilder implements BackendPathBuilder {
  factory SkwasmPathBuilder() {
    return SkwasmPathBuilder.fromHandle(pathBuilderCreate());
  }

  factory SkwasmPathBuilder.from(SkwasmPath source) {
    return SkwasmPathBuilder.fromHandle(pathBuilderFromPath(source.handle));
  }

  SkwasmPathBuilder.fromHandle(this.handle);

  final PathBuilderHandle handle;
  bool _isDisposed = false;

  @override
  SkwasmPath build() {
    assert(!_isDisposed, 'SkwasmPathBuilder has been disposed.');
    return SkwasmPath.fromHandle(pathBuilderBuild(handle));
  }

  @override
  void dispose() {
    assert(!_isDisposed, 'SkwasmPathBuilder has already been disposed.');
    if (!_isDisposed) {
      pathBuilderDispose(handle);
      _isDisposed = true;
    }
  }

  @override
  ui.PathFillType get fillType => ui.PathFillType.values[pathBuilderGetFillType(handle)];

  @override
  set fillType(ui.PathFillType fillType) => pathBuilderSetFillType(handle, fillType.index);

  @override
  void moveTo(double x, double y) => pathBuilderMoveTo(handle, x, y);

  @override
  void relativeMoveTo(double dx, double dy) => pathBuilderRelativeMoveTo(handle, dx, dy);

  @override
  void lineTo(double x, double y) => pathBuilderLineTo(handle, x, y);

  @override
  void relativeLineTo(double dx, double dy) => pathBuilderRelativeLineTo(handle, dx, dy);

  @override
  void quadraticBezierTo(double x1, double y1, double x2, double y2) =>
      pathBuilderQuadraticBezierTo(handle, x1, y1, x2, y2);

  @override
  void relativeQuadraticBezierTo(double x1, double y1, double x2, double y2) =>
      pathBuilderRelativeQuadraticBezierTo(handle, x1, y1, x2, y2);

  @override
  void cubicTo(double x1, double y1, double x2, double y2, double x3, double y3) =>
      pathBuilderCubicTo(handle, x1, y1, x2, y2, x3, y3);

  @override
  void relativeCubicTo(double x1, double y1, double x2, double y2, double x3, double y3) =>
      pathBuilderRelativeCubicTo(handle, x1, y1, x2, y2, x3, y3);

  @override
  void conicTo(double x1, double y1, double x2, double y2, double w) =>
      pathBuilderConicTo(handle, x1, y1, x2, y2, w);

  @override
  void relativeConicTo(double x1, double y1, double x2, double y2, double w) =>
      pathBuilderRelativeConicTo(handle, x1, y1, x2, y2, w);

  @override
  void arcTo(ui.Rect rect, double startAngle, double sweepAngle, bool forceMoveTo) {
    withStackScope((StackScope s) {
      pathBuilderArcToOval(
        handle,
        s.convertRectToNative(rect),
        ui.toDegrees(startAngle),
        ui.toDegrees(sweepAngle),
        forceMoveTo,
      );
    });
  }

  @override
  void arcToPoint(
    ui.Offset arcEnd, {
    ui.Radius radius = ui.Radius.zero,
    double rotation = 0.0,
    bool largeArc = false,
    bool clockwise = true,
  }) {
    final PathArcSize arcSize = largeArc ? PathArcSize.large : PathArcSize.small;
    final PathDirection pathDirection = clockwise
        ? PathDirection.clockwise
        : PathDirection.counterClockwise;
    pathBuilderArcToRotated(
      handle,
      radius.x,
      radius.y,
      ui.toDegrees(rotation),
      arcSize.index,
      pathDirection.index,
      arcEnd.dx,
      arcEnd.dy,
    );
  }

  @override
  void relativeArcToPoint(
    ui.Offset arcEndDelta, {
    ui.Radius radius = ui.Radius.zero,
    double rotation = 0.0,
    bool largeArc = false,
    bool clockwise = true,
  }) {
    final PathArcSize arcSize = largeArc ? PathArcSize.large : PathArcSize.small;
    final PathDirection pathDirection = clockwise
        ? PathDirection.clockwise
        : PathDirection.counterClockwise;
    pathBuilderRelativeArcToRotated(
      handle,
      radius.x,
      radius.y,
      ui.toDegrees(rotation),
      arcSize.index,
      pathDirection.index,
      arcEndDelta.dx,
      arcEndDelta.dy,
    );
  }

  @override
  void addRect(ui.Rect rect) {
    withStackScope((StackScope s) {
      pathBuilderAddRect(handle, s.convertRectToNative(rect));
    });
  }

  @override
  void addOval(ui.Rect rect) {
    withStackScope((StackScope s) {
      pathBuilderAddOval(handle, s.convertRectToNative(rect));
    });
  }

  @override
  void addArc(ui.Rect rect, double startAngle, double sweepAngle) {
    withStackScope((StackScope s) {
      pathBuilderAddArc(
        handle,
        s.convertRectToNative(rect),
        ui.toDegrees(startAngle),
        ui.toDegrees(sweepAngle),
      );
    });
  }

  @override
  void addPolygon(List<ui.Offset> points, bool close) {
    withStackScope((StackScope s) {
      pathBuilderAddPolygon(handle, s.convertPointArrayToNative(points), points.length, close);
    });
  }

  @override
  void addRRect(ui.RRect rrect) {
    withStackScope((StackScope s) {
      pathBuilderAddRRect(handle, s.convertRRectToNative(rrect));
    });
  }

  @override
  void addRSuperellipse(ui.RSuperellipse rsuperellipse) {
    final (ui.Path path, ui.Offset offset) = rsuperellipse.toPathOffset();
    addPath((path as EnginePath).backendPath, offset);
  }

  @override
  void addPath(BackendPath path, ui.Offset offset, {Float64List? matrix4}) {
    _addPath(path, offset, false, matrix4: matrix4);
  }

  @override
  void extendWithPath(BackendPath path, ui.Offset offset, {Float64List? matrix4}) {
    _addPath(path, offset, true, matrix4: matrix4);
  }

  void _addPath(BackendPath path, ui.Offset offset, bool extend, {Float64List? matrix4}) {
    assert(path is SkwasmPath);
    withStackScope((StackScope s) {
      final Pointer<Float> convertedMatrix = s.convertMatrix4toSkMatrix(
        matrix4 ?? Matrix4.identity().toFloat64(),
      );
      convertedMatrix[2] += offset.dx;
      convertedMatrix[5] += offset.dy;
      pathBuilderAddPath(handle, (path as SkwasmPath).handle, convertedMatrix, extend);
    });
  }

  @override
  void close() => pathBuilderClose(handle);

  @override
  void reset() => pathBuilderReset(handle);

  @override
  bool contains(ui.Offset point) => pathBuilderContains(handle, point.dx, point.dy);

  @override
  void shiftInPlace(ui.Offset offset) {
    transformInPlace(Matrix4.translationValues(offset.dx, offset.dy, 0.0).toFloat64());
  }

  @override
  void transformInPlace(Float64List matrix4) {
    return withStackScope((StackScope s) {
      pathBuilderTransform(handle, s.convertMatrix4toSkMatrix(matrix4));
    });
  }

  @override
  ui.Rect getBounds() {
    return withStackScope((StackScope s) {
      final Pointer<Float> rectBuffer = s.allocFloatArray(4);
      pathBuilderGetBounds(handle, rectBuffer);
      return s.convertRectFromNative(rectBuffer);
    });
  }

  static SkwasmPathBuilder combine(
    ui.PathOperation operation,
    SkwasmPath path1,
    SkwasmPath path2,
  ) =>
      SkwasmPathBuilder.fromHandle(pathBuilderCombine(operation.index, path1.handle, path2.handle));
}

class SkwasmPathConstructors implements BackendPathConstructors {
  @override
  SkwasmPathBuilder createNew() => SkwasmPathBuilder();

  @override
  BackendPathBuilder fromPath(BackendPath path) => SkwasmPathBuilder.from(path as SkwasmPath);

  @override
  SkwasmPathBuilder combinePaths(ui.PathOperation operation, BackendPath path1, BackendPath path2) {
    return SkwasmPathBuilder.combine(operation, path1 as SkwasmPath, path2 as SkwasmPath);
  }
}
