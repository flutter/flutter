// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_utils.dart';

void main() {
  late Directory tempDir;
  late Directory projectRoot;

  setUpAll(() {
    tempDir = createResolvedTempDirectorySync('assemble_compilation_error_test.');
    final ProcessResult createResult = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'create',
      '--offline',
      'hello',
    ], workingDirectory: tempDir.path);
    expect(createResult, const ProcessResultMatcher());

    projectRoot = tempDir.childDirectory('hello');
    writeFile(fileSystem.path.join(projectRoot.path, 'lib', 'unsound.dart'), '''
// @dart=2.9

int foo() => 42;
''');
    writeFile(fileSystem.path.join(projectRoot.path, 'lib', 'main.dart'), '''
import 'unsound.dart';

void main() {
  foo();
}
''');
  });

  tearDownAll(() {
    tryToDelete(tempDir);
  });

  test('flutter assemble omits internal target exception on Dart compilation error', () {
    final ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'assemble',
      '-o',
      'build/out',
      '-dTargetPlatform=android-arm64',
      '-dBuildMode=debug',
      'kernel_snapshot_program',
    ], workingDirectory: projectRoot.path);

    final combined = '${result.stdout}${result.stderr}';
    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('lib/unsound.dart:1:1: Error:'));
    expect(combined, isNot(contains('Target kernel_snapshot_program failed')));
  });

  test('flutter build bundle omits internal target exception and stack trace on Dart compilation error', () {
    final ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'build',
      'bundle',
      '--no-pub',
    ], workingDirectory: projectRoot.path);

    final combined = '${result.stdout}${result.stderr}';
    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('lib/unsound.dart:1:1: Error:'));
    expect(result.stderr, contains('Failed to build bundle.'));
    expect(combined, isNot(contains('Target kernel_snapshot_program failed')));
    expect(combined, isNot(contains('KernelSnapshot.build')));
  });
}
