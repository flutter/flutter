// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('windows')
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
  // Regression test for https://github.com/flutter/flutter/issues/132592
  test('flutter/bin/dart updates the Dart SDK without hanging', () async {
    // Run the Dart entrypoint once to ensure the Dart SDK is downloaded.
    await runDartBatch();

    expect(dartSdkStamp.existsSync(), true);

    // Remove the Dart SDK stamp and run the Dart entrypoint again to trigger
    // the Dart SDK update.
    dartSdkStamp.deleteSync();
    final Future<String> runFuture = runDartBatch();
    final timer = Timer(const Duration(minutes: 5), () {
      // This print is useful for people debugging this test. Normally we would
      // avoid printing in a test but this is an exception because it's useful
      // ambient information.
      // ignore: avoid_print
      print(
        'The Dart batch entrypoint did not complete after 5 minutes. '
        'Historically this is a sign that 7-Zip zip extraction is waiting for '
        'the user to confirm they would like to overwrite files. '
        "This likely means the test isn't a flake and will fail. "
        'See: https://github.com/flutter/flutter/issues/132592',
      );
    });

    final String output = await runFuture;
    timer.cancel();

    // Check the Dart SDK was re-downloaded and extracted.
    // If 7-Zip is installed, unexpected overwrites causes this to hang.
    // If 7-Zip is not installed, unexpected overwrites results in error messages.
    // See: https://github.com/flutter/flutter/issues/132592
    expect(dartSdkStamp.existsSync(), true);
    expect(output, contains('Downloading Dart SDK from Flutter engine ...'));
    // Do not assert on the exact unzipping method, as this could change on CI
    expect(output, contains(RegExp(r'Expanding downloaded archive with (.*)...')));
    expect(output, isNot(contains('Use the -Force parameter' /* Luke */)));
  });

  // Regresion test for https://github.com/flutter/flutter/issues/171024.
  test('shared.bat does not rebuild the flutter tool on a no-op pub upgrade', () async {
    setupToolsEntrypointNewerPubpsec();

    // Run flutter --version, observe we rebuild the tool.
    ProcessResult result = await processManager.run(<String>[flutterBatch.path, '--version']);
    expect(result.stderr, contains('Building flutter tool'));

    // Now do it again.
    result = await processManager.run(<String>[flutterBatch.path, '--version']);
    expect(result.stderr, isNot(contains('Building flutter tool...')));
  });

  // Regression test for https://github.com/flutter/flutter/issues/197389.
  test('dart.bat adds bundled mingit to PATH and checks for git', () async {
    final Directory tempDir = createResolvedTempDirectorySync('batch_entrypoint_test.');
    addTearDown(() => tryToDelete(tempDir));

    // Copy the real dart.bat into a temp directory acting as FLUTTER_ROOT so we
    // can test with and without bin\mingit and without modifying the real
    // Flutter repo checkout.
    final String tempDartBatchPath = fileSystem.path.join(tempDir.path, 'bin', 'dart.bat');
    writeFile(tempDartBatchPath, dartBatch.readAsStringSync());

    // Stub shared.bat to verify git is on PATH.
    writeFile(
      fileSystem.path.join(tempDir.path, 'bin', 'internal', 'shared.bat'),
      // There's deliberately no /B after EXIT here because we want to exit the
      // whole process and not fall back to dart.bat's normal behaviour (which
      // would try to invoke a non-existent dart.exe in the temp SDK folder).
      '@ECHO off\r\nWHERE git\r\nEXIT %ERRORLEVEL%\r\n',
    );

    // Strip PATH down to System32 and WindowsPowerShell so any git installed
    // on the local system doesn't affect the results (but WHERE and
    // powershell.exe are still available).
    final String systemRoot = platform.environment['SystemRoot'] ?? r'C:\Windows';
    final environment = <String, String>{
      for (final MapEntry<String, String> entry in platform.environment.entries)
        if (entry.key.toUpperCase() != 'PATH') entry.key: entry.value,
      'PATH': <String>[
        fileSystem.path.join(systemRoot, 'System32'),
        fileSystem.path.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0'),
      ].join(';'),
    };

    // A helper to run bin/dart.bat with the reduced PATH.
    Future<ProcessResult> runDartWithReducedPath() {
      return processManager.run(
        <String>[tempDartBatchPath],
        workingDirectory: tempDir.path,
        environment: environment,
        includeParentEnvironment: false,
      );
    }

    // Without bundled mingit, dart.bat fails with a clear error (this verifies
    // the test isn't false-passing due to a system git).
    expect(
      await runDartWithReducedPath(),
      const ProcessResultMatcher(
        exitCode: 1,
        stdoutPattern: 'Error: Unable to find git in your PATH.',
      ),
    );

    // Create a stub mingit.
    final String mingitPath = fileSystem.path.join(tempDir.path, 'bin', 'mingit', 'cmd', 'git.bat');
    writeFile(mingitPath, '@ECHO off\r\n');

    // With mingit, dart.bat should run without any error and include the path
    // to the bundled mingit.
    expect(await runDartWithReducedPath(), ProcessResultMatcher(stdoutPattern: mingitPath));
  });

  // Regression test for https://github.com/flutter/flutter/issues/195791.
  test(
    'shared.bat ignores inherited git environment variables without modifying them for dart',
    () async {
      final Directory tempDir = createResolvedTempDirectorySync('batch_entrypoint_test.');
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
      final File fakeDartBatch = dartBatch.copySync(
        sdkDir.childDirectory('bin').childFile('dart.bat').path,
      );
      for (final script in const <String>[
        'shared.bat',
        'update_engine_version.ps1',
        'content_aware_hash.ps1',
        'exit_with_errorlevel.bat',
      ]) {
        realInternalDir.childFile(script).copySync(fakeInternalDir.childFile(script).path);
      }

      // Pin a tracked engine version so update_engine_version.ps1 exercises git
      // without needing to download a Dart SDK.
      const testEngineVersion = 'test-engine-version';
      fakeInternalDir.childFile('engine.version').writeAsStringSync(testEngineVersion);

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
      cacheDir.childFile('engine-dart-sdk.stamp').writeAsStringSync('$testEngineVersion\r\n');
      cacheDir.childFile('flutter_tools.snapshot').writeAsStringSync('dummy snapshot');
      final File stampFile = cacheDir.childFile('flutter_tools.stamp')
        ..writeAsStringSync('"$sdkHead:"\r\n');
      final File versionJson = cacheDir.childFile('flutter.version.json')
        ..writeAsStringSync('{"flutterVersion":"0.0.0"}\r\n');
      final File legacyVersion = sdkDir.childFile('version')..writeAsStringSync('0.0.0\r\n');

      // Link the real Dart SDK into the temp cache (unlinked first on teardown).
      final Link dartSdkLink = cacheDir.childLink('dart-sdk')
        ..createSync(
          flutterRoot.childDirectory('bin').childDirectory('cache').childDirectory('dart-sdk').path,
        );
      addTearDown(() {
        if (dartSdkLink.existsSync()) {
          dartSdkLink.deleteSync();
        }
      });

      final File printEnvScript = tempDir.childFile('print_env.dart')
        ..writeAsStringSync(r'''
import 'dart:io';

void main() {
  for (final key in const <String>[
    'GIT_DIR',
    'GIT_INDEX_FILE',
    'GIT_WORK_TREE',
    'GIT_OBJECT_DIRECTORY',
    'GIT_ALTERNATE_OBJECT_DIRECTORIES',
    'GIT_QUARANTINE_PATH',
    'GIT_COMMON_DIR',
  ]) {
    stdout.writeln('$key=${Platform.environment[key] ?? ''}');
  }
}
''');

      final baseEnv = <String, String>{
        for (final MapEntry(:key, :value) in platform.environment.entries)
          if (key.toUpperCase() != 'FLUTTER_TOOL_ARGS' &&
              key.toUpperCase() != 'FLUTTER_PREBUILT_ENGINE_VERSION')
            key: value,
      };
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
          <String>[fakeDartBatch.path, printEnvScript.path],
          environment: <String, String>{...baseEnv, ...gitEnv},
          includeParentEnvironment: false,
        );
        expect(result, const ProcessResultMatcher());
        expect(result.stderr, isNot(contains('Building flutter tool...')));
        expect(versionJson.existsSync(), isTrue);
        expect(legacyVersion.existsSync(), isTrue);
        expect(stampFile.readAsStringSync().trim(), '"$sdkHead:"');
        for (final MapEntry(:key, :value) in gitEnv.entries) {
          expect(result.stdout, contains('$key=$value'));
        }
      }
    },
  );
}

Future<String> runDartBatch() async {
  var output = '';
  final Process process = await processManager.start(<String>[dartBatch.path]);
  final Future<Object?> stdoutFuture = process.stdout.transform<String>(utf8.decoder).forEach((
    String str,
  ) {
    output += str;
  });
  final Future<Object?> stderrFuture = process.stderr.transform<String>(utf8.decoder).forEach((
    String str,
  ) {
    output += str;
  });

  // Wait for the output to complete
  await Future.wait(<Future<Object?>>[stdoutFuture, stderrFuture]);
  // Ensure child exited successfully
  expect(
    await process.exitCode,
    0,
    reason:
        'child process exited with code ${await process.exitCode}, and '
        'output:\n$output',
  );

  // Check the Dart tool prints the expected output.
  expect(output, contains('A command-line utility for Dart development.'));
  expect(output, contains('Usage: dart <command|dart-file> [arguments]'));

  return output;
}

// The executable batch entrypoint for the Dart binary.
File get dartBatch {
  return flutterRoot.childDirectory('bin').childFile('dart.bat').absolute;
}

// The executable batch entrypoint for the Flutter binary.
File get flutterBatch {
  return flutterRoot.childDirectory('bin').childFile('flutter.bat').absolute;
}

// The Dart SDK's stamp file.
File get dartSdkStamp {
  return flutterRoot
      .childDirectory('bin')
      .childDirectory('cache')
      .childFile('engine-dart-sdk.stamp')
      .absolute;
}
