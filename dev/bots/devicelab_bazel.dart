// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// A devicelab task that has a Bazel test, run as that test.
//
// dev/devicelab's runner (`dart bin/test_runner.dart test -t <task>`, what
// the devicelab recipe runs on a task's builder) hands a task that has a
// test here (lib/framework/bazel_tasks.dart): package:flutter_devicelab
// cannot import bazel.dart, this package depending on it, so the runner
// starts this script.
//
//   dart dev/bots/devicelab_bazel.dart --task <task> [--trial]
//       [--results-file <path>] [--luci-builder <name>] [--git-branch <branch>]
//
// The task runs as `bazelisk test //dev/devicelab:<task>`
// (build_defs/dart/devicelab_task.bzl): the runner again, inside the test,
// in the flutter tool's SDK facsimile on the prebuilt engine -- with this
// machine's Android SDK and JDK, as the test takes them (bazelToolEnvironment),
// and a Gradle home under Bazel's own (bazelGradleHome). The test's output
// is this script's as it comes.
//
// The recipe reads the runner's word on flakiness (`flaky: true`) among the
// last ten lines of its step's output, and Bazel's summary comes after the
// test's: so this script says the runner's line again as its own last line
// (devicelabFlakyLine).
//
// The results file is written here, not in the test: it records the
// checkout's commit, which the runner asks git for, and the test's SDK is
// no checkout. The runner inside the test leaves the task's result among
// the test's outputs instead (`--task-result-file`), and this script makes
// the results file of it as the runner would have (MetricsResultWriter).
//
// `--trial`: the test is on trial on the task's builder (dev/devicelab's
// kBazelTasksOnTrial), and the runner runs the task in the checkout after a
// test that failed. The test gets kDevicelabTrialTestTimeout then, so that
// one that hangs leaves the builder's step time for the task.
//
// Exits with 0 when the test passed, which is when the runner inside it
// did: the task succeeded in one of its attempts.

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter_devicelab/framework/metrics_result_writer.dart';
import 'package:flutter_devicelab/framework/task_result.dart';
import 'package:path/path.dart' as path;

import 'bazel.dart';
import 'run_command.dart';
import 'utils.dart';

/// The file a task's test leaves its result in, among the test's outputs
/// (`--task-result-file`; build_defs/dart/devicelab_task.bzl names it).
const String kDevicelabTaskResultFile = 'task_result.json';

/// The test of [task].
String devicelabTaskLabel(String task) => '//dev/devicelab:$task';

/// The seconds a test on trial gets (`--trial`): Bazel ends it there, and
/// the runner goes on to the task in the checkout. Twenty minutes: well over
/// what the first task's test takes with an empty Gradle home (about twelve
/// on a workstation), and with a Bazel that starts from nothing before it
/// and the task after it still inside [kDevicelabTrialStepSeconds].
const int kDevicelabTrialTestTimeout = 20 * 60;

/// The seconds the step of a task on trial needs on its builder: the test
/// ([kDevicelabTrialTestTimeout]), a Bazel that starts from nothing before
/// it, and the task in the checkout after it. The recipe ends the step after
/// 30 minutes unless the builder's `test_timeout_secs` in .ci.yaml says
/// otherwise; ci_yaml_validation_test holds the builders of the tasks on
/// trial to this.
const int kDevicelabTrialStepSeconds = 45 * 60;

/// `bazelisk`'s words for the test of [task]: a shard's ([BazelShard.run]),
/// with the test's output as it comes, the variables of [environment] the
/// test takes the machine's Android SDK and JDK from, and [gradleHome] for
/// its Gradle home. [trial]: the test's time is bounded
/// ([kDevicelabTrialTestTimeout]).
List<String> devicelabBazelArguments(
  String task, {
  required String gradleHome,
  required Map<String, String> environment,
  bool trial = false,
}) {
  return <String>[
    ...bazelStartupOptions(),
    'test',
    ...bazelTestOptions(),
    // After bazelTestOptions' own word about the output, so this one holds.
    '--test_output=streamed',
    if (trial) '--test_timeout=$kDevicelabTrialTestTimeout',
    for (final String name in bazelToolEnvironment)
      if (environment.containsKey(name)) '--test_env=$name',
    '--$kBazelGradleHomeFlag=$gradleHome',
    '--sandbox_writable_path=$gradleHome',
    '--',
    devicelabTaskLabel(task),
  ];
}

/// The file the test of [task] left its result in, under [testlogs]
/// (`bazel info bazel-testlogs`).
File devicelabTaskResultFile(String testlogs, String task) {
  return File(
    path.join(testlogs, 'dev', 'devicelab', task, 'test.outputs', kDevicelabTaskResultFile),
  );
}

/// The log Bazel keeps of the test of [task], under [testlogs]: the test's
/// output.
File devicelabTestLog(String testlogs, String task) {
  return File(path.join(testlogs, 'dev', 'devicelab', task, 'test.log'));
}

/// Whether [file] is there and a test started at [since] can have written
/// it. Bazel clears a test's outputs and its log before it runs the test,
/// but where it does not get to run it -- a build that failed -- an earlier
/// run's are still there, in a Bazel home that outlives the run (a
/// developer's).
bool _writtenSince(File file, DateTime since) {
  return file.existsSync() && !file.lastModifiedSync().isBefore(since);
}

/// The task's result as the runner inside the test wrote it into [file]
/// ([TaskResult.toJson]). Null when there is no such file or it is not
/// one: the test ended before its runner had a result. Null too when the
/// file is older than [since], the moment the test was started: an earlier
/// run's ([_writtenSince]).
TaskResult? readDevicelabTaskResult(File file, {required DateTime since}) {
  if (!_writtenSince(file, since)) {
    return null;
  }
  final Object? decoded;
  try {
    decoded = json.decode(file.readAsStringSync());
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, dynamic> || decoded['success'] is! bool) {
    return null;
  }
  return TaskResult.fromJson(decoded);
}

/// The runner's word on flakiness in [log], a test's output: its last line
/// that is `flaky: true` or `flaky: false` (runner.dart's runTasks: true
/// when the task succeeded after an attempt that failed). Null when the
/// runner said neither: the test ended before it did.
String? devicelabFlakyLine(String log) {
  String? word;
  for (final String line in const LineSplitter().convert(log)) {
    final String trimmed = line.trim();
    if (trimmed == 'flaky: true' || trimmed == 'flaky: false') {
      word = trimmed;
    }
  }
  return word;
}

/// [devicelabFlakyLine] of the test's log [file], when a test started at
/// [since] can have written it ([_writtenSince]); null otherwise. The log is
/// whatever the task's tools printed: bytes that are no UTF-8 are no reason
/// to fail.
String? readDevicelabFlakyLine(File file, {required DateTime since}) {
  if (!_writtenSince(file, since)) {
    return null;
  }
  return devicelabFlakyLine(utf8.decode(file.readAsBytesSync(), allowMalformed: true));
}

Future<String?> _testlogs(String bazelisk) async {
  final CommandResult result = await runCommand(
    bazelisk,
    <String>[
      ...bazelStartupOptions(),
      'info',
      if (isLuci) '--config=ci',
      ...bazelBotCacheOptions(build: false),
      'bazel-testlogs',
    ],
    workingDirectory: flutterRoot,
    environment: bazelCommandEnvironment(),
    outputMode: OutputMode.capture,
    expectedExit: ExpectedExit.any,
  );
  if (result.exitCode != 0) {
    return null;
  }
  return result.flattenedStdout!.trim().split('\n').last.trim();
}

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('task', mandatory: true, help: "The task, as the runner's -t names it.")
    ..addFlag(
      'trial',
      negatable: false,
      help:
          'The test is on trial: the runner runs the task in the checkout '
          'after a test that failed, and the time of the test is bounded.',
    )
    ..addOption('results-file', help: "The runner's --results-file.")
    ..addOption('luci-builder', help: "The runner's --luci-builder.")
    ..addOption('git-branch', help: "The runner's --git-branch.");
  final ArgResults options;
  try {
    options = parser.parse(arguments);
  } on FormatException catch (error) {
    // print, here and below: it has written its line when exit ends the
    // program, and the lines stay in the order they were said.
    print('${error.message}\n${parser.usage}');
    exit(64);
  }
  final task = options['task'] as String;
  final trial = options['trial'] as bool;
  final resultsPath = options['results-file'] as String?;
  if (trial) {
    print(
      '${devicelabTaskLabel(task)} is on trial: it gets ${kDevicelabTrialTestTimeout ~/ 60} of '
      "the ${kDevicelabTrialStepSeconds ~/ 60} minutes of its builder's step, and the runner "
      'runs the task in the checkout after a test that failed.',
    );
  }

  final String? bazelisk = await findBazelisk();
  if (bazelisk == null || !await ensureBazel(bazelisk)) {
    exit(1);
  }
  // The engine's Android artifacts in bin/cache, which the test's SDK is
  // made of (the prebuilt engine).
  await precacheForBazelToolTests(android: true);
  if (hasError) {
    exit(1);
  }

  final String gradleHome = bazelGradleHome();
  // A path Bazel is to make writable in the sandbox must exist.
  Directory(gradleHome).createSync(recursive: true);
  // To the second, as a file's time is kept.
  final DateTime started = DateTime.now().subtract(const Duration(seconds: 1));
  final CommandResult test = await runCommand(
    bazelisk,
    devicelabBazelArguments(
      task,
      gradleHome: gradleHome,
      environment: Platform.environment,
      trial: trial,
    ),
    workingDirectory: flutterRoot,
    environment: bazelCommandEnvironment(),
    expectedExit: ExpectedExit.any,
  );

  final String? testlogs = await _testlogs(bazelisk);
  final TaskResult? result = testlogs == null
      ? null
      : readDevicelabTaskResult(devicelabTaskResultFile(testlogs, task), since: started);
  final String? flaky = testlogs == null
      ? null
      : readDevicelabFlakyLine(devicelabTestLog(testlogs, task), since: started);
  if (result == null) {
    print(
      '${devicelabTaskLabel(task)} left no task result (bazelisk exited with ${test.exitCode}): '
      'the test did not run, or ended before its runner had one.',
    );
  } else if (resultsPath != null) {
    await MetricsResultWriter().writeTaskResultToFile(
      builderName: options['luci-builder'] as String?,
      gitBranch: options['git-branch'] as String?,
      result: result,
      resultsPath: resultsPath,
    );
  }
  // The runner's word on flakiness, as the last line: where the recipe
  // reads it.
  if (flaky != null) {
    print(flaky);
  }
  exit(result != null && test.exitCode == 0 ? 0 : 1);
}
