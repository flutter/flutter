// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('posix')
library;

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_data/tests_project.dart';
import 'test_driver.dart';
import 'test_utils.dart';

// Regression tests for https://github.com/flutter/flutter/issues/199143.
void main() {
  late Directory projectDir;
  late Directory toolTempDir;

  setUp(() async {
    projectDir = createResolvedTempDirectorySync('test_hangup_test.');
    toolTempDir = projectDir.childDirectory('tmp')..createSync();
    await TestsProject().setUpIn(projectDir);
    projectDir.childFile('wait').createSync();
    writeFile(fileSystem.path.join(projectDir.path, 'test', 'waiting_test.dart'), _waitingTest);
  });

  tearDown(() {
    tryToDelete(projectDir);
  });

  final flutterTest = <String>[
    flutterBin,
    ...getLocalEngineArguments(),
    'test',
    'test/waiting_test.dart',
  ];

  /// Runs [command] until the test is running.
  ///
  /// Returns the process and the pid of flutter_tester.
  Future<(Process, int)> start(List<String> command) async {
    final Process process = await processManager.start(
      command,
      workingDirectory: projectDir.path,
      environment: <String, String>{'TMPDIR': toolTempDir.path},
    );
    addTearDown(process.kill);
    final Stream<String> output = transformToLines(process.stdout).asBroadcastStream()
      ..listen(printOnFailure);
    const prefix = 'flutter_tester pid: ';
    final String line = await output.firstWhere((String line) => line.startsWith(prefix));
    final int testerPid = int.parse(line.substring(prefix.length));
    addTearDown(() => ProcessSignal.sigkill.send(testerPid));
    return (process, testerPid);
  }

  test('flutter test cleans up on SIGHUP', () async {
    final (Process process, int testerPid) = await start(flutterTest);
    final Future<List<String>> errors = transformToLines(process.stderr).toList();

    ProcessSignal.sighup.kill(process);

    expect(await process.exitCode, 129);
    expect(await errors, isNot(contains(contains('unhandled error during finalization of test'))));
    // Sending a signal only succeeds if the process still exists.
    expect(ProcessSignal.sigkill.send(testerPid), isFalse);
    expect(
      toolTempDir.listSync().map((FileSystemEntity entity) => entity.basename),
      isNot(contains(startsWith('flutter_tools.'))),
    );
  });

  test('nohup flutter test keeps running on SIGHUP', () async {
    final (Process process, _) = await start(<String>['nohup', ...flutterTest]);

    ProcessSignal.sighup.kill(process);
    projectDir.childFile('wait').deleteSync();

    expect(await process.exitCode, 0);
  });
}

/// A test that prints for as long as the project has a file called `wait`.
const _waitingTest = r'''
  import 'dart:io';

  import 'package:flutter_test/flutter_test.dart';

  void main() {
    test('waits', () async {
      while (File('wait').existsSync()) {
        print('flutter_tester pid: $pid');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
  }
''';
