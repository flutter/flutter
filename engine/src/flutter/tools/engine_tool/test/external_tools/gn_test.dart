// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:engine_tool/src/gn.dart';
import 'package:engine_tool/src/label.dart';
import 'package:engine_tool/src/logger.dart';
import 'package:path/path.dart' as p;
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

  group('gn.desc when no targets match', () {
    late TestEnvironment testEnv;

    setUp(() {
      testEnv = TestEnvironment.withTestEngine(
        cannedProcesses: [
          CannedProcess(
            (List<String> command) => command.contains('desc'),
            exitCode: 1,
            stdout: 'The input foo:bar matches no targets, configs or files.',
          ),
        ],
      );
      io.Directory(
        p.join(testEnv.environment.engine.flutterDir.path, 'fml'),
      ).createSync(recursive: true);
    });

    tearDown(() {
      testEnv.cleanup();
    });

    Future<String> warningFor(String pattern) async {
      final gn = Gn.fromEnvironment(testEnv.environment);
      expect(await gn.desc('out/Release', TargetPattern.parse(pattern)), isEmpty);
      final List<String> warnings = [
        for (final r in testEnv.testLogs)
          if (r.level == Logger.warningLevel) r.message.trim(),
      ];
      expect(warnings, hasLength(1));
      return warnings.single;
    }

    test('suggests the //flutter/ prefix when that directory exists', () async {
      expect(
        await warningFor('//fml:fml_unittests'),
        'No targets matched the pattern `//fml:fml_unittests`. '
        'Did you mean `//flutter/fml:fml_unittests`?',
      );
    });

    test('suggests the //flutter/ prefix for a recursive pattern', () async {
      expect(
        await warningFor('//fml/...'),
        'No targets matched the pattern `//fml/...`. Did you mean `//flutter/fml/...`?',
      );
    });

    test('suggests listing the package for an unknown target', () async {
      expect(
        await warningFor('//flutter/fml:nope'),
        'No targets matched the pattern `//flutter/fml:nope`. '
        'To list the targets in `//flutter/fml`, run `et query targets //flutter/fml:all`.',
      );
    });

    test('does not suggest a prefix when the directory does not exist', () async {
      expect(await warningFor('//nope/...'), 'No targets matched the pattern `//nope/...`.');
    });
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

  test('gn.desc logs leading GN warnings and parses trailing JSON', () async {
    final testEnv = TestEnvironment.withTestEngine(
      cannedProcesses: [
        CannedProcess(
          (List<String> command) => command.contains('desc'),
          stdout:
              'WARNING at build arg file (use "gn args <out_dir>" to edit):45:39: Build argument has no effect.\r\n'
              'dart_use_fallback_root_certificates = true\r\n'
              'The build continued as if that argument was unspecified.\r\n'
              '\r\n'
              '{\r\n'
              '  "//flutter/fml:fml_unittests": {\r\n'
              '    "outputs": ["//out/host_debug/fml_unittests.exe"],\r\n'
              '    "testonly": true,\r\n'
              '    "type": "executable"\r\n'
              '  }\r\n'
              '}\r\n',
        ),
      ],
    );
    addTearDown(testEnv.cleanup);

    final gn = Gn.fromEnvironment(testEnv.environment);
    final List<BuildTarget> targets = await gn.desc(
      'out/host_debug',
      TargetPattern('//flutter/fml', 'fml_unittests'),
    );
    expect(targets, hasLength(1));
    expect(
      targets.single,
      ExecutableBuildTarget(
        label: Label('//flutter/fml', 'fml_unittests'),
        testOnly: true,
        executable: 'out/host_debug/fml_unittests.exe',
      ),
    );
    expect(
      testEnv.testLogs.map((r) => r.message).join('\n'),
      contains('dart_use_fallback_root_certificates'),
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
