// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert' as convert;
import 'dart:ffi';

import 'package:engine_build_configs/src/build_config.dart';
import 'package:engine_tool/src/build_utils.dart';
import 'package:engine_tool/src/commands/command_runner.dart';
import 'package:engine_tool/src/environment.dart';
import 'package:engine_tool/src/logger.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../src/matchers.dart';
import '../src/test_build_configs.dart';
import '../src/utils.dart';

void main() {
  test('build command invokes gn', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'macos/host_debug', dimension: TestDroneDimension.mac);

    final Map<String, BuilderConfig> configs = {
      'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json'),
    };

    final runner = ToolCommandRunner(environment: testEnv.environment, configs: configs);
    final int result = await runner.run(['build', '--config', 'host_debug']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));
    expect(testEnv.processHistory.length, greaterThanOrEqualTo(1));
    expect(testEnv.processHistory[0].command[0], contains('gn'));
  });

  test('build command invokes ninja', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'macos/host_debug', dimension: TestDroneDimension.mac);

    final Map<String, BuilderConfig> configs = {
      'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json'),
    };
    final runner = ToolCommandRunner(environment: testEnv.environment, configs: configs);
    final int result = await runner.run(['build', '--config', 'host_debug']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));
    expect(testEnv.processHistory.length, greaterThanOrEqualTo(2));
    final ExecutedProcess ninja = testEnv.processHistory.firstWhere(
      (p) => p.command.contains('-C'),
    );
    expect(ninja.command[0], contains('ninja'));
  });

  test('build command invokes generator', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'macos/host_debug',
      dimension: TestDroneDimension.mac,
      generatorTask: ('gen/script.py', ['--test-param']),
    );

    final Map<String, BuilderConfig> configs = {
      'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json'),
    };
    final runner = ToolCommandRunner(environment: testEnv.environment, configs: configs);
    final int result = await runner.run(['build', '--config', 'host_debug']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));
    expect(
      testEnv.processHistory.map((p) => p.command),
      containsOnce(containsAllInOrder(['python3', 'gen/script.py'])),
    );
  });

  test('build command does not invoke tests', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'macos/host_debug',
      dimension: TestDroneDimension.mac,
      testTask: ('test/script.py', ['--test-param']),
    );

    final Map<String, BuilderConfig> configs = {
      'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json'),
    };
    final runner = ToolCommandRunner(environment: testEnv.environment, configs: configs);
    final int result = await runner.run(['build', '--config', 'host_debug']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));
    expect(
      testEnv.processHistory.map((p) => p.command),
      isNot(contains(containsAllInOrder(['python3', 'gen/script.py']))),
    );
  });

  test('build command runs rbe on an rbe build', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64, withRbe: true);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/android_debug_rbe_arm64',
      dimension: TestDroneDimension.mac,
      enableRbe: true,
    );
    final Map<String, BuilderConfig> configs = {
      'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json'),
    };

    final runner = ToolCommandRunner(environment: testEnv.environment, configs: configs);
    final int result = await runner.run(['build', '--config', 'ci/android_debug_rbe_arm64']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final ExecutedProcess gnCall = testEnv.processHistory.firstWhere(
      (p) => p.command.first.endsWith('tools/gn'),
    );
    final ExecutedProcess reclientCall = testEnv.processHistory.firstWhere(
      (p) => p.command.first.endsWith('reclient/bootstrap'),
    );
    expect(gnCall.command, containsAllInOrder([endsWith('tools/gn'), contains('--rbe')]));
    expect(reclientCall.command, containsAllInOrder([endsWith('reclient/bootstrap')]));
  });

  test('build command plumbs -j to ninja', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64, withRbe: true);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'ci/android_debug_arm64', dimension: TestDroneDimension.mac);

    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run([
      'build',
      '--config',
      'ci/android_debug_arm64',
      '-j',
      '500',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final ExecutedProcess ninja = testEnv.processHistory.firstWhere(
      (p) => p.command.contains('-C'),
    );
    expect(ninja.command, containsAllInOrder([endsWith('ninja/ninja'), '-j', '500']));
  });

  test('build command does not run rbe when disabled', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64, withRbe: true);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/android_debug_rbe_arm64',
      dimension: TestDroneDimension.mac,

      // Intentionally show that RBE is disabled.
      // ignore: avoid_redundant_argument_values
      enableRbe: false,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run([
      'build',
      '--config',
      'ci/android_debug_rbe_arm64',
      '--no-rbe',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final [ExecutedProcess gn, ExecutedProcess ninja, ..._] = testEnv.processHistory;
    expect(gn.command, isNot(contains('--rbe')));

    expect(ninja.command, containsAllInOrder([endsWith('ninja/ninja')]));
  });

  test('build command does not run rbe when rbe configs do not exist', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/android_debug_rbe_arm64',
      dimension: TestDroneDimension.mac,
      enableRbe: true,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run(['build', '--config', 'ci/android_debug_rbe_arm64']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final [ExecutedProcess gn, ExecutedProcess ninja, ..._] = testEnv.processHistory;
    expect(gn.command, isNot(contains('--rbe')));
    expect(ninja.command, containsAllInOrder([endsWith('ninja/ninja')]));
  });

  test('mangleConfigName removes the OS and adds ci/ as needed', () {
    final testEnv = TestEnvironment.withTestEngine();
    addTearDown(testEnv.cleanup);

    final Environment env = testEnv.environment;
    expect(mangleConfigName(env, 'linux/build'), equals('build'));
    expect(mangleConfigName(env, 'ci/build'), equals('ci/build'));
  });

  test('mangleConfigName throws when the input config name is malformed', () {
    final testEnv = TestEnvironment.withTestEngine();
    addTearDown(testEnv.cleanup);

    final Environment env = testEnv.environment;
    expect(() => mangleConfigName(env, 'build'), throwsArgumentError);
  });

  test('demangleConfigName adds the OS and removes ci/ as needed', () {
    final testEnv = TestEnvironment.withTestEngine();
    addTearDown(testEnv.cleanup);

    final Environment env = testEnv.environment;
    expect(demangleConfigName(env, 'build'), equals('linux/build'));
    expect(demangleConfigName(env, 'ci/build'), equals('ci/build'));
  });

  test('local config name on the command line is correctly translated', () async {
    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'linux/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'local_host_debug',
    );
    builder.addBuild(
      name: 'ci/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'ci/host_debug',
    );

    final testEnv = TestEnvironment.withTestEngine();
    addTearDown(testEnv.cleanup);

    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {
        'namespace_test_config': builder.buildConfig(
          path: 'ci/builders/namespace_test_config.json',
        ),
      },
    );
    final int result = await runner.run(['build', '--config', 'host_debug']);
    expect(result, equals(0));
    final ExecutedProcess ninja = testEnv.processHistory.firstWhere(
      (p) => p.command.contains('-C'),
    );
    expect(ninja.command[0], contains(path.join('ninja', 'ninja')));
    expect(ninja.command[2], contains('local_host_debug'));
  });

  test('ci config name on the command line is correctly translated', () async {
    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'linux/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'local_host_debug',
    );
    builder.addBuild(
      name: 'ci/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'ci/host_debug',
    );
    final testEnv = TestEnvironment.withTestEngine();
    addTearDown(testEnv.cleanup);

    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {
        'namespace_test_config': builder.buildConfig(
          path: 'ci/builders/namespace_test_config.json',
        ),
      },
    );
    final int result = await runner.run(['build', '--config', 'ci/host_debug']);
    expect(result, equals(0));
    final ExecutedProcess ninja = testEnv.processHistory.firstWhere(
      (p) => p.command.contains('-C'),
    );
    expect(ninja.command[0], contains(path.join('ninja', 'ninja')));
    expect(ninja.command[2], contains('ci/host_debug'));
  });

  test('build command invokes ninja with the specified target', () async {
    final testEnv = TestEnvironment.withTestEngine(
      abi: Abi.macosArm64,
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: convert.jsonEncode({
            '//flutter/fml:fml_unittests': {
              'outputs': ['//out/host_debug/fml_unittests'],
              'testonly': true,
              'type': 'executable',
            },
          }),
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/host_debug',
      targetDir: 'host_debug',
      dimension: TestDroneDimension.mac,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run([
      'build',
      '--config',
      'ci/host_debug',
      '//flutter/fml:fml_unittests',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final ExecutedProcess ninjaCmd = testEnv.processHistory.firstWhere(
      (p) => p.command.first.endsWith('ninja') && p.command.contains('-C'),
    );
    expect(ninjaCmd.command, containsAllInOrder([endsWith('ninja'), '-C', endsWith('host_debug')]));
    expect(ninjaCmd.command, contains(contains('flutter/fml:fml_unittests')));
  });

  test('build command invokes ninja with all matched targets', () async {
    final testEnv = TestEnvironment.withTestEngine(
      abi: Abi.macosArm64,
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: convert.jsonEncode({
            '//flutter/display_list:display_list_unittests': {
              'outputs': ['//out/host_debug/display_list_unittests'],
              'testonly': true,
              'type': 'executable',
            },
            '//flutter/flow:flow_unittests': {
              'outputs': ['//out/host_debug/flow_unittests'],
              'testonly': true,
              'type': 'executable',
            },
            '//flutter/fml:fml_unittests': {
              'outputs': ['//out/host_debug/fml_unittests'],
              'testonly': true,
              'type': 'executable',
            },
          }),
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/host_debug',
      targetDir: 'host_debug',
      dimension: TestDroneDimension.mac,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run(['build', '--config', 'ci/host_debug', '//flutter/...']);
    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    final ExecutedProcess ninjaCmd = testEnv.processHistory.firstWhere(
      (p) => p.command.first.endsWith('ninja') && p.command.contains('-C'),
    );
    expect(ninjaCmd.command, containsAllInOrder([endsWith('ninja'), '-C', endsWith('host_debug')]));

    expect(
      ninjaCmd.command,
      containsAll([
        'flutter/display_list:display_list_unittests',
        'flutter/flow:flow_unittests',
        'flutter/fml:fml_unittests',
      ]),
    );
  });

  test('build command fails without building when no targets match', () async {
    final testEnv = TestEnvironment.withTestEngine(
      abi: Abi.macosArm64,
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: '''
The input testing/foo:foo matches no targets, configs or files.
''',
          exitCode: 1,
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/host_debug',
      targetDir: 'host_debug',
      dimension: TestDroneDimension.mac,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run([
      'build',
      '--config',
      'ci/host_debug',
      // Intentionally omit the prefix '//flutter/' to trigger the warning.
      '//testing/foo',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(1));
    expect(
      testEnv.processHistory,
      isNot(contains(predicate<ExecutedProcess>((p) => p.command.contains('-C')))),
      reason: 'ninja must not run, since no targets means "build everything"',
    );

    expect(
      testEnv.testLogs.map((LogRecord r) => r.message).join(),
      contains('No targets matched the pattern `//testing/foo:foo`.'),
    );
    expect(
      testEnv.testLogs,
      contains(
        logRecord(
          stringContainsInOrder(['Nothing was built', '//testing/foo:foo']),
          level: Logger.errorLevel,
        ),
      ),
    );
  });

  test('build command fails without building when only some targets match', () async {
    final testEnv = TestEnvironment.withTestEngine(
      abi: Abi.macosArm64,
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc') && command.contains('flutter/fml:fml_unittests'),
          stdout: convert.jsonEncode({
            '//flutter/fml:fml_unittests': {
              'outputs': ['//out/host_debug/fml_unittests'],
              'testonly': true,
              'type': 'executable',
            },
          }),
        ),
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: 'The input flutter/fml:typo matches no targets, configs or files.',
          exitCode: 1,
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/host_debug',
      targetDir: 'host_debug',
      dimension: TestDroneDimension.mac,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run([
      'build',
      '--config',
      'ci/host_debug',
      '//flutter/fml:fml_unittests',
      '//flutter/fml:typo',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(1));
    expect(
      testEnv.processHistory,
      isNot(contains(predicate<ExecutedProcess>((p) => p.command.contains('-C')))),
    );
    expect(
      testEnv.testLogs,
      contains(
        logRecord(
          allOf(contains('//flutter/fml:typo'), isNot(contains('//flutter/fml:fml_unittests'))),
          level: Logger.errorLevel,
        ),
      ),
    );
  });

  test('build command warns on an unrecognized action', () async {
    final testEnv = TestEnvironment.withTestEngine(
      abi: Abi.macosArm64,
      // Capture info-level logs, which is where unknown target types are reported.
      logLevel: Logger.infoLevel,
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: convert.jsonEncode({
            '//flutter/tools/unrecognized:action': {
              'outputs': ['//out/host_debug/unrecognized_action'],
              'testonly': true,
              'type': 'unrecognized',
            },
          }),
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(
      name: 'ci/host_debug',
      targetDir: 'host_debug',
      dimension: TestDroneDimension.mac,
    );
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );

    final int result = await runner.run([
      'build',
      '--config',
      'ci/host_debug',
      '//flutter/tools/unrecognized:action',
    ]);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(1));

    expect(
      testEnv.testLogs,
      contains(
        logRecord(
          stringContainsInOrder([
            'Unknown target type',
            '//flutter/tools/unrecognized:action',
            'type=unrecognized',
          ]),
          level: Logger.infoLevel,
        ),
      ),
      reason: 'Unknown target types are only reported in verbose mode',
    );

    expect(
      testEnv.testLogs,
      contains(
        logRecord(
          stringContainsInOrder([
            'Nothing was built',
            '//flutter/tools/unrecognized:action',
            'not support yet',
          ]),
          level: Logger.errorLevel,
        ),
      ),
    );
  });

  test('et help build line length is not too big', () async {
    final testEnv = TestEnvironment.withTestEngine(verbose: true);
    addTearDown(testEnv.cleanup);

    final runner = ToolCommandRunner(environment: testEnv.environment, configs: {}, help: true);
    final int result = await runner.run(['help', 'build']);
    expect(result, equals(0));

    // Avoid a degenerate case where nothing is logged.
    expect(testEnv.testLogs, isNotEmpty, reason: 'No logs were emitted');

    expect(
      testEnv.testLogs.map((LogRecord r) => r.message.split('\n')),
      everyElement(hasLength(lessThanOrEqualTo(100))),
    );
  });

  test('verbose "et help build" contains CI builds', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64, verbose: true);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'ci/linux_android_debug', dimension: TestDroneDimension.mac);
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {
        'linux_test_config': builder.buildConfig(path: 'ci/builders/linux_test_config.json'),
      },
      help: true,
    );
    final int result = await runner.run(['--verbose', 'help', 'build']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    // Avoid a degenerate case where nothing is logged.
    expect(testEnv.testLogs, isNotEmpty, reason: 'No logs were emitted');
    print(testEnv.testLogs);

    expect(testEnv.testLogs.map((LogRecord r) => r.message), contains(contains('[ci/')));
  });

  test('non-verbose "et help build" does not contain ci builds', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'ci/linux_android_debug', dimension: TestDroneDimension.mac);
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {
        'linux_test_config': builder.buildConfig(path: 'ci/builders/linux_test_config.json'),
      },
      help: true,
    );
    final int result = await runner.run(['help', 'build']);

    printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
    expect(result, equals(0));

    // Avoid a degenerate case where nothing is logged.
    expect(testEnv.testLogs, isNotEmpty, reason: 'No logs were emitted');

    expect(
      testEnv.testLogs.map((LogRecord r) => r.message),
      isNot(contains(contains('[ci/'))),
      reason: 'The log should not contain CI-prefixed builds',
    );
  });

  test('build command rejects a malformed target pattern with a hint', () async {
    final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
    addTearDown(testEnv.cleanup);

    final builder = TestBuilderConfig();
    builder.addBuild(name: 'macos/host_debug', dimension: TestDroneDimension.mac);
    final runner = ToolCommandRunner(
      environment: testEnv.environment,
      configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
    );
    final int result = await runner.run(['build', '--config', 'host_debug', 'flutter/fml']);

    expect(result, equals(1));
    expect(testEnv.processHistory, isEmpty, reason: 'gn should not run for invalid input');
    expect(testEnv.testLogs, [
      logRecord(
        allOf(contains('Invalid target pattern "flutter/fml"'), isNot(contains('#0'))),
        level: Logger.errorLevel,
      ),
    ]);
  });

  group('--backend bazel', () {
    // A Linux host build of a builder file: the kind the converter gives a
    // Bazel configuration (tools/gn_to_bazel/lib/src/builders.dart).
    Map<String, BuilderConfig> linuxConfigs() {
      final builder = TestBuilderConfig();
      builder.addBuild(
        name: 'linux/host_debug',
        dimension: TestDroneDimension.linux,
        enableLto: false,
        targetDir: 'host_debug',
      );
      // A developer's build: ninja's default target, everything (the helper
      // names a target along with the directory).
      final Map<String, Object?> json = builder.buildJson();
      final build = (json['builds']! as List<Object?>).single! as Map<String, Object?>;
      (build['ninja']! as Map<String, Object?>)['targets'] = <String>[];
      return {
        'local_engine': BuilderConfig.fromJson(map: json, path: 'ci/builders/local_engine.json'),
      };
    }

    test("builds the targets' Bazel counterparts under the build's configuration", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'build',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        '//flutter/fml:fml_unittests',
        '//flutter/shell/...',
        '//flutter/display_list:all',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory, hasLength(1));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'build',
        '--config=host_debug',
        '//engine/src/flutter/fml:fml_unittests',
        '//engine/src/flutter/shell/...',
        '//engine/src/flutter/display_list:all',
      ]);
    });

    test(
      "with no targets builds the host's local engine manifest and names its directory",
      () async {
        // What Bazel answers: the output directory, and the target's files.
        final testEnv = TestEnvironment.withTestEngine(
          cannedProcesses: <CannedProcess>[
            CannedProcess(
              (command) => command.length > 1 && command[1] == 'info',
              stdout: '/cache/execroot/_main/bazel-out\n',
            ),
            CannedProcess(
              (command) => command.length > 1 && command[1] == 'cquery',
              stdout:
                  'bazel-out/k8-dbg/bin/engine/src/flutter/shell/testing/shipped/flutter_tester\n'
                  'bazel-out/k8-dbg/bin/engine/src/flutter/local_engine.json\n',
            ),
          ],
        );
        addTearDown(testEnv.cleanup);

        final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
        final int result = await runner.run([
          'build',
          '--config',
          'host_debug',
          '--backend',
          'bazel',
        ]);

        printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
        expect(result, equals(0));
        expect(testEnv.processHistory.map((p) => p.command), <List<String>>[
          <String>['bazelisk', 'build', '--config=host_debug', '//engine/src/flutter:local_engine'],
          <String>['bazelisk', 'info', '--config=host_debug', 'output_path'],
          <String>[
            'bazelisk',
            'cquery',
            '--config=host_debug',
            '--output=files',
            '//engine/src/flutter:local_engine',
          ],
        ]);
        expect(
          testEnv.testLogs.map((r) => r.message).join('\n'),
          contains('--local-engine=/cache/execroot/_main/bazel-out/k8-dbg/bin/engine/src/flutter'),
        );
      },
    );

    test('with no targets fails when the local engine build fails', () async {
      final testEnv = TestEnvironment.withTestEngine(
        cannedProcesses: <CannedProcess>[
          CannedProcess((command) => command.length > 1 && command[1] == 'build', exitCode: 1),
        ],
      );
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'build',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
      ]);

      expect(result, equals(1));
      expect(testEnv.processHistory, hasLength(1));
    });

    test('ET_BACKEND selects the backend', () async {
      final testEnv = TestEnvironment.withTestEngine(
        environment: <String, String>{'ET_BACKEND': 'bazel'},
      );
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run(['build', '--config', 'host_debug', '//flutter/fml:fml']);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command.take(2), <String>['bazelisk', 'build']);
    });

    test('refuses a build the Bazel build has no configuration for', () async {
      final testEnv = TestEnvironment.withTestEngine(abi: Abi.macosArm64);
      addTearDown(testEnv.cleanup);

      final builder = TestBuilderConfig();
      builder.addBuild(name: 'macos/host_debug', dimension: TestDroneDimension.mac);
      final runner = ToolCommandRunner(
        environment: testEnv.environment,
        configs: {'mac_test_config': builder.buildConfig(path: 'ci/builders/mac_test_config.json')},
      );
      final int result = await runner.run([
        'build',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
      ]);

      expect(result, equals(1));
      expect(testEnv.processHistory, isEmpty);
      expect(
        testEnv.testLogs.map((r) => r.message),
        contains(contains('no configuration for macos/host_debug')),
      );
    });

    // An Android build of a Linux builder file: named with its `ci/` prefix
    // on the command line, as under GN; the configuration and the install
    // target are the converter's (`android_debug_x64`).
    Map<String, BuilderConfig> androidConfigs() {
      final builder = TestBuilderConfig();
      builder.addBuild(
        name: 'ci/android_debug_x64',
        dimension: TestDroneDimension.linux,
        gnFlags: ['--target-dir', 'ci/android_debug_x64', '--android', '--android-cpu=x64'],
        enableLto: false,
        targetDir: 'ci/android_debug_x64',
      );
      return {
        'linux_android_debug_engine': builder.buildConfig(
          path: 'ci/builders/linux_android_debug_engine.json',
        ),
      };
    }

    test("builds an Android target under the CI build's configuration", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: androidConfigs());
      final int result = await runner.run([
        'build',
        '--config',
        'ci/android_debug_x64',
        '--backend',
        'bazel',
        '//flutter/shell/platform/android:flutter_jar_zip',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'build',
        '--config=android_debug_x64',
        '//engine/src/flutter/shell/platform/android:flutter_jar_zip',
      ]);
    });

    test("with no targets runs the Android builder's install into its target directory", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: androidConfigs());
      final int result = await runner.run([
        'build',
        '--config',
        'ci/android_debug_x64',
        '--backend',
        'bazel',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'run',
        '--config=android_debug_x64',
        '//engine/src/flutter/ci/builders:android_debug_x64',
        '--',
        path.join(testEnv.environment.engine.outDir.path, 'ci', 'android_debug_x64'),
      ]);
    });

    test("with no targets builds an Android developer's local engine and names the host's", () async {
      // local_engine.json's Android build: ninja's default target,
      // everything, read where Bazel builds it (the Gradle plugin takes the
      // manifest's directory), paired with a host build of the same mode.
      final builder = TestBuilderConfig();
      builder.addBuild(
        name: 'linux/android_debug_arm64',
        dimension: TestDroneDimension.linux,
        gnFlags: ['--android', '--android-cpu=arm64'],
        enableLto: false,
        targetDir: 'android_debug_arm64',
      );
      final Map<String, Object?> json = builder.buildJson();
      final build = (json['builds']! as List<Object?>).single! as Map<String, Object?>;
      (build['ninja']! as Map<String, Object?>)['targets'] = <String>[];
      final testEnv = TestEnvironment.withTestEngine(
        cannedProcesses: <CannedProcess>[
          CannedProcess(
            (command) => command.length > 1 && command[1] == 'info',
            stdout: '/cache/execroot/_main/bazel-out\n',
          ),
          CannedProcess(
            (command) => command.length > 1 && command[1] == 'cquery',
            stdout: 'bazel-out/android_arm64-opt/bin/engine/src/flutter/local_engine.json\n',
          ),
        ],
      );
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(
        environment: testEnv.environment,
        configs: {
          'local_engine': BuilderConfig.fromJson(map: json, path: 'ci/builders/local_engine.json'),
        },
      );
      final int result = await runner.run([
        'build',
        '--config',
        'android_debug_arm64',
        '--backend',
        'bazel',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.first.command, <String>[
        'bazelisk',
        'build',
        '--config=android_debug_arm64',
        '//engine/src/flutter:local_engine',
      ]);
      expect(
        testEnv.testLogs.map((r) => r.message).join('\n'),
        contains(
          '--local-engine=/cache/execroot/_main/bazel-out/android_arm64-opt/bin/engine/src/flutter '
          "--local-engine-host=<the host build's directory",
        ),
      );
    });

    test('refuses a malformed target pattern with the hint, before Bazel is run', () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'build',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        '//flutter/fml:fml_unittests',
        'flutter/fml',
      ]);

      expect(result, equals(1));
      expect(testEnv.processHistory, isEmpty, reason: 'bazel should not run for invalid input');
      expect(testEnv.testLogs, [
        logRecord(
          allOf(contains('Invalid target pattern "flutter/fml"'), isNot(contains('#0'))),
          level: Logger.errorLevel,
        ),
      ]);
    });
  });
}
