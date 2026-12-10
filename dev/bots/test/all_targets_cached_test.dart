// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as path;

import '../all_targets_cached.dart';
import 'common.dart';

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('all_targets_cached_test.');
  });

  tearDown(() {
    directory.deleteSync(recursive: true);
  });

  // A report as the tool writes it (build_system's PerformanceMeasurement).
  File report(List<bool> skipped) {
    final targets = <String>[
      for (final (int index, bool wasSkipped) in skipped.indexed)
        '{"name":"target_$index","skipped":$wasSkipped,"succeeded":true,"elapsedMilliseconds":${wasSkipped ? 0 : 12}}',
    ];
    return File(path.join(directory.path, 'perf.json'))
      ..writeAsStringSync('{"targets":[${targets.join(',')}]}');
  }

  test('every target skipped is a cached build', () {
    expect(allTargetsCached(report(<bool>[true, true, true])), isTrue);
  });

  test('one target run is not', () {
    expect(allTargetsCached(report(<bool>[true, false, true])), isFalse);
  });

  test('a report without targets is a cached build, as every() has it', () {
    expect(allTargetsCached(report(<bool>[])), isTrue);
  });
}
