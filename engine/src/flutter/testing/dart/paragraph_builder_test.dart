// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:test/test.dart';

void main() {
  test('Should be able to build and layout a paragraph', () {
    final builder = ParagraphBuilder(ParagraphStyle());
    builder.addText('Hello');
    final Paragraph paragraph = builder.build();
    expect(paragraph, isNotNull);

    paragraph.layout(const ParagraphConstraints(width: 800.0));
    expect(paragraph.width, isNonZero);
    expect(paragraph.height, isNonZero);
  });

  test('PushStyle should not segfault after build()', () {
    final paragraphBuilder = ParagraphBuilder(ParagraphStyle());
    paragraphBuilder.build();
    expect(() {
      paragraphBuilder.pushStyle(TextStyle());
    }, throwsStateError);
  });

  test('GetRectsForRange smoke test', () {
    final builder = ParagraphBuilder(ParagraphStyle());
    builder.addText('Hello');
    final Paragraph paragraph = builder.build();
    expect(paragraph, isNotNull);

    paragraph.layout(const ParagraphConstraints(width: 800.0));
    expect(paragraph.width, isNonZero);
    expect(paragraph.height, isNonZero);

    final List<TextBox> boxes = paragraph.getBoxesForRange(0, 3);
    expect(boxes.length, 1);
    expect(boxes.first.left, 0.0);
    expect(boxes.first.top, 0.0);
    expect(boxes.first.right, 42.0);
    expect(boxes.first.bottom, 14.0);
    expect(boxes.first.direction, TextDirection.ltr);
  });

  test('LineMetrics smoke test', () {
    final builder = ParagraphBuilder(ParagraphStyle());
    builder.addText('Hello');
    final Paragraph paragraph = builder.build();
    expect(paragraph, isNotNull);

    paragraph.layout(const ParagraphConstraints(width: 800.0));
    expect(paragraph.width, isNonZero);
    expect(paragraph.height, isNonZero);

    final List<LineMetrics> metrics = paragraph.computeLineMetrics();
    expect(metrics.length, 1);
    expect(metrics.first.hardBreak, true);
    expect(metrics.first.ascent, 10.5);
    expect(metrics.first.descent, 3.5);
    expect(metrics.first.unscaledAscent, 10.5);
    expect(metrics.first.height, 14.0);
    expect(metrics.first.width, 70.0);
    expect(metrics.first.left, 0.0);
    expect(metrics.first.baseline, 10.5);
    expect(metrics.first.lineNumber, 0);
  });

  // The engine validates UTF-16 itself (not ICU), so lone surrogates must still
  // be rejected before the text reaches the paragraph builder.
  test('addText throws ArgumentError on malformed UTF-16', () {
    final builder = ParagraphBuilder(ParagraphStyle());
    expect(() {
      builder.addText(String.fromCharCodes(<int>[0xD800]));
    }, throwsArgumentError);
    expect(() {
      builder.addText(String.fromCharCodes(<int>[0xDC00]));
    }, throwsArgumentError);
    expect(() {
      builder.addText(String.fromCharCodes(<int>[0xD800, 0x0020]));
    }, throwsArgumentError);
    expect(() {
      builder.addText(String.fromCharCodes(<int>[0xD800, 0xD800]));
    }, throwsArgumentError);
  });

  // Surrogate pairs (non-BMP text such as emoji) must pass the same validation.
  test('addText accepts well-formed surrogate pairs', () {
    final builder = ParagraphBuilder(ParagraphStyle());
    expect(() {
      builder.addText(String.fromCharCodes(<int>[0xD83D, 0xDE00]));
    }, returnsNormally);
    final Paragraph paragraph = builder.build();
    paragraph.layout(const ParagraphConstraints(width: 100));
    expect(paragraph.computeLineMetrics().length, 1);
  });
}
