// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:bazel_tools/bazel_tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// testing/gtest_parallel_run.sh puts a googletest suite through
/// gtest-parallel the way testing/run_tests.py does. These tests run the
/// script itself with a stand-in for Python that prints its arguments and
/// what it finds in its environment, and ends as it is told: what the runner
/// is given and in which order, which of Bazel's variables are gone before
/// it starts, run_tests.py's `allowed_failure_output`
/// (`FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT`), and the Vulkan driver's manifest
/// by its absolute path (`VK_DRIVER_FILES`).
void main() {
  final String repoRoot = findRepositoryRoot()!;
  final String wrapper = p.joinAll(<String>[
    repoRoot,
    'engine',
    'src',
    'flutter',
    'testing',
    'gtest_parallel_run.sh',
  ]);
  late io.Directory temp;
  late String python;

  setUp(() {
    temp = io.Directory.systemTemp.createTempSync('gtest_parallel_run_test');
    python = p.join(temp.path, 'python3');
    io.File(python).writeAsStringSync(r'''
#!/bin/bash
printf 'arg:%s\n' "$@"
echo "premature:${TEST_PREMATURE_EXIT_FILE-unset}"
echo "xml:${XML_OUTPUT_FILE-unset}"
echo "gtest_shards:${GTEST_TOTAL_SHARDS-unset}"
echo "cache:${XDG_CACHE_HOME-unset}"
echo "vk_driver_files:${VK_DRIVER_FILES-unset}"
if [[ -n "${FAKE_OUTPUT:-}" ]]; then
  echo "$FAKE_OUTPUT"
fi
if [[ -n "${FAKE_STDERR:-}" ]]; then
  echo "$FAKE_STDERR" >&2
fi
exit "${FAKE_EXIT:-0}"
''');
    final io.ProcessResult chmod = io.Process.runSync('chmod', <String>['+x', python]);
    expect(chmod.exitCode, 0);
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  // The wrapper with the stand-in, in an environment that holds the PATH and
  // what the test names and nothing else: the test may itself run under
  // Bazel, whose variables for it are not this run's.
  io.ProcessResult run(
    List<String> arguments, {
    Map<String, String> environment = const <String, String>{},
    String? workingDirectory,
  }) {
    return io.Process.runSync(
      'bash',
      <String>[wrapper, python, 'gtest-parallel', ...arguments],
      environment: <String, String>{
        'PATH': io.Platform.environment['PATH'] ?? '/usr/bin:/bin',
        'TEST_TMPDIR': temp.path,
        ...environment,
      },
      includeParentEnvironment: false,
      workingDirectory: workingDirectory,
    );
  }

  List<String> argumentsOf(io.ProcessResult result) => (result.stdout as String)
      .split('\n')
      .where((String line) => line.startsWith('arg:'))
      .map((String line) => line.substring('arg:'.length))
      .toList();

  const allowed =
      '[MTLCompiler createVertexStageAndLinkPipelineWithFragment:\n'
      '[MTLCompiler pipelineStateWithVariant:';

  test("the runner gets --repeat=2, its options, the binary and the binary's arguments", () {
    final io.ProcessResult result = run(<String>[
      '--workers=8',
      '--timeout=90',
      'suite_binary',
      '--',
      '--golden-dir=x',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(argumentsOf(result), <String>[
      '-B',
      'gtest-parallel',
      '--repeat=2',
      '--workers=8',
      '--timeout=90',
      'suite_binary',
      '--',
      '--golden-dir=x',
    ]);
    expect(result.stdout, contains('cache:${p.join(temp.path, 'gtest_parallel_run.cache')}\n'));
  });

  test('a --repeat among the options follows the one the wrapper adds, and so replaces it', () {
    final io.ProcessResult result = run(<String>['--repeat=1', '--gtest_filter=A.B:C.D', 'binary']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final List<String> arguments = argumentsOf(result);
    expect(arguments.indexOf('--repeat=2'), lessThan(arguments.indexOf('--repeat=1')));
    expect(arguments.last, 'binary');
  });

  test("Bazel's shards become the runner's; the files every process would share are not named", () {
    final String status = p.join(temp.path, 'shard_status');
    final io.ProcessResult result = run(
      <String>['binary'],
      environment: <String, String>{
        'TEST_TOTAL_SHARDS': '16',
        'TEST_SHARD_INDEX': '3',
        'TEST_SHARD_STATUS_FILE': status,
        'GTEST_TOTAL_SHARDS': '16',
        'GTEST_SHARD_INDEX': '3',
        'XML_OUTPUT_FILE': p.join(temp.path, 'test.xml'),
        'TEST_PREMATURE_EXIT_FILE': p.join(temp.path, 'premature'),
        'TEST_UNDECLARED_OUTPUTS_DIR': p.join(temp.path, 'outputs'),
      },
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(
      argumentsOf(result),
      containsAllInOrder(<String>[
        '--repeat=2',
        '--shard_count=16',
        '--shard_index=3',
        '--output_dir=${p.join(temp.path, 'outputs')}',
        'binary',
      ]),
    );
    expect(io.File(status).existsSync(), isTrue);
    expect(result.stdout, contains('premature:unset\n'));
    expect(result.stdout, contains('xml:unset\n'));
    expect(result.stdout, contains('gtest_shards:unset\n'));
  });

  test("the Vulkan driver's manifest reaches the tests by its absolute path", () {
    // A test's environment names the manifest from the runfiles tree, where
    // the wrapper starts (ui_unittests' VK_DRIVER_FILES); run_tests.py
    // names it by its absolute path, which ANGLE's change of the working
    // directory does not break. The directory as the shell names it: a
    // Mac's temporary directory is reached through a link.
    final String here = temp.resolveSymbolicLinksSync();
    final io.ProcessResult result = run(
      <String>['binary'],
      environment: <String, String>{'VK_DRIVER_FILES': 'package/vk_swiftshader_icd.json'},
      workingDirectory: here,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(
      result.stdout,
      contains('vk_driver_files:${p.join(here, 'package', 'vk_swiftshader_icd.json')}\n'),
    );
    // Of a list, the relative entries; an absolute one stays as it is.
    final io.ProcessResult list = run(
      <String>['binary'],
      environment: <String, String>{'VK_DRIVER_FILES': '/absolute/a.json:b.json'},
      workingDirectory: here,
    );
    expect(list.stdout, contains('vk_driver_files:/absolute/a.json:${p.join(here, 'b.json')}\n'));
    // A suite that names none gets none.
    expect(run(<String>['binary']).stdout, contains('vk_driver_files:unset\n'));
  });

  test("without allowed strings the runner's exit code is the wrapper's", () {
    expect(run(<String>['binary'], environment: <String, String>{'FAKE_EXIT': '5'}).exitCode, 5);
    expect(run(<String>['binary']).exitCode, 0);
  });

  test('a failed run with an allowed string in its output passes, on either stream', () {
    for (final stream in <String>['FAKE_OUTPUT', 'FAKE_STDERR']) {
      final io.ProcessResult result = run(
        <String>['binary'],
        environment: <String, String>{
          'FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT': allowed,
          'FAKE_EXIT': '1',
          stream: 'error: [MTLCompiler pipelineStateWithVariant:] failed assertion',
        },
      );
      expect(result.exitCode, 0, reason: '$stream: ${result.stdout}${result.stderr}');
      // The runner's output is passed on, and the allowance is said.
      expect(result.stdout, contains('[MTLCompiler pipelineStateWithVariant:] failed assertion'));
      expect(
        result.stdout,
        contains(
          'the run failed (exit code 1) with "[MTLCompiler pipelineStateWithVariant:" in its output',
        ),
      );
    }
  });

  test('a failed run without an allowed string fails with its own code', () {
    final io.ProcessResult result = run(
      <String>['binary'],
      environment: <String, String>{
        'FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT': allowed,
        'FAKE_EXIT': '3',
        'FAKE_OUTPUT': '[  FAILED  ] SomeTest.Fails',
      },
    );
    expect(result.exitCode, 3);
    expect(result.stdout, contains('[  FAILED  ] SomeTest.Fails'));
    expect(result.stdout, isNot(contains('allowed')));
  });

  test('a run that passes says nothing of the allowance, whatever it printed', () {
    final io.ProcessResult result = run(
      <String>['binary'],
      environment: <String, String>{
        'FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT': allowed,
        'FAKE_OUTPUT': '[MTLCompiler pipelineStateWithVariant:] mentioned by a passing run',
      },
    );
    expect(result.exitCode, 0);
    expect(result.stdout, isNot(contains('allowed')));
  });
}
