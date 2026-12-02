// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests(
    withImplicitView: true,
    setUpTestViewDimensions: false,
    testEnvironment: const ui_web.TestEnvironment(forceTestFonts: true),
  );

  test('empty paragraph', () {
    const fontSize = 10.0;
    final ui.Paragraph paragraph = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: fontSize))
        .build();
    paragraph.layout(const ui.ParagraphConstraints(width: double.infinity));

    expect(paragraph.getLineMetricsAt(0), isNull);
    expect(paragraph.numberOfLines, 0);
    expect(paragraph.getLineNumberAt(0), isNull);
  });

  test('Basic line related metrics', () {
    const double fontSize = 10;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        fontStyle: ui.FontStyle.normal,
        fontWeight: ui.FontWeight.normal,
        fontSize: fontSize,
        maxLines: 1,
        ellipsis: 'BBB',
      ),
    )..addText('A' * 100);
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(const ui.ParagraphConstraints(width: 100.0));

    expect(paragraph.numberOfLines, 1);

    expect(paragraph.getLineMetricsAt(-1), isNull);
    expect(paragraph.getLineMetricsAt(0)?.lineNumber, 0);
    expect(paragraph.getLineMetricsAt(1), isNull);

    expect(paragraph.getLineNumberAt(-1), isNull);
    expect(paragraph.getLineNumberAt(0), 0);
    expect(paragraph.getLineNumberAt(6), 0);
    // The last 3 characters on the first line are ellipsized with BBB.
    expect(paragraph.getLineMetricsAt(7), isNull);
  });

  test('respects paragraph height', () {
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 10, height: 1.5))
      ..addText('A' * 10);
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(const ui.ParagraphConstraints(width: double.infinity));

    expect(paragraph.numberOfLines, 1);
    final ui.LineMetrics? metrics = paragraph.getLineMetricsAt(0);
    expect(metrics, isNotNull);
    expect(metrics!.height, 15);
  });

  test('Basic glyph metrics', () {
    const double fontSize = 10;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        fontStyle: ui.FontStyle.normal,
        fontWeight: ui.FontWeight.normal,
        fontFamily: 'FlutterTest',
        fontSize: fontSize,
        maxLines: 1,
        ellipsis: 'BBB',
      ),
    )..addText('A' * 100);
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(const ui.ParagraphConstraints(width: 100.0));

    expect(paragraph.getGlyphInfoAt(-1), isNull);

    // The last 3 characters on the first line are ellipsized with BBB.
    expect(
      paragraph.getGlyphInfoAt(0)?.graphemeClusterCodeUnitRange,
      const ui.TextRange(start: 0, end: 1),
    );
    expect(
      paragraph.getGlyphInfoAt(6)?.graphemeClusterCodeUnitRange,
      const ui.TextRange(start: 6, end: 7),
    );
    expect(paragraph.getGlyphInfoAt(7), isNull);
    expect(paragraph.getGlyphInfoAt(200), isNull);
  });

  test('Basic glyph metrics - hit test', () {
    const fontSize = 10.0;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: fontSize, fontFamily: 'FlutterTest'),
    )..addText('Test\nTest');
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(const ui.ParagraphConstraints(width: double.infinity));

    final ui.GlyphInfo? bottomRight = paragraph.getClosestGlyphInfoForOffset(
      const ui.Offset(99.0, 99.0),
    );
    final ui.GlyphInfo? last = paragraph.getGlyphInfoAt(8);
    expect(bottomRight, equals(last));
    expect(bottomRight, isNot(paragraph.getGlyphInfoAt(0)));

    expect(bottomRight?.graphemeClusterLayoutBounds, const ui.Rect.fromLTWH(30, 10, 10, 10));
    expect(bottomRight?.graphemeClusterCodeUnitRange, const ui.TextRange(start: 8, end: 9));
    expect(bottomRight?.writingDirection, ui.TextDirection.ltr);
  });

  test('rounding hack is always disabled', () {
    const fontSize = 1.25;
    const text = '12345';
    assert((fontSize * text.length).truncate() != fontSize * text.length);
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: fontSize, fontFamily: 'FlutterTest'),
    );
    builder.addText(text);
    final ui.Paragraph paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: text.length * fontSize));

    expect(paragraph.maxIntrinsicWidth, text.length * fontSize);
    switch (paragraph.computeLineMetrics()) {
      case [ui.LineMetrics(width: final double width)]:
        expect(width, text.length * fontSize);
      case final List<ui.LineMetrics> metrics:
        expect(metrics, hasLength(1));
    }
  });

  test('getLineBoundary respects position affinity at a soft wrap', () {
    const fontSize = 10.0;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: fontSize, fontFamily: 'FlutterTest'),
    )..addText('Test Text');
    final ui.Paragraph paragraph = builder.build();
    // The test font is square, so five characters fit and the text wraps to
    // 'Test ' and 'Text'.
    paragraph.layout(const ui.ParagraphConstraints(width: fontSize * 5.0));
    expect(paragraph.computeLineMetrics(), hasLength(2));

    // Offset 5 is the seam: it is both the end of the first line and the start
    // of the second, so only the affinity distinguishes the two. Downstream
    // means the start of the second line.
    expect(
      paragraph.getLineBoundary(const ui.TextPosition(offset: 5)),
      const ui.TextRange(start: 5, end: 9),
    );

    // Upstream means the end of the first line.
    expect(
      paragraph.getLineBoundary(
        const ui.TextPosition(offset: 5, affinity: ui.TextAffinity.upstream),
      ),
      const ui.TextRange(start: 0, end: 5),
    );

    // Away from the seam the affinity makes no difference. Downstream at 0 and
    // upstream at 2 both resolve to the first line.
    expect(
      paragraph.getLineBoundary(const ui.TextPosition(offset: 0)),
      const ui.TextRange(start: 0, end: 5),
    );
    expect(
      paragraph.getLineBoundary(
        const ui.TextPosition(offset: 2, affinity: ui.TextAffinity.upstream),
      ),
      const ui.TextRange(start: 0, end: 5),
    );

    // The end of the last line has no following line to move to.
    expect(
      paragraph.getLineBoundary(const ui.TextPosition(offset: 9)),
      const ui.TextRange(start: 5, end: 9),
    );
  });

  test('getLineBoundary is unaffected by affinity at a hard line break', () {
    const fontSize = 10.0;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: fontSize, fontFamily: 'FlutterTest'),
    )..addText('Test\nText');
    final ui.Paragraph paragraph = builder.build();
    paragraph.layout(const ui.ParagraphConstraints(width: double.infinity));
    expect(paragraph.computeLineMetrics(), hasLength(2));

    // Unlike a soft wrap, the newline occupies an offset of its own, so the
    // first line's end and the second line's start are not the same position
    // and there is no seam for the affinity to disambiguate.
    expect(
      paragraph.getLineBoundary(const ui.TextPosition(offset: 4)),
      const ui.TextRange(start: 0, end: 4),
    );
    expect(
      paragraph.getLineBoundary(
        const ui.TextPosition(offset: 4, affinity: ui.TextAffinity.upstream),
      ),
      const ui.TextRange(start: 0, end: 4),
    );
    expect(
      paragraph.getLineBoundary(const ui.TextPosition(offset: 5)),
      const ui.TextRange(start: 5, end: 9),
    );
  });

  group('when flutter tester emulation is enabled', () {
    setUp(() {
      ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.flutterTester());
    });
    tearDown(() {
      ui_web.TestEnvironment.tearDown();
    });

    test('overrides with flutter test font', () {
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle());
      builder.pushStyle(ui.TextStyle(fontSize: 10.0, fontFamily: 'Roboto'));
      builder.addText('XXXX');
      final ui.Paragraph paragraph = builder.build();
      paragraph.layout(const ui.ParagraphConstraints(width: 400));

      expect(paragraph.numberOfLines, 1);
      expect(paragraph.height, 10);

      final ui.LineMetrics? metrics = paragraph.getLineMetricsAt(0);
      expect(metrics, isNotNull);

      // FlutterTest font's 'X' character is a square, so it's the font size (10.0) * 4 characters.
      expect(metrics!.width, 40.0);
    });

    test('uses flutter test font by default', () {
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle());
      builder.pushStyle(ui.TextStyle(fontSize: 10.0));
      builder.addText('XXXX');
      final ui.Paragraph paragraph = builder.build();
      paragraph.layout(const ui.ParagraphConstraints(width: 400));

      expect(paragraph.numberOfLines, 1);
      expect(paragraph.height, 10);

      final ui.LineMetrics? metrics = paragraph.getLineMetricsAt(0);
      expect(metrics, isNotNull);

      // FlutterTest font's 'X' character is a square, so it's the font size (10.0) * 4 characters.
      expect(metrics!.width, 40.0);
    });
  });

  group('when flutter tester emulation is disabled', () {
    setUp(() {
      ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.production());
    });
    tearDown(() {
      ui_web.TestEnvironment.tearDown();
    });

    test('uses specified font', () {
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle());
      builder.pushStyle(ui.TextStyle(fontSize: 16.0, fontFamily: 'Roboto'));
      builder.addText('O');
      final ui.Paragraph paragraph = builder.build();
      paragraph.layout(const ui.ParagraphConstraints(width: 400));

      expect(paragraph.numberOfLines, 1);

      final ui.LineMetrics? metrics = paragraph.getLineMetricsAt(0);
      expect(metrics, isNotNull);

      // In Roboto, the width of 'O' is ~11 points (1409/2048 * 16 = 11.0078125).
      // In the test font, it would be square (16 points).
      expect(metrics!.width, closeTo(11, 0.05));
    });
  });
}
