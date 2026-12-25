// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';

import '../src/common.dart';
import 'test_utils.dart';

const _kInitialVersion = '3.0.0';
const _kUpgradedVersion = '3.1.0-0.0.pre';
const _kBranch = 'beta';
const _kVersionFileName = 'version.txt';

/// A test for flutter upgrade & downgrade using a local upstream repository.
///
/// Uses a local git repository instead of cloning from GitHub to avoid network
/// timeouts and flakiness (see https://github.com/flutter/flutter/issues/196881).
void main() {
  late Directory parentDirectory;
  late BufferLogger logger;
  late ProcessUtils processUtils;

  setUp(() {
    parentDirectory = createResolvedTempDirectorySync('downgrade_upgrade_test.');
    logger = BufferLogger.test(
      terminal: AnsiTerminal(platform: platform, stdio: Stdio()),
      outputPreferences: OutputPreferences.test(wrapText: true),
    );
    processUtils = ProcessUtils(processManager: processManager, logger: logger);
  });

  tearDown(() {
    tryToDelete(parentDirectory);
  });

  test('Can upgrade and downgrade a Flutter checkout', () async {
    final Directory upstreamDirectory = parentDirectory.childDirectory('upstream')..createSync();
    final Directory testDirectory = parentDirectory.childDirectory('flutter');
    final Directory configDirectory = parentDirectory.childDirectory('config')..createSync();
    final File emptyGitConfig = parentDirectory.childFile('empty_gitconfig')..createSync();
    final gitEnvironment = <String, String>{
      'GIT_CONFIG_GLOBAL': emptyGitConfig.path,
      'GIT_CONFIG_NOSYSTEM': '1',
    };

    Future<void> runCommand(
      List<String> command, {
      required String workingDirectory,
      Map<String, String>? environment,
    }) async {
      final int code = await processUtils.stream(
        command,
        workingDirectory: workingDirectory,
        environment: environment,
        trace: true,
      );
      expect(
        code,
        0,
        reason:
            '''
command: ${command.join(' ')}
trace:
${logger.traceText}

status:
${logger.statusText}

error:
${logger.errorText}''',
      );
    }

    Future<void> commitRelease(String version) async {
      upstreamDirectory.childFile(_kVersionFileName).writeAsStringSync(version);
      await runCommand(
        const <String>['git', 'add', _kVersionFileName],
        workingDirectory: upstreamDirectory.path,
        environment: gitEnvironment,
      );
      await runCommand(
        <String>[
          'git',
          '-c',
          'user.name=Flutter Test',
          '-c',
          'user.email=test@flutter.dev',
          'commit',
          '-m',
          'Release $version',
        ],
        workingDirectory: upstreamDirectory.path,
        environment: gitEnvironment,
      );
      await runCommand(
        <String>['git', 'tag', version],
        workingDirectory: upstreamDirectory.path,
        environment: gitEnvironment,
      );
    }

    printOnFailure('Step 1 - create local upstream repository at $_kInitialVersion on $_kBranch');
    await runCommand(
      const <String>['git', 'init', '-b', _kBranch],
      workingDirectory: upstreamDirectory.path,
      environment: gitEnvironment,
    );
    await commitRelease(_kInitialVersion);

    printOnFailure('Step 2 - clone the $_kBranch branch into the test directory');
    await runCommand(
      <String>['git', 'clone', upstreamDirectory.path, testDirectory.path],
      workingDirectory: parentDirectory.path,
      environment: gitEnvironment,
    );

    printOnFailure('Step 3 - advance upstream $_kBranch to $_kUpgradedVersion');
    await commitRelease(_kUpgradedVersion);

    final flutterEnvironment = <String, String>{
      'FLUTTER_GIT_URL': upstreamDirectory.path,
      'HOME': configDirectory.path,
      'XDG_CONFIG_HOME': configDirectory.path,
      'APPDATA': configDirectory.path,
      'USERPROFILE': configDirectory.path,
    };

    printOnFailure('Step 4 - upgrade to the newest $_kBranch');
    await runCommand(
      <String>[
        flutterBin,
        'upgrade',
        '--verbose',
        '--working-directory=${testDirectory.path}',
        // we intentionally run this in a directory outside the test repo to
        // verify the tool overrides the working directory when invoking git
      ],
      workingDirectory: parentDirectory.path,
      environment: flutterEnvironment,
    );

    printOnFailure('Step 5 - verify that the version is $_kUpgradedVersion');
    final RunResult versionResult = await processUtils.run(const <String>[
      'git',
      'describe',
      '--match',
      '*.*.*',
      '--long',
      '--tags',
    ], workingDirectory: testDirectory.path);
    expect(versionResult.exitCode, 0);
    expect(versionResult.stdout, contains(_kUpgradedVersion));
    expect(versionResult.stdout, isNot(contains(_kInitialVersion)));
    expect(testDirectory.childFile(_kVersionFileName).readAsStringSync(), _kUpgradedVersion);
    printOnFailure(
      'current version is ${versionResult.stdout.trim()}\ninitial was $_kInitialVersion',
    );

    printOnFailure('Step 6 - downgrade back to the initial version');
    await runCommand(
      <String>[flutterBin, 'downgrade', '--no-prompt', '--working-directory=${testDirectory.path}'],
      workingDirectory: parentDirectory.path,
      environment: flutterEnvironment,
    );

    printOnFailure('Step 7 - verify downgraded version matches original version');
    final RunResult oldVersionResult = await processUtils.run(const <String>[
      'git',
      'describe',
      '--match',
      '*.*.*',
      '--long',
      '--tags',
    ], workingDirectory: testDirectory.path);
    expect(oldVersionResult.exitCode, 0);
    expect(oldVersionResult.stdout, contains(_kInitialVersion));
    expect(testDirectory.childFile(_kVersionFileName).readAsStringSync(), _kInitialVersion);
    printOnFailure(
      'current version is ${oldVersionResult.stdout.trim()}\ninitial was $_kInitialVersion',
    );
  });
}
