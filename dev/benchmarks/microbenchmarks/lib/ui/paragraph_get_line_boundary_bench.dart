// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import '../common.dart';

const int _kWarmUpIterations = 1000;
const int _kIterations = 50000;

/// Measures the average time per [Paragraph.getLineBoundary] call on wrapped
/// text and on text with an empty line, excluding paragraph layout.
Future<void> execute() async {
  assert(false, "Don't run benchmarks in debug mode! Use 'flutter run --release'.");

  final wrappedBuilder = ParagraphBuilder(ParagraphStyle())..addText('Test Ahem');
  final Paragraph wrapped = wrappedBuilder.build()
    ..layout(const ParagraphConstraints(width: double.infinity));
  // Choose a width that fits either word on its own with the platform font.
  final constraints = ParagraphConstraints(
    width: (wrapped.minIntrinsicWidth + wrapped.maxIntrinsicWidth) / 2,
  );
  wrapped.layout(constraints);

  final emptyLineBuilder = ParagraphBuilder(ParagraphStyle(textDirection: TextDirection.rtl))
    ..addText('Test\n\nAhem');
  final Paragraph emptyLine = emptyLineBuilder.build()..layout(constraints);

  final printer = BenchmarkResultPrinter();
  try {
    if (wrapped.numberOfLines != 2 || emptyLine.numberOfLines != 3) {
      throw StateError(
        'Expected 2 and 3 lines, got ${wrapped.numberOfLines} and ${emptyLine.numberOfLines}.',
      );
    }
    printer.addResult(
      description: 'Paragraph.getLineBoundary on wrapped text',
      value: _measure(wrapped, const <TextPosition>[
        TextPosition(offset: 5),
        TextPosition(offset: 5, affinity: TextAffinity.upstream),
        TextPosition(offset: 0),
        TextPosition(offset: 9),
      ]),
      unit: 'ns per call',
      name: 'paragraph_get_line_boundary_wrapped_ns',
    );
    printer.addResult(
      description: 'Paragraph.getLineBoundary on text with an empty line',
      value: _measure(emptyLine, const <TextPosition>[
        TextPosition(offset: 5),
        TextPosition(offset: 5, affinity: TextAffinity.upstream),
        TextPosition(offset: 4),
        TextPosition(offset: 6),
      ]),
      unit: 'ns per call',
      name: 'paragraph_get_line_boundary_empty_line_ns',
    );
  } finally {
    wrapped.dispose();
    emptyLine.dispose();
  }
  printer.printToStdout();
}

double _measure(Paragraph paragraph, List<TextPosition> positions) {
  int run(int iterations) {
    var checksum = 0;
    for (var i = 0; i < iterations; i += 1) {
      for (final position in positions) {
        final TextRange line = paragraph.getLineBoundary(position);
        checksum += line.start + line.end;
      }
    }
    return checksum;
  }

  final int warmUp = run(_kWarmUpIterations);
  final watch = Stopwatch()..start();
  final int checksum = run(_kIterations);
  watch.stop();
  if (checksum * _kWarmUpIterations != warmUp * _kIterations) {
    throw StateError('Line boundaries changed after warm-up.');
  }
  return watch.elapsedMicroseconds * 1000 / (_kIterations * positions.length);
}
