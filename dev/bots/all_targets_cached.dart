// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

/// Whether every target of a build's performance report was skipped: what
/// `flutter build --performance-measurement-file=<file>` writes when the
/// build, the second of two in a row, found nothing to do.
bool allTargetsCached(File performanceFile) {
  final data = json.decode(performanceFile.readAsStringSync()) as Map<String, Object?>;
  final List<Map<String, Object?>> targets = (data['targets']! as List<Object?>)
      .cast<Map<String, Object?>>();
  return targets.every((Map<String, Object?> element) => element['skipped'] == true);
}

/// `dart all_targets_cached.dart <performance file>`: exits with 1, the
/// report printed, unless [allTargetsCached].
///
/// The check test.dart's build tests make after a second build, for the
/// builds that run as Bazel tests (packages/flutter_tools/BUILD.bazel's
/// build shard), whose commands are the tool's and this.
void main(List<String> arguments) {
  if (arguments.length != 1) {
    stderr.writeln('usage: dart all_targets_cached.dart <performance measurement file>');
    exit(64);
  }
  final file = File(arguments.single);
  if (!allTargetsCached(file)) {
    stderr.writeln('Not all build targets cached after second run.');
    stderr.writeln(
      'The target performance data was: ${file.readAsStringSync().replaceAll('},', '},\n')}',
    );
    exit(1);
  }
}
