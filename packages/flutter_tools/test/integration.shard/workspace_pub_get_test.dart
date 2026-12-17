// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:file/file.dart';
import 'package:process/process.dart';

import '../src/common.dart';
import 'isolated/native_assets_test_utils.dart';
import 'test_utils.dart';

const _pubCacheEnvKey = 'PUB_CACHE';
const _confirmationPrompt = 'Are you sure?';
const _confirmationTimeout = Duration(seconds: 30);

void main() {
  const ProcessManager processManager = LocalProcessManager();

  testWithoutContext(
    'flutter tools correctly skip pub get when resolution is up-to-date in a workspace',
    () async {
      await inTempDir((Directory tempDir) async {
        final Directory workspaceDir = tempDir.childDirectory('my_workspace');
        final Directory appDir = workspaceDir.childDirectory('packages').childDirectory('my_app');

        // 1. Create workspace root pubspec
        workspaceDir.createSync(recursive: true);
        workspaceDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_workspace
environment:
  sdk: ^3.10.0-0
workspace:
  - packages/my_app
''');

        // 2. Create sub-package app pubspec and main.dart
        appDir.createSync(recursive: true);
        appDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: ^3.10.0-0
resolution: workspace
dependencies:
  flutter:
    sdk: flutter
''');
        appDir.childDirectory('lib').childFile('main.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}');

        // 3. Run initial pub get to resolve the workspace
        final io.ProcessResult getResult = await processManager.run(<String>[
          flutterBin,
          '--verbose',
          'pub',
          'get',
        ], workingDirectory: appDir.path);
        expect(
          getResult.exitCode,
          0,
          reason: 'Initial pub get failed:\n${getResult.stderr}\n${getResult.stdout}',
        );

        // Validate workspace output structure
        expect(
          workspaceDir.childDirectory('.dart_tool').childFile('package_config.json').existsSync(),
          true,
        );
        expect(workspaceDir.childFile('pubspec.lock').existsSync(), true);
        expect(
          appDir
              .childDirectory('.dart_tool')
              .childDirectory('pub')
              .childFile('workspace_ref.json')
              .existsSync(),
          true,
        );

        // 4. Run flutter analyze once to populate any SDK caches/unpacks
        final io.ProcessResult analyzeResultPrep = await processManager.run(<String>[
          flutterBin,
          '--verbose',
          'analyze',
        ], workingDirectory: appDir.path);
        io.stderr.writeln(
          'PREP ANALYZE OUTPUT:\n${analyzeResultPrep.stdout}\n${analyzeResultPrep.stderr}',
        );

        // 5. Run flutter analyze again and verify that it skips pub get
        final io.ProcessResult analyzeResult1 = await processManager.run(<String>[
          flutterBin,
          '--verbose',
          'analyze',
        ], workingDirectory: appDir.path);

        expect(analyzeResult1.exitCode, 0);
        expect(
          analyzeResult1.stdout.toString(),
          contains('Skipping pub get: resolution up-to-date.'),
        );
        expect(analyzeResult1.stdout.toString(), isNot(contains('get --example')));

        // 6. Dirty the pubspec to invalidate resolution
        appDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: ^3.10.0-0
resolution: workspace
dependencies:
  flutter:
    sdk: flutter
# Dirty comment to trigger out-of-date resolution
''');

        // 7. Run flutter analyze again and verify it does NOT skip pub get
        final io.ProcessResult analyzeResult2 = await processManager.run(<String>[
          flutterBin,
          '--verbose',
          'analyze',
        ], workingDirectory: appDir.path);

        expect(analyzeResult2.exitCode, 0);
        expect(
          analyzeResult2.stdout.toString(),
          isNot(contains('Skipping pub get: resolution up-to-date.')),
        );
        expect(analyzeResult2.stdout.toString(), contains('get --example'));
      });
    },
  );

  // Co-located on 3.50 to keep 120 integration.shard files so swift_package_manager_test.dart
  // stays in shard 2, avoiding an unrelated SwiftPM relative-path bug in test_test.dart.
  group('pub cache clean', () {
    setUpAll(() async {
      // Ensure the flutter_tools snapshot is up to date before invoking flutter
      // with an empty temporary PUB_CACHE.
      final io.ProcessResult result = await processManager.run(<String>[flutterBin, '--version']);
      expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}\nstdout:\n${result.stdout}');
    });

    testWithoutContext('flutter pub cache clean accepts confirmation input on stdin', () async {
      final Directory tempPubCache = createResolvedTempDirectorySync('pub_cache_clean_test.');
      addTearDown(() => tryToDelete(tempPubCache));

      final Directory cachedPackageDir = tempPubCache
          .childDirectory('hosted')
          .childDirectory('pub.dev')
          .childDirectory('foo-1.0.0');
      cachedPackageDir.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: foo\n');

      final io.Process process = await processManager.start(
        <String>[flutterBin, 'pub', 'cache', 'clean'],
        environment: <String, String>{_pubCacheEnvKey: tempPubCache.path},
      );

      final stdoutBuffer = StringBuffer();
      final stderrBuffer = StringBuffer();
      final promptReceived = Completer<void>();

      final StreamSubscription<String> stdoutSub = process.stdout.transform(utf8.decoder).listen((
        String chunk,
      ) {
        stdoutBuffer.write(chunk);
        if (!promptReceived.isCompleted && stdoutBuffer.toString().contains(_confirmationPrompt)) {
          promptReceived.complete();
        }
      });
      final StreamSubscription<String> stderrSub = process.stderr
          .transform(utf8.decoder)
          .listen(stderrBuffer.write);
      final Future<void> stdoutDone = stdoutSub.asFuture<void>();
      final Future<void> stderrDone = stderrSub.asFuture<void>();

      try {
        await promptReceived.future.timeout(
          _confirmationTimeout,
          onTimeout: () {
            process.kill();
            fail(
              'Timed out waiting for confirmation prompt.\n'
              'stdout:\n$stdoutBuffer\n'
              'stderr:\n$stderrBuffer',
            );
          },
        );

        process.stdin.writeln('y');
        await process.stdin.flush();
        await process.stdin.close();

        final int exitCode = await process.exitCode.timeout(
          _confirmationTimeout,
          onTimeout: () {
            process.kill();
            fail(
              'flutter pub cache clean hung after confirming with "y".\n'
              'stdout:\n$stdoutBuffer\n'
              'stderr:\n$stderrBuffer',
            );
          },
        );

        await stdoutDone;
        await stderrDone;

        expect(exitCode, 0, reason: 'stdout:\n$stdoutBuffer\nstderr:\n$stderrBuffer');
        expect(stdoutBuffer.toString(), contains('Removing pub cache directory'));
        expect(cachedPackageDir.existsSync(), isFalse);
      } finally {
        await stdoutSub.cancel();
        await stderrSub.cancel();
      }
    });
  });
}
