// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:engine_build_configs/engine_build_configs.dart';
import 'package:engine_tool/src/commands/command_runner.dart';
import 'package:engine_tool/src/commands/test_command.dart';
import 'package:test/test.dart';

import '../src/test_build_configs.dart';
import '../src/utils.dart';

void main() {
  group('arguments after --', () {
    const gnDescOutput = '''
      {
        "//flutter/fml:display_list_unittests": {
          "outputs": ["//out/host_debug/flutter/fml:display_list_unittests"],
          "testonly": true,
          "type": "executable"
        }
      }
    ''';

    /// Runs `et` with [args] and returns the executed processes.
    Future<List<ExecutedProcess>> runEt(List<String> args) async {
      final testEnvironment = TestEnvironment.withTestEngine(
        cannedProcesses: [
          CannedProcess((command) => command.contains('desc'), stdout: gnDescOutput),
        ],
      );
      addTearDown(testEnvironment.cleanup);

      final builders = TestBuilderConfig();
      builders.addBuild(
        name: 'linux/host_debug',
        dimension: TestDroneDimension.linux,
        targetDir: 'host_debug',
      );

      final runner = ToolCommandRunner(
        environment: testEnvironment.environment,
        configs: {
          'linux_test_config': builders.buildConfig(path: 'ci/builders/linux_test_config.json'),
        },
      );
      final int result = await runner.run(args);

      printOnFailure(testEnvironment.testLogs.map((t) => t.message).join('\n'));
      expect(result, equals(0));
      return testEnvironment.processHistory;
    }

    List<String> testCommand(List<ExecutedProcess> history) {
      return history
          .map((e) => e.command)
          .singleWhere((command) => command.first.endsWith('display_list_unittests'));
    }

    test('are passed to the test executable', () async {
      final List<ExecutedProcess> history = await runEt([
        'test',
        '//flutter/fml:display_list_unittests',
        '--',
        '--gtest_filter=Foo.*',
        '--gtest_repeat=2',
      ]);

      expect(testCommand(history), [
        endsWith('display_list_unittests'),
        '--gtest_filter=Foo.*',
        '--gtest_repeat=2',
      ]);
    });

    test('are not treated as target patterns', () async {
      final List<ExecutedProcess> history = await runEt([
        'test',
        '//flutter/fml:display_list_unittests',
        '--config=host_debug',
        '--',
        '//not/a:pattern',
      ]);

      expect(testCommand(history), [endsWith('display_list_unittests'), '//not/a:pattern']);
      expect(
        history.map((e) => e.command),
        isNot(contains(allOf(contains('desc'), contains(contains('//not/a'))))),
        reason: 'Arguments after -- should not be resolved with gn desc',
      );
    });

    test('test executable receives no extra arguments without --', () async {
      final List<ExecutedProcess> history = await runEt([
        'test',
        '//flutter/fml:display_list_unittests',
      ]);

      expect(testCommand(history), [endsWith('display_list_unittests')]);
    });
  });

  group('splitPatternsAndTestArgs', () {
    test('without -- everything is a pattern', () {
      final ArgResults results = ArgParser().parse(['//a', '//b']);
      final ({List<String> patterns, List<String> testArgs}) split =
          TestCommand.splitPatternsAndTestArgs(results);

      expect(split.patterns, ['//a', '//b']);
      expect(split.testArgs, isEmpty);
    });

    test('splits on the first --, preserving later -- verbatim', () {
      final ArgResults results = ArgParser().parse(['//a', '//b', '--', 'x', '--', 'y']);
      final ({List<String> patterns, List<String> testArgs}) split =
          TestCommand.splitPatternsAndTestArgs(results);

      expect(split.patterns, ['//a', '//b']);
      expect(split.testArgs, ['x', '--', 'y']);
    });

    test('handles options interleaved with patterns', () {
      final parser = ArgParser()..addOption('config', abbr: 'c');
      final ArgResults results = parser.parse(['//a', '-c', 'foo', '//b', '--', '--flag']);
      final ({List<String> patterns, List<String> testArgs}) split =
          TestCommand.splitPatternsAndTestArgs(results);

      expect(split.patterns, ['//a', '//b']);
      expect(split.testArgs, ['--flag']);
    });

    test('-- with nothing after it forwards no arguments', () {
      final ArgResults results = ArgParser().parse(['//a', '--']);
      final ({List<String> patterns, List<String> testArgs}) split =
          TestCommand.splitPatternsAndTestArgs(results);

      expect(split.patterns, ['//a']);
      expect(split.testArgs, isEmpty);
    });
  });

  test('test implicitly picks a configuration and executes tests', () async {
    final testEnvironment = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: '''
            {
              "//flutter/fml:display_list_unittests": {
                "outputs": ["//out/host_debug/flutter/fml:display_list_unittests"],
                "testonly": true,
                "type": "executable"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnvironment.cleanup);

    final builders = TestBuilderConfig();
    builders.addBuild(
      name: 'linux/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'host_debug',
    );

    final runner = ToolCommandRunner(
      environment: testEnvironment.environment,
      configs: {
        'linux_test_config': builders.buildConfig(path: 'ci/builders/linux_test_config.json'),
      },
    );
    final int result = await runner.run(['test', '//flutter/display_list:display_list_unittests']);

    printOnFailure(testEnvironment.testLogs.map((t) => t.message).join('\n'));
    expect(result, equals(0));

    expect(
      testEnvironment.processHistory,
      contains(
        isA<ExecutedProcess>().having(
          (e) => e.command,
          'command',
          contains(endsWith('display_list_unittests')),
        ),
      ),
    );
  });

  test('test command skips non-testonly executables', () async {
    final testEnvironment = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (command) => command.contains('desc'),
          stdout: '''
            {
              "//flutter/fml:display_list_unittests": {
                "outputs": ["//out/host_debug/flutter/fml:display_list_unittests"],
                "testonly": true,
                "type": "executable"
              },
              "//third_party/protobuf:protoc": {
                "outputs": ["//out/host_debug/third_party/protobuf:protoc"],
                "testonly": false,
                "type": "executable"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnvironment.cleanup);

    final builders = TestBuilderConfig();
    builders.addBuild(
      name: 'linux/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'host_debug',
    );

    final runner = ToolCommandRunner(
      environment: testEnvironment.environment,
      configs: {
        'linux_test_config': builders.buildConfig(path: 'ci/builders/linux_test_config.json'),
      },
    );
    final int result = await runner.run(<String>['test', '//...']);

    printOnFailure(testEnvironment.testLogs.map((t) => t.message).join('\n'));
    expect(result, equals(0));

    expect(
      testEnvironment.processHistory,
      contains(
        isA<ExecutedProcess>().having(
          (e) => e.command,
          'command',
          contains(endsWith('display_list_unittests')),
        ),
      ),
      reason: 'display_list_unittests is marked as testonly',
    );

    expect(
      testEnvironment.processHistory,
      isNot(
        contains(
          isA<ExecutedProcess>().having((e) => e.command, 'command', contains(endsWith('protoc'))),
        ),
      ),
      reason: 'protoc is not marked as testonly',
    );
  });

  group('test output', () {
    const gnDescOutput = '''
      {
        "//flutter/fml:display_list_unittests": {
          "outputs": ["//out/host_debug/flutter/fml:display_list_unittests"],
          "testonly": true,
          "type": "executable"
        }
      }
    ''';

    Future<(int, String)> runTest({required int exitCode}) async {
      final testEnvironment = TestEnvironment.withTestEngine(
        cannedProcesses: [
          CannedProcess((command) => command.contains('desc'), stdout: gnDescOutput),
          CannedProcess(
            (command) => command.first.endsWith('display_list_unittests'),
            exitCode: exitCode,
            stdout: '[ RUN      ] Foo.Bar\nexpected 1, got 2\n[  FAILED  ] Foo.Bar\n',
            stderr: 'something on stderr\n',
          ),
        ],
      );
      addTearDown(testEnvironment.cleanup);

      final builders = TestBuilderConfig();
      builders.addBuild(
        name: 'linux/host_debug',
        dimension: TestDroneDimension.linux,
        targetDir: 'host_debug',
      );

      final runner = ToolCommandRunner(
        environment: testEnvironment.environment,
        configs: {
          'linux_test_config': builders.buildConfig(path: 'ci/builders/linux_test_config.json'),
        },
      );
      final int result = await runner.run(['test', '//flutter/fml:display_list_unittests']);
      return (result, testEnvironment.testLogs.map((t) => t.message).join('\n'));
    }

    test('prints the output of a failing test inline', () async {
      final (int result, String logs) = await runTest(exitCode: 1);
      printOnFailure(logs);

      expect(result, equals(1));
      expect(
        logs,
        stringContainsInOrder([
          'FAIL:',
          '//flutter/fml:display_list_unittests',
          'BEGIN //flutter/fml:display_list_unittests (exit code 1)',
          'display_list_unittests',
          'expected 1, got 2',
          '[  FAILED  ] Foo.Bar',
          'stderr',
          'something on stderr',
          'END //flutter/fml:display_list_unittests',
          'Saved to ',
        ]),
      );
      expect(logs, isNot(contains('details in')));
    });

    test('does not print the output of a passing test', () async {
      final (int result, String logs) = await runTest(exitCode: 0);
      printOnFailure(logs);

      expect(result, equals(0));
      expect(logs, contains('OKAY:'));
      expect(logs, isNot(contains('expected 1, got 2')));
      expect(logs, isNot(contains('BEGIN')));
    });
  });

  test('test command rejects a malformed target pattern with a hint', () async {
    final testEnvironment = TestEnvironment.withTestEngine();
    addTearDown(testEnvironment.cleanup);

    final builders = TestBuilderConfig();
    builders.addBuild(
      name: 'linux/host_debug',
      dimension: TestDroneDimension.linux,
      targetDir: 'host_debug',
    );
    final runner = ToolCommandRunner(
      environment: testEnvironment.environment,
      configs: {
        'linux_test_config': builders.buildConfig(path: 'ci/builders/linux_test_config.json'),
      },
    );
    final int result = await runner.run(['test', 'fml:fml_unittests', '--', '--gtest_filter=*']);

    expect(result, equals(1));
    expect(testEnvironment.processHistory, isEmpty, reason: 'gn should not run for invalid input');
    expect(testEnvironment.testLogs.map((r) => r.message), [
      allOf(contains('Invalid target pattern "fml:fml_unittests"'), isNot(contains('#0'))),
    ]);
  });

  group('--backend bazel', () {
    Map<String, BuilderConfig> linuxConfigs({bool withTests = false}) {
      final builder = TestBuilderConfig();
      builder.addBuild(
        name: 'linux/host_debug',
        dimension: TestDroneDimension.linux,
        enableLto: false,
        targetDir: 'host_debug',
      );
      final Map<String, Object?> json = builder.buildJson();
      if (withTests) {
        // A run_tests.py step, as the CI builds have (a `script` of its own:
        // the shared helper's `testTask` writes a `scripts` list the model
        // does not read).
        final build = (json['builds']! as List<Object?>).single! as Map<String, Object?>;
        build['tests'] = <Object?>[
          <String, Object?>{
            'name': 'Host Tests',
            'language': 'python3',
            'script': 'flutter/testing/run_tests.py',
            'parameters': <String>['--variant', 'host_debug', '--type', 'engine'],
            'contexts': <String>[],
          },
        ];
      }
      return {
        'local_engine': BuilderConfig.fromJson(map: json, path: 'ci/builders/local_engine.json'),
      };
    }

    test("runs the patterns' Bazel counterparts with bazel test", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'test',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        '//flutter/fml:fml_unittests',
        '//flutter/display_list/...',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'test',
        '--config=host_debug',
        '//engine/src/flutter/fml:fml_unittests',
        '//engine/src/flutter/display_list/...',
      ]);
    });

    test('hands each argument after -- to every test as a --test_arg', () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'test',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        '//flutter/fml:fml_unittests',
        '--',
        '--gtest_filter=MessageLoop.*',
        '--',
        '//not/a:pattern',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'test',
        '--config=host_debug',
        '--test_arg=--gtest_filter=MessageLoop.*',
        '--test_arg=--',
        '--test_arg=//not/a:pattern',
        '//engine/src/flutter/fml:fml_unittests',
      ]);
    });

    test("the build's own suite takes the arguments after -- too", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(
        environment: testEnv.environment,
        configs: linuxConfigs(withTests: true),
      );
      final int result = await runner.run([
        'test',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        '--',
        '--gtest_repeat=2',
      ]);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'test',
        '--config=host_debug',
        '--test_arg=--gtest_repeat=2',
        '//engine/src/flutter/ci/builders:host_debug_tests',
      ]);
    });

    test("with no patterns runs the build's own suite, if it has test steps", () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(
        environment: testEnv.environment,
        configs: linuxConfigs(withTests: true),
      );
      final int result = await runner.run(['test', '--config', 'host_debug', '--backend', 'bazel']);

      printOnFailure(testEnv.testLogs.map((r) => r.message).join('\n'));
      expect(result, equals(0));
      expect(testEnv.processHistory.single.command, <String>[
        'bazelisk',
        'test',
        '--config=host_debug',
        '//engine/src/flutter/ci/builders:host_debug_tests',
      ]);

      final without = TestEnvironment.withTestEngine();
      addTearDown(without.cleanup);
      final int none = await ToolCommandRunner(
        environment: without.environment,
        configs: linuxConfigs(),
      ).run(['test', '--config', 'host_debug', '--backend', 'bazel']);
      expect(none, equals(1));
      expect(without.processHistory, isEmpty);
    });

    test('refuses a malformed target pattern with the hint, before Bazel is run', () async {
      final testEnv = TestEnvironment.withTestEngine();
      addTearDown(testEnv.cleanup);

      final runner = ToolCommandRunner(environment: testEnv.environment, configs: linuxConfigs());
      final int result = await runner.run([
        'test',
        '--config',
        'host_debug',
        '--backend',
        'bazel',
        'fml:fml_unittests',
        '--',
        '--gtest_filter=*',
      ]);

      expect(result, equals(1));
      expect(testEnv.processHistory, isEmpty, reason: 'bazel should not run for invalid input');
      expect(testEnv.testLogs.map((r) => r.message), [
        allOf(contains('Invalid target pattern "fml:fml_unittests"'), isNot(contains('#0'))),
      ]);
    });
  });
}
