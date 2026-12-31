// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('posix')
library;

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_data/basic_project.dart';
import 'test_data/project.dart';
import 'test_data/tests_project.dart';
import 'test_driver.dart';
import 'test_utils.dart';

void main() {
  /// Runs `flutter` with [arguments] in [project], sends it SIGTERM once it prints
  /// [output], and returns its exit code.
  Future<int> terminate(Project project, List<String> arguments, {required String output}) async {
    final Directory tempDir = createResolvedTempDirectorySync('sigterm_test.');
    addTearDown(() => tryToDelete(tempDir));
    await project.setUpIn(tempDir);

    final Process process = await processManager.start(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      ...arguments,
    ], workingDirectory: tempDir.path);
    addTearDown(process.kill);
    transformToLines(process.stderr).listen(printOnFailure);
    final Stream<String> stdout = transformToLines(process.stdout).asBroadcastStream()
      ..listen(printOnFailure);

    await stdout.firstWhere((String line) => line.contains(output));
    ProcessSignal.sigterm.kill(process);
    return process.exitCode;
  }

  // Regression test for https://github.com/flutter/flutter/issues/197721.
  test('flutter test exits with a failure on SIGTERM', () async {
    expect(
      await terminate(TestsProject(), <String>[
        'test',
        '--start-paused',
        'test/test.dart',
      ], output: 'The test process has been started.'),
      143,
    );
  });

  // This command stops the app and finishes on its own when it gets a SIGTERM.
  test('flutter run exits with a failure on SIGTERM', () async {
    expect(
      await terminate(BasicProject(), <String>[
        'run',
        '-dflutter-tester',
      ], output: 'Flutter run key commands.'),
      143,
    );
  });
}
