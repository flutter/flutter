// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

class _SpanSpec {
  const _SpanSpec(this.text, {this.style});

  final String text;
  final WebTextStyle? style;
}

class _ParagraphCase {
  const _ParagraphCase({
    required this.name,
    required this.spans,
    required this.constraintWidth,
    this.textDirection = ui.TextDirection.ltr,
    this.maxLines,
    this.ellipsis,
    this.minLines = 1,
    this.expectEllipsis = false,
    this.expectRedAndGreenPixels = false,
  });

  final String name;
  final List<_SpanSpec> spans;
  final double constraintWidth;
  final ui.TextDirection textDirection;
  final int? maxLines;
  final String? ellipsis;
  final int minLines;
  final bool expectEllipsis;
  final bool expectRedAndGreenPixels;
}

WebParagraph _buildAndLayout(_ParagraphCase testCase) {
  final style = WebParagraphStyle(
    fontFamily: 'Roboto',
    fontSize: 24,
    color: const ui.Color(0xFF000000),
    textDirection: testCase.textDirection,
    maxLines: testCase.maxLines,
    ellipsis: testCase.ellipsis,
  );
  final builder = WebParagraphBuilder(style);
  // RootStyleNode ignores WebParagraphStyle.color and defaults to white, so push black text
  // explicitly on top of the white test canvas.
  builder.pushStyle(WebTextStyle(color: const ui.Color(0xFF000000)));
  for (final _SpanSpec span in testCase.spans) {
    if (span.style != null) {
      builder.pushStyle(span.style!);
      builder.addText(span.text);
      builder.pop();
    } else {
      builder.addText(span.text);
    }
  }
  builder.pop();
  final WebParagraph paragraph = builder.build();
  paragraph.layout(ui.ParagraphConstraints(width: testCase.constraintWidth));
  return paragraph;
}

Future<Uint8List> _renderParagraphPixels(WebParagraph paragraph, int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  canvas.drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src);
  paragraph.paint(canvas, ui.Offset.zero);
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = picture.toImageSync(width, height);
  try {
    final ByteData bytes = (await image.toByteData())!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

int _countNonWhitePixels(Uint8List rgba) {
  var count = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i] != 255 || rgba[i + 1] != 255 || rgba[i + 2] != 255 || rgba[i + 3] != 255) {
      count++;
    }
  }
  return count;
}

int _countRedTintedPixels(Uint8List rgba) {
  var count = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i] > rgba[i + 1] && rgba[i] > rgba[i + 2]) {
      count++;
    }
  }
  return count;
}

int _countGreenTintedPixels(Uint8List rgba) {
  var count = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 1] > rgba[i] && rgba[i + 1] > rgba[i + 2]) {
      count++;
    }
  }
  return count;
}

void _expectModeSpansAndClusters(
  WebParagraph paragraph, {
  required bool expectedShapedText,
  bool expectNonEmpty = true,
}) {
  final TextLayout layout = paragraph.getLayout();
  if (expectNonEmpty) {
    expect(paragraph.spans, isNotEmpty);
    expect(layout.allClusters, isNotEmpty);
  }
  final expectedJsType = expectedShapedText ? 'GlyphRun' : 'TextCluster';
  for (final WebCluster cluster in layout.allClusters) {
    if (cluster is TextCluster) {
      expect(
        cluster.glyphRun.instanceOfString(expectedJsType),
        isTrue,
        reason: 'Expected cluster.glyphRun to be a JS $expectedJsType',
      );
    }
  }
  for (final WebCluster cluster in layout.ellipsisClusters) {
    final textCluster = cluster as TextCluster;
    expect(
      textCluster.glyphRun.instanceOfString(expectedJsType),
      isTrue,
      reason: 'Expected ellipsis cluster.glyphRun to be a JS $expectedJsType',
    );
  }
}

void _expectCaseInvariants(WebParagraph paragraph, Uint8List pixels, _ParagraphCase testCase) {
  expect(
    paragraph.computeLineMetrics().length,
    greaterThanOrEqualTo(testCase.minLines),
    reason: '${testCase.name}: expected at least ${testCase.minLines} line(s)',
  );
  if (testCase.expectEllipsis) {
    expect(paragraph.didExceedMaxLines, isTrue, reason: '${testCase.name}: didExceedMaxLines');
    expect(
      paragraph.getLayout().ellipsisClusters,
      isNotEmpty,
      reason: '${testCase.name}: ellipsisClusters should be non-empty',
    );
  }
  expect(
    _countNonWhitePixels(pixels),
    greaterThan(0),
    reason: 'Case "${testCase.name}" rendered blank pixels',
  );
  if (testCase.expectRedAndGreenPixels) {
    expect(
      _countRedTintedPixels(pixels),
      greaterThan(0),
      reason: '${testCase.name}: expected red shadow pixels',
    );
    expect(
      _countGreenTintedPixels(pixels),
      greaterThan(0),
      reason: '${testCase.name}: expected green shadow pixels',
    );
  }
}

Future<void> testMain() async {
  setUpUnitTests(withImplicitView: true, setUpTestViewDimensions: false);

  final cases = <_ParagraphCase>[
    const _ParagraphCase(
      name: 'LTR single line',
      spans: <_SpanSpec>[_SpanSpec('Hello Flutter WebParagraph')],
      constraintWidth: double.infinity,
    ),
    const _ParagraphCase(
      name: 'LTR wrapped multiline',
      spans: <_SpanSpec>[_SpanSpec('The quick brown fox jumps over the lazy dog.')],
      constraintWidth: 160,
      minLines: 2,
    ),
    const _ParagraphCase(
      name: 'RTL Arabic',
      spans: <_SpanSpec>[_SpanSpec('مرحبا بالعالم في فلاتر')],
      constraintWidth: 200,
      textDirection: ui.TextDirection.rtl,
    ),
    const _ParagraphCase(
      name: 'Mixed BiDi',
      spans: <_SpanSpec>[_SpanSpec('Hello عالم 123 مرحبا world')],
      constraintWidth: 220,
    ),
    _ParagraphCase(
      name: 'Multi-style spans',
      spans: <_SpanSpec>[
        _SpanSpec(
          'Small ',
          style: WebTextStyle(
            fontFamily: 'Roboto',
            fontSize: 16,
            color: const ui.Color(0xFF0000FF),
          ),
        ),
        _SpanSpec(
          'Large text',
          style: WebTextStyle(
            fontFamily: 'Roboto',
            fontSize: 32,
            color: const ui.Color(0xFFFF0000),
          ),
        ),
      ],
      constraintWidth: 220,
    ),
    const _ParagraphCase(
      name: 'Ellipsis truncation',
      spans: <_SpanSpec>[_SpanSpec('Long overflowing text that needs ellipsis truncation')],
      constraintWidth: 150,
      maxLines: 1,
      ellipsis: '...',
      expectEllipsis: true,
    ),
    _ParagraphCase(
      name: 'Multi-span ellipsis with short first span',
      spans: <_SpanSpec>[
        _SpanSpec(
          'A',
          style: WebTextStyle(
            fontFamily: 'Roboto',
            fontSize: 24,
            color: const ui.Color(0xFF0000FF),
          ),
        ),
        const _SpanSpec(' long overflowing text that needs ellipsis truncation'),
      ],
      constraintWidth: 150,
      maxLines: 1,
      ellipsis: '...',
      expectEllipsis: true,
    ),
    const _ParagraphCase(
      name: 'Trailing spaces',
      spans: <_SpanSpec>[_SpanSpec('word   next   ')],
      constraintWidth: 130,
    ),
    _ParagraphCase(
      name: 'Single shadow',
      spans: <_SpanSpec>[
        _SpanSpec(
          'Shadowed text',
          style: WebTextStyle(
            fontFamily: 'Roboto',
            fontSize: 24,
            color: const ui.Color(0xFF000000),
            shadows: const <ui.Shadow>[
              ui.Shadow(color: ui.Color(0x800000FF), offset: ui.Offset(2, 2), blurRadius: 2),
            ],
          ),
        ),
      ],
      constraintWidth: 240,
    ),
    _ParagraphCase(
      name: 'Multiple shadows',
      spans: <_SpanSpec>[
        _SpanSpec(
          'Multi shadow',
          style: WebTextStyle(
            fontFamily: 'Roboto',
            fontSize: 24,
            color: const ui.Color(0xFF000000),
            shadows: const <ui.Shadow>[
              ui.Shadow(color: ui.Color(0x80FF0000), offset: ui.Offset(3, 3), blurRadius: 1),
              ui.Shadow(color: ui.Color(0x8000AA00), offset: ui.Offset(-2, 2), blurRadius: 1),
            ],
          ),
        ),
      ],
      constraintWidth: 240,
      expectRedAndGreenPixels: true,
    ),
    const _ParagraphCase(
      name: 'RTL wrapped with ellipsis',
      spans: <_SpanSpec>[_SpanSpec('مرحبا بالعالم في فلاتر مرحبا بالعالم في فلاتر')],
      constraintWidth: 140,
      textDirection: ui.TextDirection.rtl,
      maxLines: 2,
      ellipsis: '...',
      minLines: 2,
      expectEllipsis: true,
    ),
    const _ParagraphCase(
      name: 'Mixed BiDi wrapped in RTL paragraph',
      spans: <_SpanSpec>[_SpanSpec('مرحبا Hello world 123 بالعالم Flutter فلاتر')],
      constraintWidth: 150,
      textDirection: ui.TextDirection.rtl,
      minLines: 2,
    ),
    const _ParagraphCase(
      name: 'Hard line breaks and blank line',
      spans: <_SpanSpec>[_SpanSpec('Hello\n\nWorld\n')],
      constraintWidth: 200,
      minLines: 3,
    ),
  ];

  // Verifies the active Canvas2D shaping path (ShapedText on Chromium 160+ or legacy TextCluster
  // on older Chrome) and non-empty painting across representative scripts and styles.
  test('Active shaping API matches browser feature detection and paints', () async {
    expect(browserSupportsWebParagraph, isTrue);

    for (final testCase in cases) {
      final WebParagraph paragraph = _buildAndLayout(testCase);
      _expectModeSpansAndClusters(paragraph, expectedShapedText: browserSupportsShapedText);

      final Uint8List pixels = await _renderParagraphPixels(paragraph, 320, 140);
      _expectCaseInvariants(paragraph, pixels, testCase);
      paragraph.dispose();
    }
  });

  test('Ellipsis block reuses the span of the ellipsis clusters', () {
    for (final _ParagraphCase testCase in cases.where((c) => c.expectEllipsis)) {
      final WebParagraph paragraph = _buildAndLayout(testCase);
      final TextLayout layout = paragraph.getLayout();
      final EllipsisBlock block = layout.lines.last.visualBlocks.whereType<EllipsisBlock>().single;

      expect(layout.ellipsisClusters, isNotEmpty, reason: testCase.name);
      for (final WebCluster cluster in layout.ellipsisClusters) {
        expect(cluster.span, same(block.span), reason: testCase.name);
      }
      paragraph.dispose();
    }
  });

  // Verifies empty and whitespace-only paragraphs compute font metrics and paint cleanly.
  test('Empty and whitespace-only paragraphs lay out and paint cleanly', () async {
    for (final text in const <String>['', '   ']) {
      final WebParagraph paragraph = _buildAndLayout(
        _ParagraphCase(
          name: 'empty:$text',
          spans: <_SpanSpec>[_SpanSpec(text)],
          constraintWidth: 200,
        ),
      );
      _expectModeSpansAndClusters(
        paragraph,
        expectedShapedText: browserSupportsShapedText,
        expectNonEmpty: text.isNotEmpty,
      );
      expect(paragraph.height, greaterThan(0), reason: 'text="$text" height');
      expect(paragraph.alphabeticBaseline, greaterThan(0), reason: 'text="$text" baseline');

      final Uint8List pixels = await _renderParagraphPixels(paragraph, 200, 80);
      expect(_countNonWhitePixels(pixels), 0, reason: 'text="$text" should paint blank');
      paragraph.dispose();
    }
  });

  // Verifies 1:1 layout, cluster, hit-test, and paint parity between ShapedText/GlyphRun and
  // legacy TextCluster fallback when the browser exposes both APIs.
  test(
    'ShapedText and legacy TextCluster fallback produce matching layout and pixels',
    () async {
      final bool originalShapedText = browserSupportsShapedText;
      try {
        for (final testCase in cases) {
          browserSupportsShapedText = true;
          final WebParagraph shaped = _buildAndLayout(testCase);

          browserSupportsShapedText = false;
          final WebParagraph legacy = _buildAndLayout(testCase);

          try {
            _expectModeSpansAndClusters(shaped, expectedShapedText: true);
            _expectModeSpansAndClusters(legacy, expectedShapedText: false);

            expect(shaped.width, legacy.width, reason: '${testCase.name}: width');
            expect(shaped.height, legacy.height, reason: '${testCase.name}: height');
            expect(
              shaped.minIntrinsicWidth,
              legacy.minIntrinsicWidth,
              reason: '${testCase.name}: minIntrinsicWidth',
            );
            expect(
              shaped.maxIntrinsicWidth,
              legacy.maxIntrinsicWidth,
              reason: '${testCase.name}: maxIntrinsicWidth',
            );
            expect(shaped.longestLine, legacy.longestLine, reason: '${testCase.name}: longestLine');
            expect(
              shaped.alphabeticBaseline,
              legacy.alphabeticBaseline,
              reason: '${testCase.name}: alphabeticBaseline',
            );
            expect(
              shaped.ideographicBaseline,
              legacy.ideographicBaseline,
              reason: '${testCase.name}: ideographicBaseline',
            );
            expect(
              shaped.didExceedMaxLines,
              legacy.didExceedMaxLines,
              reason: '${testCase.name}: didExceedMaxLines',
            );

            final List<ui.LineMetrics> shapedLines = shaped.computeLineMetrics();
            final List<ui.LineMetrics> legacyLines = legacy.computeLineMetrics();
            expect(shapedLines.length, legacyLines.length, reason: '${testCase.name}: line count');
            for (var i = 0; i < shapedLines.length; i++) {
              final ui.LineMetrics a = shapedLines[i];
              final ui.LineMetrics b = legacyLines[i];
              expect(a.left, b.left, reason: '${testCase.name}: line $i left');
              expect(a.width, b.width, reason: '${testCase.name}: line $i width');
              expect(a.height, b.height, reason: '${testCase.name}: line $i height');
              expect(a.ascent, b.ascent, reason: '${testCase.name}: line $i ascent');
              expect(a.descent, b.descent, reason: '${testCase.name}: line $i descent');
              expect(a.baseline, b.baseline, reason: '${testCase.name}: line $i baseline');
              expect(a.hardBreak, b.hardBreak, reason: '${testCase.name}: line $i hardBreak');
            }

            final TextLayout shapedLayout = shaped.getLayout();
            final TextLayout legacyLayout = legacy.getLayout();
            expect(
              shapedLayout.allClusters.length,
              legacyLayout.allClusters.length,
              reason: '${testCase.name}: cluster count',
            );
            for (var i = 0; i < shapedLayout.allClusters.length; i++) {
              final WebCluster a = shapedLayout.allClusters[i];
              final WebCluster b = legacyLayout.allClusters[i];
              expect(a.start, b.start, reason: '${testCase.name}: cluster $i start');
              expect(a.end, b.end, reason: '${testCase.name}: cluster $i end');
              expect(a.advance, b.advance, reason: '${testCase.name}: cluster $i advance');
              if (a is TextCluster && b is TextCluster) {
                expect(
                  a.span.getClusterBounds(a),
                  b.span.getClusterBounds(b),
                  reason: '${testCase.name}: cluster $i bounds',
                );
              }
            }

            expect(
              shaped.getBoxesForRange(0, shaped.text.length),
              legacy.getBoxesForRange(0, legacy.text.length),
              reason: '${testCase.name}: getBoxesForRange',
            );
            for (final offset in const <ui.Offset>[
              ui.Offset.zero,
              ui.Offset(40, 12),
              ui.Offset(120, 12),
              ui.Offset(40, 40),
            ]) {
              expect(
                shaped.getPositionForOffset(offset),
                legacy.getPositionForOffset(offset),
                reason: '${testCase.name}: getPositionForOffset($offset)',
              );
            }

            final Uint8List shapedPixels = await _renderParagraphPixels(shaped, 320, 140);
            final Uint8List legacyPixels = await _renderParagraphPixels(legacy, 320, 140);
            _expectCaseInvariants(shaped, shapedPixels, testCase);
            _expectCaseInvariants(legacy, legacyPixels, testCase);
            expect(
              shapedPixels,
              legacyPixels,
              reason: '${testCase.name}: pixel mismatch between ShapedText and TextCluster',
            );
          } finally {
            shaped.dispose();
            legacy.dispose();
          }
        }

        for (final text in const <String>['', '   ']) {
          final emptyCase = _ParagraphCase(
            name: 'empty:$text',
            spans: <_SpanSpec>[_SpanSpec(text)],
            constraintWidth: 200,
          );
          browserSupportsShapedText = true;
          final WebParagraph shaped = _buildAndLayout(emptyCase);

          browserSupportsShapedText = false;
          final WebParagraph legacy = _buildAndLayout(emptyCase);

          try {
            _expectModeSpansAndClusters(
              shaped,
              expectedShapedText: true,
              expectNonEmpty: text.isNotEmpty,
            );
            _expectModeSpansAndClusters(
              legacy,
              expectedShapedText: false,
              expectNonEmpty: text.isNotEmpty,
            );
            expect(shaped.height, legacy.height, reason: 'empty:"$text" height');
            expect(
              shaped.alphabeticBaseline,
              legacy.alphabeticBaseline,
              reason: 'empty:"$text" alphabeticBaseline',
            );
            expect(
              shaped.maxIntrinsicWidth,
              legacy.maxIntrinsicWidth,
              reason: 'empty:"$text" maxIntrinsicWidth',
            );
            expect(
              _countNonWhitePixels(await _renderParagraphPixels(shaped, 200, 80)),
              0,
              reason: 'empty:"$text" shaped paint blank',
            );
            expect(
              _countNonWhitePixels(await _renderParagraphPixels(legacy, 200, 80)),
              0,
              reason: 'empty:"$text" legacy paint blank',
            );
          } finally {
            shaped.dispose();
            legacy.dispose();
          }
        }
      } finally {
        browserSupportsShapedText = originalShapedText;
      }
    },
    skip: !(browserSupportsShapedText && browserSupportsTextCluster)
        ? 'Requires a browser supporting both ShapedText and legacy TextCluster APIs'
        : null,
  );

  // Verifies _NativeShapedText uses ShapedText font metrics directly when exposed and falls back
  // to measureText('') when either metric is missing.
  test('ShapedText reads fontBoundingBox metrics directly and falls back when missing', () {
    final bool originalShapedText = browserSupportsShapedText;
    final DomHTMLCanvasElement canvas = createDomCanvasElement(width: 100, height: 100);
    final DomCanvasRenderingContext2D context = canvas.context2D;
    context.font = '24px Roboto';

    final DomTextMetrics expectedMetrics = context.measureText('');
    final JSFunction realMeasureText = context.getProperty<JSFunction>('measureText'.toJS);
    final JSFunction? realShapeText = originalShapedText
        ? context.getProperty<JSFunction>('shapeText'.toJS)
        : null;

    final measuredTexts = <String>[];
    double? stubAscent;
    double? stubDescent;

    // Omitting value defines an own undefined property, matching pre-CL-8845845 Blink and
    // shadowing any prototype getter on newer Chromium builds.
    DomPropertyDataDescriptor metricDescriptor(double? value) => value != null
        ? DomPropertyDataDescriptor(value: value, configurable: true)
        : const <String, Object?>{'configurable': true}.jsify()! as DomPropertyDataDescriptor;

    context.setProperty(
      'measureText'.toJS,
      ((JSString text) {
        measuredTexts.add(text.toDart);
        return realMeasureText.callAsFunction(context, text);
      }).toJS,
    );
    context.setProperty(
      'shapeText'.toJS,
      ((JSString text) {
        final shaped = realShapeText != null
            ? realShapeText.callAsFunction(context, text)! as JSObject
            : <String, Object?>{'width': 42.0}.jsify()! as JSObject;
        objectConstructor.defineProperty(
          shaped,
          'fontBoundingBoxAscent',
          metricDescriptor(stubAscent),
        );
        objectConstructor.defineProperty(
          shaped,
          'fontBoundingBoxDescent',
          metricDescriptor(stubDescent),
        );
        return shaped;
      }).toJS,
    );

    try {
      browserSupportsShapedText = true;

      // Both metrics present: use ShapedText directly without calling measureText('').
      stubAscent = 12.5;
      stubDescent = 4.25;
      measuredTexts.clear();
      final direct = ShapedText.shape(context, 'Hello');
      expect(measuredTexts, isEmpty);
      expect(direct.fontBoundingBoxAscent, 12.5);
      expect(direct.fontBoundingBoxDescent, 4.25);
      expect(direct.width, greaterThan(0));

      // Missing metrics (both null or only one present): fall back to measureText('').
      for (final (double? ascent, double? descent) in const <(double?, double?)>[
        (null, null),
        (12.5, null),
        (null, 4.25),
      ]) {
        stubAscent = ascent;
        stubDescent = descent;
        measuredTexts.clear();
        final fallback = ShapedText.shape(context, 'Hello');
        expect(measuredTexts, const <String>['']);
        expect(fallback.fontBoundingBoxAscent, expectedMetrics.fontBoundingBoxAscent);
        expect(fallback.fontBoundingBoxDescent, expectedMetrics.fontBoundingBoxDescent);
        expect(fallback.width, greaterThan(0));
      }
    } finally {
      browserSupportsShapedText = originalShapedText;
    }
  });
}
