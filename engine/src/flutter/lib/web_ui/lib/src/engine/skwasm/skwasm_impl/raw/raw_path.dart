// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@DefaultAsset('skwasm')
library skwasm_impl;

import 'dart:ffi';

import 'package:ui/src/engine/skwasm/skwasm_impl.dart';

final class RawPath extends Opaque {}

typedef PathHandle = Pointer<RawPath>;

final class RawPathBuilder extends Opaque {}

typedef PathBuilderHandle = Pointer<RawPathBuilder>;

@Native<Void Function(PathHandle)>(symbol: 'path_dispose', isLeaf: true)
external void pathDispose(PathHandle path);

@Native<Int Function(PathHandle)>(symbol: 'path_getFillType', isLeaf: true)
external int pathGetFillType(PathHandle path);

@Native<Bool Function(PathHandle, Float, Float)>(symbol: 'path_contains', isLeaf: true)
external bool pathContains(PathHandle path, double x, double y);

@Native<Void Function(PathHandle, RawRect)>(symbol: 'path_getBounds', isLeaf: true)
external void pathGetBounds(PathHandle path, RawRect outRect);

@Native<SkStringHandle Function(PathHandle)>(symbol: 'path_getSvgString', isLeaf: true)
external SkStringHandle pathGetSvgString(PathHandle path);

@Native<PathBuilderHandle Function()>(symbol: 'pathBuilder_create', isLeaf: true)
external PathBuilderHandle pathBuilderCreate();

@Native<PathBuilderHandle Function(PathHandle)>(symbol: 'pathBuilder_fromPath', isLeaf: true)
external PathBuilderHandle pathBuilderFromPath(PathHandle path);

@Native<Void Function(PathBuilderHandle)>(symbol: 'pathBuilder_dispose', isLeaf: true)
external void pathBuilderDispose(PathBuilderHandle builder);

@Native<PathHandle Function(PathBuilderHandle)>(symbol: 'pathBuilder_build', isLeaf: true)
external PathHandle pathBuilderBuild(PathBuilderHandle builder);

@Native<Void Function(PathBuilderHandle, Int)>(symbol: 'pathBuilder_setFillType', isLeaf: true)
external void pathBuilderSetFillType(PathBuilderHandle builder, int fillType);

@Native<Int Function(PathBuilderHandle)>(symbol: 'pathBuilder_getFillType', isLeaf: true)
external int pathBuilderGetFillType(PathBuilderHandle builder);

@Native<Void Function(PathBuilderHandle, Float, Float)>(symbol: 'pathBuilder_moveTo', isLeaf: true)
external void pathBuilderMoveTo(PathBuilderHandle builder, double x, double y);

@Native<Void Function(PathBuilderHandle, Float, Float)>(
  symbol: 'pathBuilder_relativeMoveTo',
  isLeaf: true,
)
external void pathBuilderRelativeMoveTo(PathBuilderHandle builder, double x, double y);

@Native<Void Function(PathBuilderHandle, Float, Float)>(symbol: 'pathBuilder_lineTo', isLeaf: true)
external void pathBuilderLineTo(PathBuilderHandle builder, double x, double y);

@Native<Void Function(PathBuilderHandle, Float, Float)>(
  symbol: 'pathBuilder_relativeLineTo',
  isLeaf: true,
)
external void pathBuilderRelativeLineTo(PathBuilderHandle builder, double x, double y);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_quadraticBezierTo',
  isLeaf: true,
)
external void pathBuilderQuadraticBezierTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_relativeQuadraticBezierTo',
  isLeaf: true,
)
external void pathBuilderRelativeQuadraticBezierTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_cubicTo',
  isLeaf: true,
)
external void pathBuilderCubicTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
  double x3,
  double y3,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_relativeCubicTo',
  isLeaf: true,
)
external void pathBuilderRelativeCubicTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
  double x3,
  double y3,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_conicTo',
  isLeaf: true,
)
external void pathBuilderConicTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
  double w,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Float, Float)>(
  symbol: 'pathBuilder_relativeConicTo',
  isLeaf: true,
)
external void pathBuilderRelativeConicTo(
  PathBuilderHandle builder,
  double x1,
  double y1,
  double x2,
  double y2,
  double w,
);

@Native<Void Function(PathBuilderHandle, RawRect, Float, Float, Bool)>(
  symbol: 'pathBuilder_arcToOval',
  isLeaf: true,
)
external void pathBuilderArcToOval(
  PathBuilderHandle builder,
  RawRect rect,
  double startAngle,
  double sweepAngle,
  bool forceMoveTo,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Int, Int, Float, Float)>(
  symbol: 'pathBuilder_arcToRotated',
  isLeaf: true,
)
external void pathBuilderArcToRotated(
  PathBuilderHandle builder,
  double rx,
  double ry,
  double xAxisRotate,
  int arcSize,
  int pathDirection,
  double x,
  double y,
);

@Native<Void Function(PathBuilderHandle, Float, Float, Float, Int, Int, Float, Float)>(
  symbol: 'pathBuilder_relativeArcToRotated',
  isLeaf: true,
)
external void pathBuilderRelativeArcToRotated(
  PathBuilderHandle builder,
  double rx,
  double ry,
  double xAxisRotate,
  int arcSize,
  int pathDirection,
  double x,
  double y,
);

@Native<Void Function(PathBuilderHandle, RawRect)>(symbol: 'pathBuilder_addRect', isLeaf: true)
external void pathBuilderAddRect(PathBuilderHandle builder, RawRect rect);

@Native<Void Function(PathBuilderHandle, RawRect)>(symbol: 'pathBuilder_addOval', isLeaf: true)
external void pathBuilderAddOval(PathBuilderHandle builder, RawRect oval);

@Native<Void Function(PathBuilderHandle, RawRect, Float, Float)>(
  symbol: 'pathBuilder_addArc',
  isLeaf: true,
)
external void pathBuilderAddArc(
  PathBuilderHandle builder,
  RawRect ovalRect,
  double startAngleDegrees,
  double sweepAngleDegrees,
);

@Native<Void Function(PathBuilderHandle, RawPointArray, Int, Bool)>(
  symbol: 'pathBuilder_addPolygon',
  isLeaf: true,
)
external void pathBuilderAddPolygon(
  PathBuilderHandle builder,
  RawPointArray points,
  int pointCount,
  bool close,
);

@Native<Void Function(PathBuilderHandle, RawRRect)>(symbol: 'pathBuilder_addRRect', isLeaf: true)
external void pathBuilderAddRRect(PathBuilderHandle builder, RawRRect rrectValues);

@Native<Void Function(PathBuilderHandle, PathHandle, RawMatrix33, Bool)>(
  symbol: 'pathBuilder_addPath',
  isLeaf: true,
)
external void pathBuilderAddPath(
  PathBuilderHandle builder,
  PathHandle other,
  RawMatrix33 matrix33,
  bool extendPath,
);

@Native<Void Function(PathBuilderHandle)>(symbol: 'pathBuilder_close', isLeaf: true)
external void pathBuilderClose(PathBuilderHandle builder);

@Native<Void Function(PathBuilderHandle)>(symbol: 'pathBuilder_reset', isLeaf: true)
external void pathBuilderReset(PathBuilderHandle builder);

@Native<Bool Function(PathBuilderHandle, Float, Float)>(
  symbol: 'pathBuilder_contains',
  isLeaf: true,
)
external bool pathBuilderContains(PathBuilderHandle builder, double x, double y);

@Native<Void Function(PathBuilderHandle, RawMatrix33)>(
  symbol: 'pathBuilder_transform',
  isLeaf: true,
)
external void pathBuilderTransform(PathBuilderHandle builder, RawMatrix33 matrix33);

@Native<Void Function(PathBuilderHandle, RawRect)>(symbol: 'pathBuilder_getBounds', isLeaf: true)
external void pathBuilderGetBounds(PathBuilderHandle builder, RawRect outRect);

@Native<PathBuilderHandle Function(Int, PathHandle, PathHandle)>(
  symbol: 'pathBuilder_combine',
  isLeaf: true,
)
external PathBuilderHandle pathBuilderCombine(int operation, PathHandle path1, PathHandle path2);
