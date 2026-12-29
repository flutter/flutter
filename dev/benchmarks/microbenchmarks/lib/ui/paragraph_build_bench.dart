// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import '../common.dart';

const int _kWarmUpIterations = 2000;
const int _kIterations = 25000;

/// Measures building and disposing a short paragraph without layout or painting.
Future<void> execute() async {
  assert(false, "Don't run benchmarks in debug mode! Use 'flutter run --release'.");

  final style = ParagraphStyle();
  _buildParagraphs(style, _kWarmUpIterations);
  final watch = Stopwatch()..start();
  _buildParagraphs(style, _kIterations);
  watch.stop();

  final printer = BenchmarkResultPrinter();
  printer.addResult(
    description: 'Build and dispose a short paragraph',
    value: watch.elapsedMicroseconds * 1000 / _kIterations,
    unit: 'ns',
    name: 'paragraph_build_short_text_ns',
  );
  printer.printToStdout();
}

void _buildParagraphs(ParagraphStyle style, int count) {
  for (var i = 0; i < count; i++) {
    final builder = ParagraphBuilder(style)..addText('Hello');
    builder.build().dispose();
  }
}
