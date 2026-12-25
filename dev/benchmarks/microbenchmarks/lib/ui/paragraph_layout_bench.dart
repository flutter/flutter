// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import '../common.dart';

const int _kWarmUpIterations = 50;

/// Larger than SkParagraph's 128-entry ParagraphCache, so cycling through the
/// pool never hits the cache.
const int _kPoolSize = 256;
const Duration _kCaseDuration = Duration(seconds: 1);

/// Benchmarks building and laying out uncached [Paragraph]s in several scripts
/// and locales, so Unicode analysis (finding characters, words, and line
/// breaks) and shaping (picking glyphs) run on every iteration.
Future<void> execute() async {
  assert(false, "Don't run benchmarks in debug mode! Use 'flutter run --release'.");

  final printer = BenchmarkResultPrinter();
  // Measures fixed per-paragraph overhead on a short label.
  _measure(
    printer,
    name: 'paragraph_layout_short_latin_iteration',
    description: 'Paragraph layout (short Latin)',
    text: 'Settings ',
  );
  // Measures CJK (Chinese/Japanese/Korean) segmentation and font fallback on a
  // short label.
  _measure(
    printer,
    name: 'paragraph_layout_short_cjk_iteration',
    description: 'Paragraph layout (short CJK)',
    text: '設定画面 ',
  );
  // Measures line wrapping at spaces on long Latin text.
  _measure(
    printer,
    name: 'paragraph_layout_long_latin_iteration',
    description: 'Paragraph layout (long Latin)',
    text:
        'The quick brown fox jumps over the lazy dog while Flutter analyzes and '
        'lays out multilingual paragraphs across varying screen widths. ',
    repeat: 8,
  );
  const longCjk = '今日はとても良い天気ですね。日本語の長い文章を解析して行の折り返しや単語の境界を計算します。';
  // Measures dictionary-based line breaking on long CJK text (no spaces).
  _measure(
    printer,
    name: 'paragraph_layout_long_cjk_iteration',
    description: 'Paragraph layout (long CJK)',
    text: longCjk,
    repeat: 8,
  );
  // Same CJK text with an explicit locale; measures the uncached-tokenizer path
  // on backends like Apple.
  _measure(
    printer,
    name: 'paragraph_layout_long_cjk_ja_locale_iteration',
    description: 'Paragraph layout (long CJK, ja-JP locale)',
    text: longCjk,
    repeat: 8,
    locale: const Locale('ja', 'JP'),
  );
  // Measures right-to-left reordering and cursive shaping on Arabic mixed with
  // Latin.
  _measure(
    printer,
    name: 'paragraph_layout_long_arabic_iteration',
    description: 'Paragraph layout (long Arabic BiDi)',
    text: 'مرحبا بالعالم! هذا نص عربي طويل مع Flutter 123 لاختبار تخطيط الفقرات. ',
    repeat: 8,
  );
  // Measures multi-codepoint emoji (👨‍👩‍👦, flags, keycaps) and emoji font
  // fallback.
  _measure(
    printer,
    name: 'paragraph_layout_emoji_iteration',
    description: 'Paragraph layout (emoji clusters)',
    text: 'Hello 👋 family 👨‍👩‍👦 flag 🏳️‍🌈 keycap 1️⃣ 2️⃣ 3️⃣ ',
    repeat: 8,
  );
  // Measures word-boundary lookup at '良' (offset 6), computed on demand rather
  // than during layout.
  _measure(
    printer,
    name: 'paragraph_layout_word_boundary_cjk_iteration',
    description: 'Paragraph layout + word boundary (CJK)',
    text: '今日はとても良い天気ですね。',
    wordBoundaryOffset: 6,
  );
  printer.printToStdout();
}

/// Times fresh paragraph layout of `text * repeat` (plus an optional UTF-16
/// [wordBoundaryOffset] lookup) and records the mean to [printer].
void _measure(
  BenchmarkResultPrinter printer, {
  required String name,
  required String description,
  required String text,
  int repeat = 1,
  Locale? locale,
  int? wordBoundaryOffset,
}) {
  // Built outside the timed loop. The trailing space in each sample separates
  // repeats and the appended index.
  final String repeated = text * repeat;
  final texts = List<String>.generate(_kPoolSize, (int i) => '$repeated$i', growable: false);
  // No fontFamily, so the platform default font and fallback are used.
  final style = ParagraphStyle(fontSize: 16, locale: locale);
  // Narrow phone-like width so repeated strings wrap across multiple lines.
  const constraints = ParagraphConstraints(width: 300);

  void runOnce(int i) {
    final builder = ParagraphBuilder(style)..addText(texts[i % texts.length]);
    final Paragraph paragraph = builder.build();
    try {
      paragraph.layout(constraints);
      if (wordBoundaryOffset != null) {
        paragraph.getWordBoundary(TextPosition(offset: wordBoundaryOffset));
      }
    } finally {
      paragraph.dispose();
    }
  }

  for (var i = 0; i < _kWarmUpIterations; i += 1) {
    runOnce(i);
  }

  var iterations = 0;
  final watch = Stopwatch()..start();
  do {
    runOnce(iterations);
    iterations += 1;
  } while (watch.elapsed < _kCaseDuration);
  watch.stop();

  printer.addResult(
    description: description,
    value: watch.elapsedMicroseconds / iterations,
    unit: 'µs per iteration',
    name: name,
  );
}
