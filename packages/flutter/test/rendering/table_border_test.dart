// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TableBorder constructor', () {
    const border1 = TableBorder(
      left: BorderSide(),
      right: BorderSide(color: Color(0xFF00FF00)),
      verticalInside: BorderSide(),
    );
    expect(border1.top, BorderSide.none);
    expect(border1.right, const BorderSide(color: Color(0xFF00FF00)));
    expect(border1.bottom, BorderSide.none);
    expect(border1.left, const BorderSide());
    expect(border1.horizontalInside, BorderSide.none);
    expect(border1.verticalInside, const BorderSide());
    expect(border1.dimensions, const EdgeInsets.symmetric(horizontal: 1.0));
    expect(border1.isUniform, isFalse);
    expect(
      border1.scale(2.0),
      const TableBorder(
        left: BorderSide(width: 2.0),
        right: BorderSide(width: 2.0, color: Color(0xFF00FF00)),
        verticalInside: BorderSide(width: 2.0),
      ),
    );
  });

  test('TableBorder.all constructor', () {
    final border2 = TableBorder.all(width: 2.0, color: const Color(0xFF00FFFF));
    expect(border2.top, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.right, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.bottom, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.left, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.horizontalInside, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.verticalInside, const BorderSide(width: 2.0, color: Color(0xFF00FFFF)));
    expect(border2.dimensions, const EdgeInsets.symmetric(horizontal: 2.0, vertical: 2.0));
    expect(border2.isUniform, isTrue);
    expect(border2.scale(0.5), TableBorder.all(color: const Color(0xFF00FFFF)));
  });

  test('TableBorder.symmetric constructor', () {
    const border3 = TableBorder.symmetric(
      inside: BorderSide(width: 3.0),
      outside: BorderSide(color: Color(0xFFFF0000)),
    );
    expect(border3.top, const BorderSide(color: Color(0xFFFF0000)));
    expect(border3.right, const BorderSide(color: Color(0xFFFF0000)));
    expect(border3.bottom, const BorderSide(color: Color(0xFFFF0000)));
    expect(border3.left, const BorderSide(color: Color(0xFFFF0000)));
    expect(border3.horizontalInside, const BorderSide(width: 3.0));
    expect(border3.verticalInside, const BorderSide(width: 3.0));
    expect(border3.dimensions, const EdgeInsets.symmetric(horizontal: 1.0, vertical: 1.0));
    expect(border3.isUniform, isFalse);
    expect(
      border3.scale(0.0),
      const TableBorder.symmetric(
        outside: BorderSide(width: 0.0, color: Color(0xFFFF0000), style: BorderStyle.none),
      ),
    );
  });

  test('TableBorder.scale scales borderRadius', () {
    final border = TableBorder.all(borderRadius: const BorderRadius.all(Radius.circular(8.0)));
    expect(border.scale(0.5).borderRadius, const BorderRadius.all(Radius.circular(4.0)));
  });

  test('TableBorder.lerp interpolates borderRadius', () {
    final a = TableBorder.all(borderRadius: const BorderRadius.all(Radius.circular(4.0)));
    final b = TableBorder.all(borderRadius: const BorderRadius.all(Radius.circular(12.0)));
    expect(TableBorder.lerp(a, b, 0.5)!.borderRadius, const BorderRadius.all(Radius.circular(8.0)));
    expect(
      TableBorder.lerp(null, b, 0.25)!.borderRadius,
      const BorderRadius.all(Radius.circular(3.0)),
    );
    expect(
      TableBorder.lerp(a, null, 0.25)!.borderRadius,
      const BorderRadius.all(Radius.circular(3.0)),
    );
  });

  test('TableBorder.lerp', () {
    const side1 = BorderSide(color: Color(0x00000001));
    const side2 = BorderSide(width: 2.0, color: Color(0x00000002));
    const side3 = BorderSide(width: 3.0, color: Color(0x00000003));
    const side4 = BorderSide(width: 4.0, color: Color(0x00000004));
    const side5 = BorderSide(width: 5.0, color: Color(0x00000005));
    const side6 = BorderSide(width: 6.0, color: Color(0x00000006));
    const tableA = TableBorder(
      top: side1,
      right: side2,
      bottom: side3,
      left: side4,
      horizontalInside: side5,
      verticalInside: side6,
    );
    expect(tableA.isUniform, isFalse);
    expect(tableA.dimensions, const EdgeInsets.fromLTRB(4.0, 1.0, 2.0, 3.0));
    final tableB = TableBorder(
      top: side1.scale(2.0),
      right: side2.scale(2.0),
      bottom: side3.scale(2.0),
      left: side4.scale(2.0),
      horizontalInside: side5.scale(2.0),
      verticalInside: side6.scale(2.0),
    );
    expect(tableB.isUniform, isFalse);
    expect(tableB.dimensions, const EdgeInsets.fromLTRB(4.0, 1.0, 2.0, 3.0) * 2.0);
    final tableC = TableBorder(
      top: side1.scale(3.0),
      right: side2.scale(3.0),
      bottom: side3.scale(3.0),
      left: side4.scale(3.0),
      horizontalInside: side5.scale(3.0),
      verticalInside: side6.scale(3.0),
    );
    expect(tableC.isUniform, isFalse);
    expect(tableC.dimensions, const EdgeInsets.fromLTRB(4.0, 1.0, 2.0, 3.0) * 3.0);
    expect(TableBorder.lerp(tableA, tableC, 0.5), tableB);
    expect(TableBorder.lerp(tableA, tableB, 2.0), tableC);
    expect(TableBorder.lerp(tableB, tableC, -1.0), tableA);
    expect(TableBorder.lerp(tableA, tableC, 0.9195)!.isUniform, isFalse);
    expect(
      TableBorder.lerp(tableA, tableC, 0.9195)!.dimensions,
      EdgeInsets.lerp(tableA.dimensions, tableC.dimensions, 0.9195),
    );
  });

  test('TableBorder.lerp identical a,b', () {
    expect(TableBorder.lerp(null, null, 0), null);
    const border = TableBorder();
    expect(identical(TableBorder.lerp(border, border, 0.5), border), true);
  });

  test('TableBorder.lerp with nulls', () {
    final table2 = TableBorder.all(width: 2.0);
    final table1 = TableBorder.all();
    expect(TableBorder.lerp(table2, null, 0.5), table1);
    expect(TableBorder.lerp(null, table2, 0.5), table1);
    expect(TableBorder.lerp(null, null, 0.5), null);
  });

  test('TableBorder equality and hashCode', () {
    expect(const TableBorder(), isNot(1.0));
    expect(
      const TableBorder().hashCode,
      isNot(const TableBorder(top: BorderSide(width: 0.0)).hashCode),
    );
  });

  test('TableBorder toString', () {
    final none = BorderSide.none.toString();
    final zeroRadius = BorderRadius.zero.toString();
    expect(
      const TableBorder().toString(),
      'TableBorder($none, $none, $none, $none, $none, $none, $zeroRadius)',
    );
  });

  test('TableBorder.all with a borderRadius', () {
    final tableA = TableBorder.all(borderRadius: const BorderRadius.all(Radius.circular(8.0)));
    expect(tableA.borderRadius, const BorderRadius.all(Radius.circular(8.0)));
  });

  test('TableBorder outer border uniformity', () {
    const uniformOuter = TableBorder(
      top: BorderSide(width: 2.0),
      right: BorderSide(width: 2.0),
      bottom: BorderSide(width: 2.0),
      left: BorderSide(width: 2.0),
      horizontalInside: BorderSide(color: Color(0xFF0000FF)),
      verticalInside: BorderSide(color: Color(0xFF0000FF)),
    );

    expect(uniformOuter.isUniform, isFalse);

    final BorderSide topSide = uniformOuter.top;
    expect(uniformOuter.right, equals(topSide));
    expect(uniformOuter.bottom, equals(topSide));
    expect(uniformOuter.left, equals(topSide));

    const nonUniformOuter = TableBorder(
      top: BorderSide(width: 2.0),
      right: BorderSide(color: Color(0xFF00FF00), width: 2.0),
      bottom: BorderSide(width: 2.0),
      left: BorderSide(width: 2.0),
    );

    expect(nonUniformOuter.right, isNot(equals(nonUniformOuter.top)));
  });

  // Regression test for https://github.com/flutter/flutter/issues/168801.
  test('TableBorder without a left side paints rounded corners', () {
    const side = BorderSide(color: Color(0xFF9E9E9E));
    const border = TableBorder(
      right: side,
      top: side,
      bottom: side,
      verticalInside: side,
      horizontalInside: side,
      borderRadius: BorderRadius.only(
        topRight: Radius.circular(16.0),
        bottomRight: Radius.circular(16.0),
      ),
    );
    const rect = Rect.fromLTWH(0.0, 0.0, 300.0, 200.0);

    expect(
      (Canvas canvas) => border.paint(
        canvas,
        rect,
        rows: const <double>[50.0, 100.0, 150.0],
        columns: const <double>[100.0, 200.0],
      ),
      paints
        ..path(color: side.color)
        ..path(color: side.color)
        ..drrect(
          color: side.color,
          outer: RRect.fromRectAndCorners(
            rect,
            topRight: const Radius.circular(16.0),
            bottomRight: const Radius.circular(16.0),
          ),
          inner: RRect.fromLTRBAndCorners(
            0.0,
            1.0,
            299.0,
            199.0,
            topRight: const Radius.circular(15.0),
            bottomRight: const Radius.circular(15.0),
          ),
        ),
    );
  });

  test('TableBorder with non-uniform widths and a shared color paints rounded corners', () {
    const color = Color(0xFF0000FF);
    const border = TableBorder(
      top: BorderSide(width: 4.0, color: color),
      right: BorderSide(color: color),
      bottom: BorderSide(width: 2.0, color: color),
      left: BorderSide(width: 3.0, color: color),
      borderRadius: BorderRadius.all(Radius.circular(8.0)),
    );
    const rect = Rect.fromLTWH(0.0, 0.0, 100.0, 50.0);

    expect(
      (Canvas canvas) =>
          border.paint(canvas, rect, rows: const <double>[], columns: const <double>[]),
      paints..drrect(
        color: color,
        outer: RRect.fromRectAndRadius(rect, const Radius.circular(8.0)),
        inner: RRect.fromLTRBAndCorners(
          3.0,
          4.0,
          99.0,
          48.0,
          topLeft: const Radius.elliptical(5.0, 4.0),
          topRight: const Radius.elliptical(7.0, 4.0),
          bottomRight: const Radius.elliptical(7.0, 6.0),
          bottomLeft: const Radius.elliptical(5.0, 6.0),
        ),
      ),
    );
  });

  test('TableBorder with uniform sides paints rounded corners', () {
    final border = TableBorder.all(
      color: const Color(0xFF00FF00),
      width: 2.0,
      borderRadius: const BorderRadius.all(Radius.circular(8.0)),
    );
    const rect = Rect.fromLTWH(0.0, 0.0, 100.0, 50.0);

    expect(
      (Canvas canvas) =>
          border.paint(canvas, rect, rows: const <double>[], columns: const <double>[]),
      paints..drrect(
        color: const Color(0xFF00FF00),
        outer: RRect.fromRectAndRadius(rect, const Radius.circular(8.0)),
        inner: RRect.fromLTRBR(2.0, 2.0, 98.0, 48.0, const Radius.circular(6.0)),
      ),
    );
  });

  test('TableBorder with uniform outer sides and different inner sides paints rounded corners', () {
    const outerColor = Color(0xFF00FF00);
    const border = TableBorder.symmetric(
      outside: BorderSide(color: outerColor, width: 2.0),
      inside: BorderSide(color: Color(0xFFFF0000)),
      borderRadius: BorderRadius.all(Radius.circular(8.0)),
    );
    const rect = Rect.fromLTWH(0.0, 0.0, 100.0, 50.0);

    expect(border.isUniform, isFalse);
    expect(
      (Canvas canvas) =>
          border.paint(canvas, rect, rows: const <double>[25.0], columns: const <double>[]),
      paints
        ..path(color: const Color(0xFFFF0000))
        ..drrect(
          color: outerColor,
          outer: RRect.fromRectAndRadius(rect, const Radius.circular(8.0)),
          inner: RRect.fromLTRBR(2.0, 2.0, 98.0, 48.0, const Radius.circular(6.0)),
        ),
    );
  });

  test('TableBorder with differing outer colors ignores borderRadius', () {
    const border = TableBorder(
      top: BorderSide(color: Color(0xFF0000FF)),
      right: BorderSide(color: Color(0xFF00FF00)),
      bottom: BorderSide(color: Color(0xFF0000FF)),
      left: BorderSide(color: Color(0xFF0000FF)),
      borderRadius: BorderRadius.all(Radius.circular(8.0)),
    );
    void paintBorder(Canvas canvas) => border.paint(
      canvas,
      const Rect.fromLTWH(0.0, 0.0, 100.0, 50.0),
      rows: const <double>[],
      columns: const <double>[],
    );

    expect(paintBorder, paintsExactlyCountTimes(#drawDRRect, 0));
    expect(paintBorder, paintsExactlyCountTimes(#drawPath, 4));
  });
}
