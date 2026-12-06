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
  group('shared.sh root warning', () {
    late Directory tempDir;

    setUp(() {
      tempDir = fileSystem.systemTempDirectory.createTempSync('bash_root_warning_test');
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    Future<void> expectRootWarning(
      bool warns, {
      String uid = '0',
      String executable = 'flutter',
      Map<String, String> environment = const <String, String>{},
    }) async {
      final ProcessResult result = await processManager.run(
        <String>[
          'bash',
          '-c',
          r'source "$1"; _should_warn_about_root "$2" "$3" "$4" "$5"',
          'root-warning-test',
          flutterRoot.childDirectory('bin').childDirectory('internal').childFile('shared.sh').path,
          uid,
          executable,
          tempDir.childFile('.dockerenv').path,
          tempDir.childFile('.containerenv').path,
        ],
        environment: <String, String>{'PATH': platform.environment['PATH'] ?? '', ...environment},
        includeParentEnvironment: false,
      );
      expect(result, ProcessResultMatcher(exitCode: warns ? 0 : 1));
      expect(result.stderr, isEmpty);
    }

    test('warns for Flutter as root but not as a normal user or for Dart', () async {
      await expectRootWarning(true);
      await expectRootWarning(true, executable: 'flutter-dev');
      await expectRootWarning(false, uid: '1000');
      await expectRootWarning(false, executable: 'dart');
      await expectRootWarning(false, executable: 'dart-test');
    });

    for (final marker in <String>['.dockerenv', '.containerenv']) {
      test('suppresses with a $marker marker', () async {
        tempDir.childFile(marker).createSync();
        await expectRootWarning(false);
      });
    }

    test('suppresses with a nonempty container variable', () async {
      await expectRootWarning(false, environment: <String, String>{'container': 'podman'});
      await expectRootWarning(true, environment: <String, String>{'container': ''});
    });

    for (final variable in <String>['CI', 'BOT', 'CONTINUOUS_INTEGRATION']) {
      test('only suppresses when $variable is true', () async {
        await expectRootWarning(false, environment: <String, String>{variable: 'true'});
        await expectRootWarning(true, environment: <String, String>{variable: '1'});
      });
    }

    for (final variable in <String>[
      'CLAUDECODE',
      'CLAUDE_CODE',
      'CODEX_SANDBOX',
      'GEMINI_CLI',
      'ANTIGRAVITY_AGENT',
    ]) {
      test('suppresses when the $variable marker is present', () async {
        await expectRootWarning(false, environment: <String, String>{variable: '1'});
        await expectRootWarning(false, environment: <String, String>{variable: ''});
      });
    }

    test('requires a nonempty AI_AGENT', () async {
      await expectRootWarning(false, environment: <String, String>{'AI_AGENT': 'claude-code'});
      // unified_analytics checks isNotEmpty without trimming AI_AGENT.
      await expectRootWarning(false, environment: <String, String>{'AI_AGENT': '  '});
      await expectRootWarning(true, environment: <String, String>{'AI_AGENT': ''});
    });

    test('does not suppress for disabled or blank Cursor markers', () async {
      await expectRootWarning(false, environment: <String, String>{'CURSOR_AGENT': ' 1 '});
      for (final value in <String>['', '  ', '0', ' FaLsE ']) {
        await expectRootWarning(true, environment: <String, String>{'CURSOR_AGENT': value});
      }
    });
  });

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
