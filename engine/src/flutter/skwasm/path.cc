// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/skwasm/export.h"
#include "flutter/skwasm/helpers.h"
#include "flutter/skwasm/live_objects.h"
#include "third_party/skia/include/core/SkPath.h"
#include "third_party/skia/include/core/SkPathBuilder.h"
#include "third_party/skia/include/core/SkString.h"
#include "third_party/skia/include/pathops/SkPathOps.h"
#include "third_party/skia/include/utils/SkParsePath.h"

SKWASM_EXPORT void path_dispose(SkPath* path) {
  Skwasm::live_path_count--;
  delete path;
}

SKWASM_EXPORT SkPathFillType path_getFillType(const SkPath* path) {
  return path->getFillType();
}

SKWASM_EXPORT bool path_contains(const SkPath* path, SkScalar x, SkScalar y) {
  return path->contains(x, y);
}

SKWASM_EXPORT void path_getBounds(const SkPath* path, SkRect* rect) {
  *rect = path->getBounds();
}

SKWASM_EXPORT SkString* path_getSvgString(const SkPath* path) {
  Skwasm::live_string_count++;
  return new SkString(SkParsePath::ToSVGString(*path));
}

SKWASM_EXPORT SkPathBuilder* pathBuilder_create() {
  Skwasm::live_path_builder_count++;
  return new SkPathBuilder();
}

SKWASM_EXPORT SkPathBuilder* pathBuilder_fromPath(const SkPath* path) {
  Skwasm::live_path_builder_count++;
  return new SkPathBuilder(*path);
}

SKWASM_EXPORT void pathBuilder_dispose(SkPathBuilder* builder) {
  Skwasm::live_path_builder_count--;
  delete builder;
}

SKWASM_EXPORT SkPath* pathBuilder_build(const SkPathBuilder* builder) {
  Skwasm::live_path_count++;
  return new SkPath(builder->snapshot());
}

SKWASM_EXPORT void pathBuilder_setFillType(SkPathBuilder* builder,
                                           SkPathFillType fill_type) {
  builder->setFillType(fill_type);
}

SKWASM_EXPORT SkPathFillType
pathBuilder_getFillType(const SkPathBuilder* builder) {
  return builder->fillType();
}

SKWASM_EXPORT void pathBuilder_moveTo(SkPathBuilder* builder,
                                      SkScalar x,
                                      SkScalar y) {
  builder->moveTo({x, y});
}

SKWASM_EXPORT void pathBuilder_relativeMoveTo(SkPathBuilder* builder,
                                              SkScalar x,
                                              SkScalar y) {
  builder->rMoveTo({x, y});
}

SKWASM_EXPORT void pathBuilder_lineTo(SkPathBuilder* builder,
                                      SkScalar x,
                                      SkScalar y) {
  builder->lineTo({x, y});
}

SKWASM_EXPORT void pathBuilder_relativeLineTo(SkPathBuilder* builder,
                                              SkScalar x,
                                              SkScalar y) {
  builder->rLineTo({x, y});
}

SKWASM_EXPORT void pathBuilder_quadraticBezierTo(SkPathBuilder* builder,
                                                 SkScalar x1,
                                                 SkScalar y1,
                                                 SkScalar x2,
                                                 SkScalar y2) {
  builder->quadTo({x1, y1}, {x2, y2});
}

SKWASM_EXPORT void pathBuilder_relativeQuadraticBezierTo(SkPathBuilder* builder,
                                                         SkScalar x1,
                                                         SkScalar y1,
                                                         SkScalar x2,
                                                         SkScalar y2) {
  builder->rQuadTo({x1, y1}, {x2, y2});
}

SKWASM_EXPORT void pathBuilder_cubicTo(SkPathBuilder* builder,
                                       SkScalar x1,
                                       SkScalar y1,
                                       SkScalar x2,
                                       SkScalar y2,
                                       SkScalar x3,
                                       SkScalar y3) {
  builder->cubicTo({x1, y1}, {x2, y2}, {x3, y3});
}

SKWASM_EXPORT void pathBuilder_relativeCubicTo(SkPathBuilder* builder,
                                               SkScalar x1,
                                               SkScalar y1,
                                               SkScalar x2,
                                               SkScalar y2,
                                               SkScalar x3,
                                               SkScalar y3) {
  builder->rCubicTo({x1, y1}, {x2, y2}, {x3, y3});
}

SKWASM_EXPORT void pathBuilder_conicTo(SkPathBuilder* builder,
                                       SkScalar x1,
                                       SkScalar y1,
                                       SkScalar x2,
                                       SkScalar y2,
                                       SkScalar w) {
  builder->conicTo({x1, y1}, {x2, y2}, w);
}

SKWASM_EXPORT void pathBuilder_relativeConicTo(SkPathBuilder* builder,
                                               SkScalar x1,
                                               SkScalar y1,
                                               SkScalar x2,
                                               SkScalar y2,
                                               SkScalar w) {
  builder->rConicTo({x1, y1}, {x2, y2}, w);
}

SKWASM_EXPORT void pathBuilder_arcToOval(SkPathBuilder* builder,
                                         const SkRect* rect,
                                         SkScalar start_angle,
                                         SkScalar sweep_angle,
                                         bool force_move_to) {
  builder->arcTo(*rect, start_angle, sweep_angle, force_move_to);
}

SKWASM_EXPORT void pathBuilder_arcToRotated(SkPathBuilder* builder,
                                            SkScalar rx,
                                            SkScalar ry,
                                            SkScalar x_axis_rotate,
                                            SkPathBuilder::ArcSize arc_size,
                                            SkPathDirection path_direction,
                                            SkScalar x,
                                            SkScalar y) {
  builder->arcTo({rx, ry}, x_axis_rotate, arc_size, path_direction, {x, y});
}

SKWASM_EXPORT void pathBuilder_relativeArcToRotated(
    SkPathBuilder* builder,
    SkScalar rx,
    SkScalar ry,
    SkScalar x_axis_rotate,
    SkPathBuilder::ArcSize arc_size,
    SkPathDirection path_direction,
    SkScalar x,
    SkScalar y) {
  builder->rArcTo({rx, ry}, x_axis_rotate, arc_size, path_direction, {x, y});
}

SKWASM_EXPORT void pathBuilder_addRect(SkPathBuilder* builder,
                                       const SkRect* rect) {
  builder->addRect(*rect);
}

SKWASM_EXPORT void pathBuilder_addOval(SkPathBuilder* builder,
                                       const SkRect* oval) {
  builder->addOval(*oval, SkPathDirection::kCW, 1);
}

SKWASM_EXPORT void pathBuilder_addArc(SkPathBuilder* builder,
                                      const SkRect* oval,
                                      SkScalar start_angle,
                                      SkScalar sweep_angle) {
  builder->addArc(*oval, start_angle, sweep_angle);
}

SKWASM_EXPORT void pathBuilder_addPolygon(SkPathBuilder* builder,
                                          const SkPoint* points,
                                          int count,
                                          bool close) {
  builder->addPolygon({points, count}, close);
}

SKWASM_EXPORT void pathBuilder_addRRect(SkPathBuilder* builder,
                                        const SkScalar* rrect_values) {
  builder->addRRect(Skwasm::CreateSkRRect(rrect_values), SkPathDirection::kCW);
}

SKWASM_EXPORT void pathBuilder_addPath(SkPathBuilder* builder,
                                       const SkPath* other,
                                       const SkScalar* matrix_33,
                                       SkPath::AddPathMode extend_path) {
  builder->addPath(*other, Skwasm::CreateSkMatrix(matrix_33), extend_path);
}

SKWASM_EXPORT void pathBuilder_close(SkPathBuilder* builder) {
  builder->close();
}

SKWASM_EXPORT void pathBuilder_reset(SkPathBuilder* builder) {
  builder->reset();
}

SKWASM_EXPORT bool pathBuilder_contains(const SkPathBuilder* builder,
                                        SkScalar x,
                                        SkScalar y) {
  return builder->contains({x, y});
}

SKWASM_EXPORT void pathBuilder_transform(SkPathBuilder* builder,
                                         const SkScalar* matrix_33) {
  builder->transform(Skwasm::CreateSkMatrix(matrix_33));
}

SKWASM_EXPORT void pathBuilder_getBounds(const SkPathBuilder* builder,
                                         SkRect* rect) {
  *rect = builder->computeFiniteBounds().value_or(SkRect());
}

SKWASM_EXPORT SkPathBuilder* pathBuilder_combine(SkPathOp operation,
                                                 const SkPath* path1,
                                                 const SkPath* path2) {
  if (auto result = Op(*path1, *path2, operation)) {
    Skwasm::live_path_builder_count++;
    return new SkPathBuilder(result.value());
  } else {
    return nullptr;
  }
}
