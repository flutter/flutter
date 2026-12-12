// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import 'utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  group('Text', () {
    setUpUnitTests();

    test("doesn't crash when using shadows", () {
      final textStyleWithShadows = ui.TextStyle(
        fontSize: 16,
        shadows: <ui.Shadow>[
          const ui.Shadow(blurRadius: 3.0, offset: ui.Offset(3.0, 3.0)),
          const ui.Shadow(blurRadius: 3.0, offset: ui.Offset(-3.0, 3.0)),
          const ui.Shadow(blurRadius: 3.0, offset: ui.Offset(3.0, -3.0)),
          const ui.Shadow(blurRadius: 3.0, offset: ui.Offset(-3.0, -3.0)),
        ],
        fontFamily: 'Roboto',
      );

      for (var i = 0; i < 10; i++) {
        final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 16));
        builder.pushStyle(textStyleWithShadows);
        builder.addText('test');
        final ui.Paragraph paragraph = builder.build();
        expect(paragraph, isNotNull);
      }
    });

    // Regression test for https://github.com/flutter/flutter/issues/167466
    test(
      'layout with maxHeight keeps the lines that fit',
      () {
        ui.Paragraph build({String? ellipsis, int? maxLines}) {
          final builder = ui.ParagraphBuilder(
            ui.ParagraphStyle(fontSize: 16, ellipsis: ellipsis, maxLines: maxLines),
          );
          builder.addText('word word word word word word word word word word');
          return builder.build();
        }

        final ui.Paragraph unlimited = build()..layout(const ui.ParagraphConstraints(width: 60));
        final List<ui.LineMetrics> lines = unlimited.computeLineMetrics();
        expect(lines.length, greaterThan(3));
        final double lineBottom2 = lines[1].baseline + lines[1].descent;
        final double lineBottom3 = lines[2].baseline + lines[2].descent;
        final double maxHeight = (lineBottom2 + lineBottom3) / 2;

        // With an ellipsis and no maxLines, and with more maxLines than fit.
        for (final maxLines in <int?>[null, 100]) {
          final ui.Paragraph paragraph = build(ellipsis: '\u2026', maxLines: maxLines)
            ..layout(ui.ParagraphConstraints(width: 60, maxHeight: maxHeight));
          expect(paragraph.computeLineMetrics(), hasLength(2), reason: 'maxLines: $maxLines');
          expect(paragraph.didExceedMaxLines, isTrue, reason: 'maxLines: $maxLines');
          expect(paragraph.height, lessThanOrEqualTo(maxHeight), reason: 'maxLines: $maxLines');
        }

        // Without a height limit, an ellipsis and no maxLines keep one line.
        final ui.Paragraph oneLine = build(ellipsis: '\u2026')
          ..layout(const ui.ParagraphConstraints(width: 60));
        expect(oneLine.computeLineMetrics(), hasLength(1));

        // A new layout with another maxHeight lays the lines out again.
        oneLine.layout(ui.ParagraphConstraints(width: 60, maxHeight: maxHeight));
        expect(oneLine.computeLineMetrics(), hasLength(2));
      },
      // The experimental WebParagraph does not support maxHeight yet.
      skip: isWebParagraphEnabled,
    );

    // Regression test for https://github.com/flutter/flutter/issues/78550
    test('getBoxesForRange works for LTR text in an RTL paragraph', () {
      // Create builder for an RTL paragraph.
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(fontSize: 16, textDirection: ui.TextDirection.rtl),
      );
      builder.addText('hello');
      final ui.Paragraph paragraph = builder.build();
      paragraph.layout(const ui.ParagraphConstraints(width: 100));
      expect(paragraph, isNotNull);
      final List<ui.TextBox> boxes = paragraph.getBoxesForRange(0, 1);
      expect(boxes, hasLength(1));
      // The direction for this span is LTR even though the paragraph is RTL
      // because the directionality of the 'h' is LTR.
      expect(boxes.single.direction, equals(ui.TextDirection.ltr));
    });

    test('Renders tab as space instead of tofu', () async {
      // Skia renders a tofu if the font does not have a glyph for a
      // character. However, Flutter opts-in to a Skia feature to render
      // tabs as a single space.
      // See: https://github.com/flutter/flutter/issues/79153
      Future<ui.Image> drawText(String text) async {
        const bounds = ui.Rect.fromLTRB(0, 0, 100, 100);
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder, bounds);
        final ui.Paragraph paragraph = makeSimpleText(text);
        try {
          canvas.drawParagraph(paragraph, ui.Offset.zero);
          final ui.Picture picture = recorder.endRecording();
          try {
            final ui.Image image = await picture.toImage(100, 100);
            addTearDown(image.dispose);
            return image;
          } finally {
            picture.dispose();
          }
        } finally {
          paragraph.dispose();
        }
      }

      // The backspace character, \b, and unassigned codepoint \u0378 do not
      // have corresponding glyphs and are rendered as tofu boxes.
      final ui.Image tabImage = await drawText('>\t<');
      final ui.Image spaceImage = await drawText('> <');
      final ui.Image tofuImage = await drawText('>\b<');
      final ui.Image noMidImage = await drawText('><');
      final ui.Image onlyTofuImage = await drawText('\b');
      final ui.Image unassignedTofuImage = await drawText('\u{0378}');
      final ui.Image emptyImage = await drawText('');

      expect(await matchImage(tabImage, spaceImage), isTrue);
      expect(await matchImage(tabImage, tofuImage), isFalse);
      expect(await matchImage(tofuImage, noMidImage), isFalse);
      expect(await matchImage(onlyTofuImage, emptyImage), isFalse);
      expect(await matchImage(unassignedTofuImage, emptyImage), isFalse);
    });

    // Regression test for https://github.com/flutter/flutter/issues/40936.
    test('adjacent spans with identical background paint without seam', () async {
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontFamily: 'Ahem', fontSize: 14.5));
      for (final text in <String>['A', 'B']) {
        builder.pushStyle(
          ui.TextStyle(
            color: const ui.Color(0x00000000),
            background: ui.Paint()..color = const ui.Color(0xFFFF0000),
          ),
        );
        builder.addText(text);
        builder.pop();
      }
      final ui.Paragraph paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: 1000));
      addTearDown(paragraph.dispose);

      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
        ..drawRect(
          const ui.Rect.fromLTWH(0, 0, 40, 20),
          ui.Paint()..color = const ui.Color(0xFFFFFFFF),
        )
        ..drawParagraph(paragraph, ui.Offset.zero);
      final ui.Picture picture = recorder.endRecording();
      addTearDown(picture.dispose);
      final ui.Image image = await picture.toImage(40, 20);
      addTearDown(image.dispose);
      final ByteData bytes = (await image.toByteData())!;

      // Ahem glyphs are 1em wide, so the spans meet at x = 14.5; one background
      // draw for both avoids an anti-aliased seam at pixel x = 14.
      expect(bytes.getUint32((14 + 7 * image.width) * 4), 0xFF0000FF);
    });

    // Regression test for https://github.com/flutter/flutter/issues/193695
    test('concurrent paragraph layout and picture rasterization does not crash', () async {
      const bounds = ui.Rect.fromLTRB(0, 0, 200, 100);

      // Warm up surface sizing so subsequent image.toByteData() calls dispatch
      // rasterizeImage directly to the Wasm worker without waiting on a resize
      // round-trip first.
      {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder, bounds);
        final ui.Paragraph warmup = makeSimpleText('Warmup', fontSize: 14);
        canvas.drawParagraph(warmup, ui.Offset.zero);
        warmup.dispose();
        final ui.Picture picture = recorder.endRecording();
        final ui.Image image = picture.toImageSync(200, 100);
        picture.dispose();
        await image.toByteData();
        image.dispose();
      }

      // Pre-record images at distinct fractional font sizes and canvas scales
      // so the background Wasm worker misses its thread-local SkStrikeCache and
      // enters FreeType (FT_Face) during rasterization.
      final workerImages = <ui.Image>[];
      for (var i = 0; i < 16; i++) {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder, bounds);
        canvas.scale(1.0 + i * 0.031, 1.0 + i * 0.031);
        final ui.Paragraph paragraph = makeSimpleText(
          'Worker raster $i',
          fontSize: 12.0 + i * 1.73,
        );
        canvas.drawParagraph(paragraph, ui.Offset.zero);
        paragraph.dispose();
        final ui.Picture picture = recorder.endRecording();
        workerImages.add(picture.toImageSync(200, 100));
        picture.dispose();
      }

      var completedImages = 0;
      final imageFutures = <Future<ui.Image>>[
        for (final ui.Image image in workerImages)
          image.toByteData().then((_) {
            completedImages++;
            return image;
          }),
      ];

      // Concurrently lay out paragraphs at fresh fractional font sizes on the
      // UI thread across macrotask turns while the Wasm worker rasterizes the
      // queued images.
      var uiStep = 0;
      for (var batch = 0; batch < 8 && completedImages < workerImages.length; batch++) {
        await Future<void>.delayed(Duration.zero);
        for (var j = 0; j < 16; j++) {
          uiStep++;
          final ui.Paragraph paragraph = makeSimpleText(
            'Concurrent UI layout $uiStep',
            fontSize: 14.0 + uiStep * 0.137,
          );
          expect(paragraph.width, greaterThan(0));
          paragraph.dispose();
        }
      }

      final List<ui.Image> images = await Future.wait(imageFutures);
      for (final image in images) {
        expect(image.width, 200);
        expect(image.height, 100);
        image.dispose();
      }
    });

    // Regression test for https://github.com/flutter/flutter/issues/75832
    Future<({ui.Image image, double width})> drawRobotoText({
      required String? fontFamily,
      ui.FontWeight? fontWeight,
      ui.FontStyle fontStyle = ui.FontStyle.normal,
      List<ui.FontVariation>? fontVariations,
    }) {
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          fontFamily: fontFamily,
          fontSize: 28,
          fontStyle: fontStyle,
          fontWeight: fontWeight,
        ),
      );
      builder.pushStyle(
        ui.TextStyle(color: const ui.Color(0xFF000000), fontVariations: fontVariations),
      );
      builder.addText('Hello 123');
      builder.pop();
      return renderParagraph(builder.build());
    }

    test('renders distinct font weights with default Roboto', () async {
      for (final fontFamily in <String?>[null, 'Roboto']) {
        final normalImages = <ui.Image>[
          for (final ui.FontWeight weight in ui.FontWeight.values)
            (await drawRobotoText(fontFamily: fontFamily, fontWeight: weight)).image,
        ];
        for (var i = 0; i < ui.FontWeight.values.length - 1; i++) {
          expect(
            await matchImage(normalImages[i], normalImages[i + 1]),
            isFalse,
            reason:
                'Expected ${ui.FontWeight.values[i]} and ${ui.FontWeight.values[i + 1]} '
                'to render distinctly for fontFamily=$fontFamily',
          );
        }

        final ui.Image italicW300 = (await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w300,
          fontStyle: ui.FontStyle.italic,
        )).image;
        final ui.Image italicW400 = (await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w400,
          fontStyle: ui.FontStyle.italic,
        )).image;
        final ui.Image italicW700 = (await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w700,
          fontStyle: ui.FontStyle.italic,
        )).image;
        expect(
          await matchImage(italicW300, italicW400),
          isFalse,
          reason: 'Expected italic w300 and w400 to render distinctly for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(italicW400, italicW700),
          isFalse,
          reason: 'Expected italic w400 and w700 to render distinctly for fontFamily=$fontFamily',
        );
      }
    });

    test('renders intermediate FontVariation weights and width axis with default Roboto', () async {
      for (final fontFamily in <String?>[null, 'Roboto']) {
        final ({ui.Image image, double width}) w300 = await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w300,
        );
        final ({ui.Image image, double width}) w350 = await drawRobotoText(
          fontFamily: fontFamily,
          fontVariations: const <ui.FontVariation>[ui.FontVariation.weight(350)],
        );
        final ({ui.Image image, double width}) w400 = await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w400,
        );
        final ({ui.Image image, double width}) w500 = await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w500,
        );
        final ({ui.Image image, double width}) w500OverriddenTo300 = await drawRobotoText(
          fontFamily: fontFamily,
          fontWeight: ui.FontWeight.w500,
          fontVariations: const <ui.FontVariation>[ui.FontVariation.weight(300)],
        );
        final ({ui.Image image, double width}) condensed = await drawRobotoText(
          fontFamily: fontFamily,
          fontVariations: const <ui.FontVariation>[ui.FontVariation.width(75)],
        );

        expect(
          await matchImage(w300.image, w350.image),
          isFalse,
          reason: 'Expected wght=350 to render distinctly from w300 for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(w350.image, w400.image),
          isFalse,
          reason: 'Expected wght=350 to render distinctly from w400 for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(w500OverriddenTo300.image, w500.image),
          isFalse,
          reason: 'Expected FontVariation.weight(300) to override w500 for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(w500OverriddenTo300.image, w300.image),
          isTrue,
          reason:
              'Expected FontVariation.weight(300) on w500 to match w300 for fontFamily=$fontFamily',
        );
        expect(
          condensed.width,
          lessThan(w400.width),
          reason:
              'Expected wdth=75 to measure narrower than default width for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(condensed.image, w400.image),
          isFalse,
          reason:
              'Expected wdth=75 to render distinctly from default width for fontFamily=$fontFamily',
        );
      }
    });

    test('renders distinct TextStyle weights across nested spans with default Roboto', () async {
      Future<ui.Image> drawSpans({
        required String? fontFamily,
        required ui.FontWeight firstWeight,
        required ui.FontWeight secondWeight,
      }) async {
        final builder = ui.ParagraphBuilder(
          ui.ParagraphStyle(fontFamily: fontFamily, fontSize: 28, fontWeight: ui.FontWeight.w400),
        );
        builder.pushStyle(ui.TextStyle(color: const ui.Color(0xFF000000), fontWeight: firstWeight));
        builder.addText('Hi ');
        builder.pushStyle(ui.TextStyle(fontWeight: secondWeight));
        builder.addText('123');
        builder.pop();
        builder.pop();
        builder.pushStyle(ui.TextStyle(color: const ui.Color(0xFF000000)));
        builder.addText('!');
        builder.pop();
        return (await renderParagraph(builder.build())).image;
      }

      for (final fontFamily in <String?>[null, 'Roboto']) {
        final ui.Image regularSpans = await drawSpans(
          fontFamily: fontFamily,
          firstWeight: ui.FontWeight.w400,
          secondWeight: ui.FontWeight.w400,
        );
        final ui.Image mixedWeights = await drawSpans(
          fontFamily: fontFamily,
          firstWeight: ui.FontWeight.w200,
          secondWeight: ui.FontWeight.w800,
        );
        final ui.Image extraBoldSpans = await drawSpans(
          fontFamily: fontFamily,
          firstWeight: ui.FontWeight.w800,
          secondWeight: ui.FontWeight.w800,
        );

        expect(
          await matchImage(mixedWeights, regularSpans),
          isFalse,
          reason: 'Expected mixed TextStyle weights to differ from w400 for fontFamily=$fontFamily',
        );
        expect(
          await matchImage(mixedWeights, extraBoldSpans),
          isFalse,
          reason: 'Expected mixed TextStyle weights to differ from w800 for fontFamily=$fontFamily',
        );
      }
    });
    // TODO(hterkelsen): https://github.com/flutter/flutter/issues/71520
  }, skip: isSafari || isFirefox);
}

/// Creates a pre-laid out one-line paragraph of text.
///
/// Useful in tests that need a simple label to annotate goldens.
ui.Paragraph makeSimpleText(
  String text, {
  String? fontFamily,
  double? fontSize,
  ui.FontStyle? fontStyle,
  ui.FontWeight? fontWeight,
  ui.Color? color,
}) {
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      fontFamily: fontFamily ?? 'Roboto',
      fontSize: fontSize ?? 14,
      fontStyle: fontStyle ?? ui.FontStyle.normal,
      fontWeight: fontWeight ?? ui.FontWeight.normal,
    ),
  );
  builder.pushStyle(ui.TextStyle(color: color ?? const ui.Color(0xFF000000)));
  builder.addText(text);
  builder.pop();
  final ui.Paragraph paragraph = builder.build();
  paragraph.layout(const ui.ParagraphConstraints(width: 10000));
  return paragraph;
}
