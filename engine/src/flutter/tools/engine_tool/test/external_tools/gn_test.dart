// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:engine_tool/src/gn.dart';
import 'package:engine_tool/src/label.dart';
import 'package:engine_tool/src/logger.dart';
import 'package:test/test.dart';

import '../src/utils.dart';

void main() {
  test('gn.desc handles a non-zero exit code', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          exitCode: 1,
          stdout: 'stdout',
          stderr: 'stderr',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    expect(
      () => gn.desc('out/Release', TargetPattern('//foo', 'bar')),
      throwsA(
        isA<FatalError>().having(
          (a) => a.toString(),
          'toString()',
          allOf([
            contains('Failed to run'),
            contains('exit code 1'),
            contains('STDOUT:\nstdout'),
            contains('STDERR:\nstderr'),
          ]),
        ),
      ),
    );
  });

  test('gn.desc handles unparseable stdout', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess((List<String> command) => command.contains('desc'), stdout: 'not json'),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    expect(
      () => gn.desc('out/Release', TargetPattern('//foo', 'bar')),
      throwsA(
        isA<FatalError>().having(
          (a) => a.toString(),
          'toString()',
          allOf([contains('Failed to parse JSON'), contains('not json')]),
        ),
      ),
    );
  });

  test('gn.desc parses build targets', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout: '''
            {
              "//foo/bar:baz_test": {
                "outputs": ["//out/host_debug/foo/bar/baz_test"],
                "testonly": true,
                "type": "executable"
              },
              "//foo/bar:baz_shared_library": {
                "testonly": false,
                "type": "shared_library"
              },
              "//foo/bar:baz_static_library": {
                "testonly": false,
                "type": "static_library"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//foo', 'bar'));
    expect(targets, hasLength(3));

    // There should be exactly one binary test target and two library targets.
    final ExecutableBuildTarget testTarget = targets.whereType<ExecutableBuildTarget>().single;
    expect(
      testTarget,
      ExecutableBuildTarget(
        label: Label('//foo/bar', 'baz_test'),
        testOnly: true,
        executable: 'out/host_debug/foo/bar/baz_test',
      ),
    );

    final List<LibraryBuildTarget> libraryTargets = targets
        .whereType<LibraryBuildTarget>()
        .toList();
    expect(libraryTargets, hasLength(2));
    expect(
      libraryTargets.contains(
        LibraryBuildTarget(label: Label('//foo/bar', 'baz_shared_library'), testOnly: false),
      ),
      isTrue,
    );
    expect(
      libraryTargets.contains(
        LibraryBuildTarget(label: Label('//foo/bar', 'baz_static_library'), testOnly: false),
      ),
      isTrue,
    );
  });

  test('parses a group', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout: '''
            {
              "//foo/bar:baz_group": {
                "deps": ["//foo/bar:baz_shared_library"],
                "testonly": true,
                "type": "group"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//foo', 'bar'));
    expect(targets, hasLength(1));

    final BuildTarget groupTarget = targets.single;
    expect(
      groupTarget,
      GroupBuildTarget(
        label: Label('//foo/bar', 'baz_group'),
        testOnly: true,
        deps: [Label('//foo/bar', 'baz_shared_library')],
      ),
    );
  });

  test('parses a dart_test action as an executable', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout: '''
            {
              "//foo/bar:baz_test": {
                "outputs": ["//out/host_debug/foo/bar/baz_test"],
                "testonly": true,
                "type": "action",
                "metadata": {
                  "action_type": ["dart_test"]
                }
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//foo', 'bar'));
    expect(targets, hasLength(1));

    final BuildTarget testTarget = targets.single;
    expect(
      testTarget,
      ExecutableBuildTarget(
        label: Label('//foo/bar', 'baz_test'),
        testOnly: true,
        executable: 'out/host_debug/foo/bar/baz_test',
      ),
    );
  });

  test('parses a group in the root package', () async {
    // Mirrors the `default` and `dist` groups in the top-level BUILD.gn, which
    // previously crashed `et query targets`.
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout: '''
            {
              "//:default": {
                "deps": ["//flutter:flutter"],
                "testonly": true,
                "type": "group"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//...'));

    expect(targets, [
      GroupBuildTarget(
        label: Label('//', 'default'),
        testOnly: true,
        deps: [Label('//flutter', 'flutter')],
      ),
    ]);
  });

  test('skips a target with an unparseable label instead of failing', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout: '''
            {
              "//foo/bar:1_invalid": {
                "deps": [],
                "testonly": true,
                "type": "group"
              },
              "//foo/bar:baz_group": {
                "deps": [],
                "testonly": true,
                "type": "group"
              }
            }
          ''',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//...'));

    expect(targets, [
      GroupBuildTarget(label: Label('//foo/bar', 'baz_group'), testOnly: true, deps: const []),
    ]);
    expect(
      testEnv.testLogs.map((r) => r.message),
      contains(contains('Skipping //foo/bar:1_invalid')),
    );
  });

  group('unknown target types', () {
    const descOutput = '''
      {
        "//foo/bar:baz_sources": {
          "testonly": false,
          "type": "source_set"
        },
        "//foo/bar:baz_group": {
          "deps": [],
          "testonly": true,
          "type": "group"
        }
      }
    ''';

    test('are skipped without a warning by default', () async {
      final testEnv = TestEnvironment.withTestEngine(
        cannedProcesses: [
          CannedProcess((List<String> command) => command.contains('desc'), stdout: descOutput),
        ],
      );
      addTearDown(testEnv.cleanup);

      final gn = Gn.fromEnvironment(testEnv.environment);
      final List<BuildTarget> targets = await gn.desc('out/Release', TargetPattern('//...'));

      expect(targets.map((t) => t.label), [Label('//foo/bar', 'baz_group')]);
      expect(testEnv.testLogs, isEmpty);
    });

    test('are reported at the info (verbose) level', () async {
      final testEnv = TestEnvironment.withTestEngine(
        logLevel: Logger.infoLevel,
        cannedProcesses: [
          CannedProcess((List<String> command) => command.contains('desc'), stdout: descOutput),
        ],
      );
      addTearDown(testEnv.cleanup);

      final gn = Gn.fromEnvironment(testEnv.environment);
      await gn.desc('out/Release', TargetPattern('//...'));

      final List<LogRecord> unknown = testEnv.testLogs
          .where((r) => r.message.contains('Unknown target type'))
          .toList();
      expect(unknown, hasLength(1));
      expect(unknown.single.level, Logger.infoLevel);
      expect(unknown.single.message, contains('//foo/bar:baz_sources: type=source_set'));
    });
  });
}
