// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('posix')
library;

import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_data/tools_entrypoint_env.dart';
import 'test_utils.dart';

final String flutterRootPath = getFlutterRoot();
final Directory flutterRoot = fileSystem.directory(flutterRootPath);

Future<void> main() async {
  test('verify terminating flutter/bin/dart terminates the underlying dart process', () async {
    final childReadyCompleter = Completer<void>();
    var stdout = '';
    final Process process = await processManager.start(<String>[
      dartBash.path,
      listenForSigtermScript.path,
    ]);
    final Future<Object?> stdoutFuture = process.stdout.transform<String>(utf8.decoder).forEach((
      String str,
    ) {
      stdout += str;
      if (stdout.contains('Ready to receive signals') && !childReadyCompleter.isCompleted) {
        childReadyCompleter.complete();
      }
    });
    // Ensure that the child app has registered its signal handler
    await childReadyCompleter.future;
    final bool killSuccess = process.kill();
    expect(killSuccess, true);
    // Wait for stdout to complete
    await stdoutFuture;
    // Ensure child exited successfully
    expect(
      await process.exitCode,
      0,
      reason:
          'child process exited with code ${await process.exitCode}, and '
          'stdout:\n$stdout',
    );
    expect(stdout, contains('Successfully received SIGTERM!'));
  });

  test('shared.sh does not compile flutter tool if PROG_NAME=dart', () async {
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync('bash_entrypoint_test');
    try {
      // bash script checks it is in a git repo
      ProcessResult result = await processManager.run(<String>[
        'git',
        'init',
      ], workingDirectory: tempDir.path);
      expect(result, const ProcessResultMatcher());
      result = await processManager.run(<String>[
        'git',
        'commit',
        '--allow-empty',
        '-m',
        'init commit',
      ], workingDirectory: tempDir.path);
      expect(result, const ProcessResultMatcher());

      // copy dart and shared.sh to temp dir
      final File trueSharedSh = flutterRoot
          .childDirectory('bin')
          .childDirectory('internal')
          .childFile('shared.sh');
      final File fakeSharedSh =
          (tempDir.childDirectory('bin').childDirectory('internal')..createSync(recursive: true))
              .childFile('shared.sh');
      trueSharedSh.copySync(fakeSharedSh.path);
      final File fakeDartBash = tempDir.childDirectory('bin').childFile('dart');
      dartBash.copySync(fakeDartBash.path);
      // mark dart executable
      makeExecutable(fakeDartBash);

      // create no-op fake update_dart_sdk.sh script
      final File updateDartSdk =
          tempDir.childDirectory('bin').childDirectory('internal').childFile('update_dart_sdk.sh')
            ..writeAsStringSync('''
#!/usr/bin/env bash

echo downloaded dart sdk
''');
      makeExecutable(updateDartSdk);

      final File updateEngine =
          tempDir
              .childDirectory('bin')
              .childDirectory('internal')
              .childFile('update_engine_version.sh')
            ..writeAsStringSync('''
#!/usr/bin/env bash

echo engine version
''');
      makeExecutable(updateEngine);

      // create a fake dart runtime
      final File dartBin =
          (tempDir
                  .childDirectory('bin')
                  .childDirectory('cache')
                  .childDirectory('dart-sdk')
                  .childDirectory('bin')
                ..createSync(recursive: true))
              .childFile('dart');
      dartBin.writeAsStringSync('''
#!/usr/bin/env bash

echo executed dart binary
''');
      makeExecutable(dartBin);

      result = await processManager.run(<String>[fakeDartBash.path]);
      expect(result, const ProcessResultMatcher());
      expect(
        (result.stdout as String).split('\n'),
        // verify we ran updateDartSdk and dartBin
        containsAll(<String>['downloaded dart sdk', 'executed dart binary']),
      );

      // Verify we did not try to compile the flutter_tool
      expect(result.stderr, isNot(contains('Building flutter tool...')));
    } finally {
      tryToDelete(tempDir);
    }
  });

  // Regresion test for https://github.com/flutter/flutter/issues/171024.
  test('shared.sh does not rebuild the flutter tool on a no-op pub upgrade', () async {
    setupToolsEntrypointNewerPubpsec();

    // Run flutter --version, observe we rebuild the tool.
    ProcessResult result = await processManager.run(<String>[flutterBash.path, '--version']);
    expect(result.stderr, contains('Building flutter tool'));

    // Now do it again.
    result = await processManager.run(<String>[flutterBash.path, '--version']);
    expect(result.stderr, isNot(contains('Building flutter tool...')));
  });

  // Regression test for https://github.com/flutter/flutter/issues/195791.
  test(
    'shared.sh ignores inherited git environment variables without modifying them for dart',
    () async {
      final Directory tempDir = createResolvedTempDirectorySync('bash_entrypoint_test.');
      addTearDown(() => tryToDelete(tempDir));

      final Directory sdkDir = tempDir.childDirectory('sdk')..createSync();
      final Directory otherRepoDir = tempDir.childDirectory('other_repo')..createSync();

      Future<String> initRepo(Directory dir) async {
        for (final args in const <List<String>>[
          <String>['init', '--initial-branch=master'],
          <String>['add', '.'],
          <String>[
            '-c',
            'user.email=test@example.com',
            '-c',
            'user.name=Test User',
            'commit',
            '--allow-empty',
            '-m',
            'init commit',
          ],
        ]) {
          expect(
            await processManager.run(<String>['git', ...args], workingDirectory: dir.path),
            const ProcessResultMatcher(),
          );
        }
        final ProcessResult head = await processManager.run(const <String>[
          'git',
          'rev-parse',
          'HEAD',
        ], workingDirectory: dir.path);
        expect(head, const ProcessResultMatcher());
        return (head.stdout as String).trim();
      }

      // Copy real entrypoint and internal scripts into the isolated SDK.
      final Directory realInternalDir = flutterRoot
          .childDirectory('bin')
          .childDirectory('internal');
      final Directory fakeInternalDir = sdkDir.childDirectory('bin').childDirectory('internal')
        ..createSync(recursive: true);
      realInternalDir.childFile('shared.sh').copySync(fakeInternalDir.childFile('shared.sh').path);
      final File fakeUpdateEngine = realInternalDir
          .childFile('update_engine_version.sh')
          .copySync(fakeInternalDir.childFile('update_engine_version.sh').path);
      final File fakeContentAwareHash = realInternalDir
          .childFile('content_aware_hash.sh')
          .copySync(fakeInternalDir.childFile('content_aware_hash.sh').path);
      final File fakeDartBash = dartBash.copySync(
        sdkDir.childDirectory('bin').childFile('dart').path,
      );
      makeExecutable(fakeUpdateEngine);
      makeExecutable(fakeContentAwareHash);
      makeExecutable(fakeDartBash);

      // Fail loudly if cache invalidation unexpectedly tries to update the Dart SDK.
      final File fakeUpdateDartSdk = fakeInternalDir.childFile('update_dart_sdk.sh')
        ..writeAsStringSync('''
#!/usr/bin/env bash
echo unexpected update_dart_sdk >&2
exit 1
''');
      makeExecutable(fakeUpdateDartSdk);

      // Minimal tracked files required by content_aware_hash.sh.
      sdkDir.childFile('DEPS').createSync();
      sdkDir.childDirectory('engine').childFile('README.md').createSync(recursive: true);

      final String sdkHead = await initRepo(sdkDir);
      final String otherHead = await initRepo(otherRepoDir);
      expect(otherHead, isNot(equals(sdkHead)));

      // Populate warm cache files and ensure pubspec.lock is newer than pubspec.yaml.
      final Directory fakeToolsDir =
          sdkDir.childDirectory('packages').childDirectory('flutter_tools')
            ..createSync(recursive: true);
      final now = DateTime.now();
      fakeToolsDir.childFile('pubspec.yaml')
        ..createSync()
        ..setLastModifiedSync(now.subtract(const Duration(hours: 1)));
      fakeToolsDir.childFile('pubspec.lock')
        ..createSync()
        ..setLastModifiedSync(now);

      final Directory cacheDir = sdkDir.childDirectory('bin').childDirectory('cache')
        ..createSync(recursive: true);
      cacheDir.childFile('flutter_tools.snapshot').writeAsStringSync('dummy snapshot');
      final File stampFile = cacheDir.childFile('flutter_tools.stamp')
        ..writeAsStringSync('$sdkHead:\n');
      final File versionJson = cacheDir.childFile('flutter.version.json')
        ..writeAsStringSync('{"flutterVersion":"0.0.0"}\n');
      final File legacyVersion = sdkDir.childFile('version')..writeAsStringSync('0.0.0\n');

      // Fake dart binary prints the inherited GIT_* environment variables.
      final File fakeDartBin =
          (cacheDir.childDirectory('dart-sdk').childDirectory('bin')..createSync(recursive: true))
              .childFile('dart');
      fakeDartBin.writeAsStringSync(r'''
#!/usr/bin/env bash
for var in GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_QUARANTINE_PATH GIT_COMMON_DIR; do
  printf '%s=%s\n' "$var" "${!var}"
done
''');
      makeExecutable(fakeDartBin);

      final Directory otherGitDir = otherRepoDir.childDirectory('.git');
      final Directory otherObjectsDir = otherGitDir.childDirectory('objects');
      final allGitEnv = <String, String>{
        'GIT_DIR': otherGitDir.path,
        'GIT_INDEX_FILE': otherGitDir.childFile('index').path,
        'GIT_WORK_TREE': otherRepoDir.path,
        'GIT_OBJECT_DIRECTORY': otherObjectsDir.path,
        'GIT_ALTERNATE_OBJECT_DIRECTORIES': otherObjectsDir.path,
        'GIT_QUARANTINE_PATH': otherObjectsDir.path,
        'GIT_COMMON_DIR': otherGitDir.path,
      };

      for (final gitEnv in <Map<String, String>>[
        <String, String>{'GIT_DIR': otherGitDir.path},
        allGitEnv,
      ]) {
        final ProcessResult result = await processManager.run(
          <String>[fakeDartBash.path],
          environment: <String, String>{
            ...gitEnv,
            'FLUTTER_PREBUILT_ENGINE_VERSION': '',
            'FLUTTER_TOOL_ARGS': '',
          },
        );
        expect(result, const ProcessResultMatcher());
        expect(versionJson.existsSync(), isTrue);
        expect(legacyVersion.existsSync(), isTrue);
        expect(stampFile.readAsStringSync().trim(), '$sdkHead:');
        for (final MapEntry(:key, :value) in gitEnv.entries) {
          expect(result.stdout, contains('$key=$value'));
        }
      }
    },
  );
}

// A test Dart app that will run until it receives SIGTERM
File get listenForSigtermScript {
  return flutterRoot
      .childDirectory('packages')
      .childDirectory('flutter_tools')
      .childDirectory('test')
      .childDirectory('integration.shard')
      .childDirectory('test_data')
      .childFile('listen_for_sigterm.dart')
      .absolute;
}

// The executable bash entrypoint for the Dart binary.
File get dartBash {
  return flutterRoot.childDirectory('bin').childFile('dart').absolute;
}

// The executable bash entrypoint for the Flutter binary.
File get flutterBash {
  return flutterRoot.childDirectory('bin').childFile('flutter').absolute;
}

void makeExecutable(File file) {
  final ProcessResult result = processManager.runSync(<String>['chmod', '+x', file.path]);
  expect(result, const ProcessResultMatcher());
}
