// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as path;

import 'utils.dart';

/// The tasks the runner hands to Bazel on a Linux bot ([handsTaskToBazel]).
/// Each needs no device and has a Bazel test (`//dev/devicelab:<task>`),
/// which the package's BUILD.bazel declares
/// (build_defs/dart/devicelab_task.bzl); bazel_tasks_test holds every name
/// to the BUILD file.
///
/// The BUILD file may declare more tests than are named here: a task that
/// is not named runs in the checkout on its builder, as it did, and its
/// test runs for whoever asks Bazel for it.
const Set<String> kBazelTasks = <String>{'gradle_plugin_light_apk_test'};

/// The tasks of [kBazelTasks] whose test is on trial on its builder
/// ([isBazelTrial]). A bot's run of one whose test fails -- the task in it,
/// the build before it, or Bazel itself -- goes on to run the task in the
/// checkout, and that run is the task's result: the trial fails its builder
/// only where the task in the checkout fails. The two runs have to fit in
/// the builder's step, so the test's time is bounded (dev/bots'
/// devicelab_bazel.dart, `--trial`) and the builder's step is given room for
/// both (.ci.yaml: `test_timeout_secs`).
///
/// A task is taken out of this set when its test has passed on its builder.
const Set<String> kBazelTasksOnTrial = <String>{'gradle_plugin_light_apk_test'};

/// The variable Bazel sets for a test it runs.
const String kBazelTestVariable = 'BAZEL_TEST';

/// The variable a LUCI bot's task sets (to `True`), as dev/bots reads it.
const String kLuciVariable = 'LUCI_CI';

/// Whether `test -t [task]` runs the task as its Bazel test instead of in
/// this checkout.
///
/// It can when the task has one ([kBazelTasks]) and the host is a Linux
/// one, the tests' -- unless the run is itself inside a Bazel test
/// ([kBazelTestVariable] in [environment]; the test's own command says
/// `--no-bazel` too), or was given an option the test has no way to honour
/// ([plain] false: a device, a local engine, arguments for the task, an
/// emulator, `--silent`, `--exit`).
///
/// It does when the run says so ([asked]: `--bazel` or `--no-bazel`), and
/// when the run says nothing ([asked] null) on a LUCI bot
/// ([kLuciVariable]): the task's builder runs the recipe's command as it
/// is, and a person's `test -t` on a workstation stays what it was.
bool handsTaskToBazel(
  String task, {
  required bool? asked,
  required bool plain,
  required bool isLinux,
  required Map<String, String> environment,
}) {
  return (asked ?? environment[kLuciVariable] == 'True') &&
      plain &&
      isLinux &&
      kBazelTasks.contains(task) &&
      !environment.containsKey(kBazelTestVariable);
}

/// Whether a run that hands [task] to Bazel is a trial of the task's test
/// ([kBazelTasksOnTrial]): the task is on trial, and the run did not ask for
/// the test ([asked] null: a bot's run). A run that says `--bazel` wants the
/// test's result as it is.
bool isBazelTrial(String task, {required bool? asked}) {
  return asked == null && kBazelTasksOnTrial.contains(task);
}

/// The words after `dart` of the command that runs [task] as its Bazel
/// test: dev/bots' devicelab_bazel.dart in the SDK at [flutterRoot] -- that
/// package has what a Bazel command needs, and depends on this one, so the
/// script is started, not imported. [resultsPath] is made absolute: the
/// script's working directory is its own business. [trial]: the run is a
/// trial of the test ([isBazelTrial]), and the script bounds the test's
/// time.
List<String> bazelTaskCommand(
  String task, {
  required String flutterRoot,
  bool trial = false,
  String? resultsPath,
  String? luciBuilder,
  String? gitBranch,
}) {
  return <String>[
    path.join(flutterRoot, 'dev', 'bots', 'devicelab_bazel.dart'),
    '--task',
    task,
    if (trial) '--trial',
    if (resultsPath != null) ...<String>['--results-file', path.absolute(resultsPath)],
    if (luciBuilder != null) ...<String>['--luci-builder', luciBuilder],
    if (gitBranch != null) ...<String>['--git-branch', gitBranch],
  ];
}

/// Runs [task] as its Bazel test ([bazelTaskCommand]), with this process's
/// own input and output, and answers with its exit code: 0 when the task
/// succeeded.
Future<int> runTaskUnderBazel(
  String task, {
  bool trial = false,
  String? resultsPath,
  String? luciBuilder,
  String? gitBranch,
}) async {
  print('$task has a Bazel test and runs as it (--no-bazel runs the task in this checkout).');
  final Process process = await Process.start(
    dartBin,
    bazelTaskCommand(
      task,
      flutterRoot: flutterDirectory.path,
      trial: trial,
      resultsPath: resultsPath,
      luciBuilder: luciBuilder,
      gitBranch: gitBranch,
    ),
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}
