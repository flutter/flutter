// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_devicelab/framework/task_result.dart';
import 'package:path/path.dart' as path;

import '../bazel.dart';
import '../devicelab_bazel.dart';
import 'common.dart';

void main() {
  const task = 'gradle_plugin_light_apk_test';

  group('devicelabBazelArguments', () {
    final String gradleHome = path.join('a', 'gradle');

    test("are a shard's words for one test, its output as it comes", () {
      final List<String> arguments = devicelabBazelArguments(
        task,
        gradleHome: gradleHome,
        environment: const <String, String>{},
      );
      expect(arguments.take(bazelStartupOptions().length), bazelStartupOptions());
      expect(arguments[bazelStartupOptions().length], 'test');
      expect(arguments, containsAll(bazelTestOptions()));
      expect(arguments, contains('--config=prebuilt_engine'));
      // The last word about the output is the one Bazel takes.
      expect(
        arguments.lastWhere((String argument) => argument.startsWith('--test_output=')),
        '--test_output=streamed',
      );
      // The task's test alone, after the options.
      expect(arguments.skip(arguments.length - 2), <String>['--', '//dev/devicelab:$task']);
    });

    test("name the Gradle home, and make it the sandbox's to write", () {
      final List<String> arguments = devicelabBazelArguments(
        task,
        gradleHome: gradleHome,
        environment: const <String, String>{},
      );
      expect(arguments, contains('--//build_defs/android:gradle_home=$gradleHome'));
      expect(arguments, contains('--sandbox_writable_path=$gradleHome'));
    });

    test('bound the time of a test on trial, and of no other', () {
      Iterable<String> timeouts(List<String> arguments) {
        // An option: before the `--` that ends them.
        return arguments
            .take(arguments.indexOf('--'))
            .where((String argument) => argument.startsWith('--test_timeout'));
      }

      expect(
        timeouts(
          devicelabBazelArguments(
            task,
            gradleHome: gradleHome,
            environment: const <String, String>{},
          ),
        ),
        isEmpty,
      );
      expect(
        timeouts(
          devicelabBazelArguments(
            task,
            gradleHome: gradleHome,
            environment: const <String, String>{},
            trial: true,
          ),
        ),
        // In seconds, as Bazel takes it.
        <String>['--test_timeout=1200'],
      );
    });

    test("hand on the machine's Android SDK and JDK, when it names them", () {
      expect(
        devicelabBazelArguments(
          task,
          gradleHome: gradleHome,
          environment: const <String, String>{},
        ).where((String argument) => argument.startsWith('--test_env')),
        isEmpty,
      );
      expect(
        devicelabBazelArguments(
          task,
          gradleHome: gradleHome,
          environment: const <String, String>{
            'JAVA_HOME': '/a/jdk',
            'ANDROID_HOME': '/an/sdk',
            'HOME': '/a/home',
          },
        ).where((String argument) => argument.startsWith('--test_env')),
        // By name: the value is the test's to read, and is no word of the
        // command.
        <String>['--test_env=JAVA_HOME', '--test_env=ANDROID_HOME'],
      );
    });
  });

  group('the task result', () {
    late Directory testlogs;
    // Before any file of these tests was written.
    final longAgo = DateTime(2000);

    setUp(() {
      testlogs = Directory.systemTemp.createTempSync('devicelab_bazel_test.');
    });

    tearDown(() {
      testlogs.deleteSync(recursive: true);
    });

    test("is among the outputs of the task's test", () {
      expect(
        devicelabTaskResultFile(testlogs.path, task).path,
        path.join(testlogs.path, 'dev', 'devicelab', task, 'test.outputs', 'task_result.json'),
      );
    });

    test('is read as the runner wrote it', () {
      final File file = devicelabTaskResultFile(testlogs.path, task)..createSync(recursive: true);
      file.writeAsStringSync(json.encode(TaskResult.success(null).toJson()));
      expect(readDevicelabTaskResult(file, since: longAgo)!.succeeded, isTrue);
      file.writeAsStringSync(json.encode(TaskResult.failure('Expected to find a file').toJson()));
      final TaskResult failure = readDevicelabTaskResult(file, since: longAgo)!;
      expect(failure.failed, isTrue);
      expect(failure.message, 'Expected to find a file');
      file.writeAsStringSync(
        json.encode(
          TaskResult.success(
            <String, dynamic>{'score': 2},
            benchmarkScoreKeys: <String>['score'],
          ).toJson(),
        ),
      );
      final TaskResult scored = readDevicelabTaskResult(file, since: longAgo)!;
      expect(scored.data, <String, dynamic>{'score': 2});
      expect(scored.benchmarkScoreKeys, <String>['score']);
    });

    test('is none when the test left no file, or no result in it', () {
      final File file = devicelabTaskResultFile(testlogs.path, task);
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
      file.createSync(recursive: true);
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
      file.writeAsStringSync('{"success": ');
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
      file.writeAsStringSync('["success"]');
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
      // JSON, and a map, but no task result: it does not say whether the
      // task succeeded.
      file.writeAsStringSync('{}');
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
      file.writeAsStringSync('{"success": "yes"}');
      expect(readDevicelabTaskResult(file, since: longAgo), isNull);
    });

    test("is none when the file is an earlier run's", () {
      final File file = devicelabTaskResultFile(testlogs.path, task)..createSync(recursive: true);
      file.writeAsStringSync(json.encode(TaskResult.success(null).toJson()));
      final written = DateTime(2026, 12, 24, 7);
      file.setLastModifiedSync(written);
      // A test started after the file was written did not write it.
      expect(
        readDevicelabTaskResult(file, since: written.add(const Duration(minutes: 10))),
        isNull,
      );
      // One started before did.
      expect(
        readDevicelabTaskResult(
          file,
          since: written.subtract(const Duration(minutes: 10)),
        )!.succeeded,
        isTrue,
      );
      expect(readDevicelabTaskResult(file, since: longAgo)!.succeeded, isTrue);
      // To the moment: a file's time is kept to the second, and the caller
      // allows for that.
      expect(readDevicelabTaskResult(file, since: written)!.succeeded, isTrue);
    });
  });

  group("the runner's word on flakiness", () {
    late Directory testlogs;
    final longAgo = DateTime(2000);

    setUp(() {
      testlogs = Directory.systemTemp.createTempSync('devicelab_bazel_test.');
    });

    tearDown(() {
      testlogs.deleteSync(recursive: true);
    });

    test("is read in the log of the task's test", () {
      expect(
        devicelabTestLog(testlogs.path, task).path,
        path.join(testlogs.path, 'dev', 'devicelab', task, 'test.log'),
      );
    });

    test('is its line, as it printed it', () {
      expect(devicelabFlakyLine('Test passed on first attempt.\nflaky: false\n'), 'flaky: false');
      expect(
        devicelabFlakyLine(
          'Total 2 executions: 1 failures and 1 false positive.\nflaky: true\nmore\n',
        ),
        'flaky: true',
      );
      // Whatever the line ends.
      expect(devicelabFlakyLine('one\r\nflaky: true\r\ntwo\r\n'), 'flaky: true');
    });

    test('is the last such line', () {
      expect(devicelabFlakyLine('flaky: true\nflaky: false\n'), 'flaky: false');
      expect(devicelabFlakyLine('flaky: false\nthe task again\nflaky: true'), 'flaky: true');
    });

    test('is none where the runner said none', () {
      expect(devicelabFlakyLine(''), isNull);
      expect(devicelabFlakyLine('Running task\nTimed out\n'), isNull);
      // A line of the task's that only holds the words is not the runner's.
      expect(devicelabFlakyLine('the test is flaky: true story\n'), isNull);
      expect(devicelabFlakyLine('flaky: maybe\n'), isNull);
    });

    test("is none when the log is an earlier run's, or is not there", () {
      final File log = devicelabTestLog(testlogs.path, task);
      expect(readDevicelabFlakyLine(log, since: longAgo), isNull);
      log.createSync(recursive: true);
      log.writeAsStringSync('flaky: true\n');
      final written = DateTime(2026, 12, 24, 8);
      log.setLastModifiedSync(written);
      expect(readDevicelabFlakyLine(log, since: written.add(const Duration(minutes: 10))), isNull);
      expect(
        readDevicelabFlakyLine(log, since: written.subtract(const Duration(minutes: 10))),
        'flaky: true',
      );
    });

    test('is read in a log that is not all UTF-8', () {
      final File log = devicelabTestLog(testlogs.path, task)..createSync(recursive: true);
      log.writeAsBytesSync(<int>[
        ...utf8.encode('a tool said \n'),
        0xff,
        0xfe,
        0x0a,
        ...utf8.encode('flaky: false\n'),
      ]);
      expect(readDevicelabFlakyLine(log, since: longAgo), 'flaky: false');
    });
  });
}
