// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// This test exercises dynamic libraries added to a flutter app or package.
// It covers:
//  * `flutter run`, including hot reload and hot restart
//  * `flutter test`
//  * `flutter build`

@Timeout(Duration(minutes: 10))
library;

import 'dart:io' show ProcessResult;

import 'package:file/file.dart';

import '../../src/common.dart';
import '../test_utils.dart' show ProcessResultMatcher, flutterBin, platform;
import '../transition_test_utils.dart';
import 'native_assets_test_utils.dart';

void main() {
  if (!platform.isMacOS && !platform.isLinux && !platform.isWindows) {
    // TODO(dacoharkes): Implement Fuchsia. https://github.com/flutter/flutter/issues/129757
    return;
  }

  test('flutter test with native assets', () async {
    await inTempDir((Directory tempDirectory) async {
      final Directory packageDirectory = await createTestProject(packageName, tempDirectory);

      final ProcessTestResult result = await runFlutter(
        <String>['test'],
        packageDirectory.path,
        <Transition>[Barrier(RegExp('.* All tests passed!'))],
        logging: false,
      );
      if (result.exitCode != 0) {
        throw Exception(
          'flutter test failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
        );
      }
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/199130.
  test(
    'concurrent flutter test runs with native assets',
    () async {
      await inTempDir((Directory tempDirectory) async {
        final Directory packageDirectory = await createTestProject(packageName, tempDirectory);
        Future<ProcessResult> runTests() => processManager.run(<String>[
          flutterBin,
          'test',
          '--no-pub',
        ], workingDirectory: packageDirectory.path);

        // Fills the hook cache, so that the concurrent runs install their code
        // assets at about the same time.
        expect(await runTests(), const ProcessResultMatcher());

        final List<ProcessResult> results = await Future.wait(<Future<ProcessResult>>[
          for (var i = 0; i < 6; i++) runTests(),
        ]);
        expect(results, everyElement(const ProcessResultMatcher()));
      });
    },
    skip: platform.isWindows, // [intended] Windows cannot replace a loaded library.
  );

  test(
    'flutter test with a native asset whose header has no room for its path',
    () async {
      await inTempDir((Directory tempDirectory) async {
        final Directory packageDirectory = await createTestProject(packageName, tempDirectory);
        await linkMainLibraryWithoutHeaderRoom(packageName, packageDirectory);

        // Logging stays on, so that the result holds the warning.
        final ProcessTestResult result = await runFlutter(
          <String>['test'],
          packageDirectory.path,
          <Transition>[Barrier(RegExp('.* All tests passed!'))],
        );
        if (result.exitCode != 0) {
          throw Exception(
            'flutter test failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
          );
        }
        // Without the warning the header had room after all, and this test
        // would not exercise the fallback.
        expect(result.stderr.join('\n'), contains('keeps its install name "@rpath/m.dylib"'));
        expectTesterKeptInstallName(packageName, packageDirectory);
      });
    },
    skip: !platform.isMacOS, // [intended] Only the macOS tester rewrites install names.
  );
}
