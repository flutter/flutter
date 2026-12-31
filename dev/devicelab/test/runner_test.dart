// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_devicelab/framework/runner.dart';
import 'package:flutter_devicelab/framework/task_result.dart';
import 'package:path/path.dart' as path;
import 'package:vm_service/vm_service.dart';

import 'common.dart';

void main() {
  final isolateParams = <String, String>{'runFlutterConfig': 'false', 'timeoutInMinutes': '1'};
  late List<String> printLog;
  void print(String s) => printLog.add(s);

  group('run.dart script', () {
    test('Reruns - Test passes the first time.', () async {
      printLog = <String>[];
      await runTasks(
        <String>['smoke_test_success'],
        isolateParams: isolateParams,
        print: print,
        logs: printLog,
      );
      expect(printLog.length, 2);
      expect(printLog[0], 'Test passed on first attempt.');
      expect(printLog[1], 'flaky: false');
    });

    test('Reruns - Test fails all reruns.', () async {
      printLog = <String>[];
      await runTasks(
        <String>['smoke_test_failure'],
        isolateParams: isolateParams,
        print: print,
        logs: printLog,
      );
      expect(printLog.length, 2);
      expect(printLog[0], 'Consistently failed across all 3 executions.');
      expect(printLog[1], 'flaky: false');
    });

    group('with a task result file', () {
      late Directory directory;
      late File file;

      setUp(() {
        directory = Directory.systemTemp.createTempSync('devicelab_runner_test.');
        file = File(path.join(directory.path, 'task_result.json'));
      });

      tearDown(() {
        directory.deleteSync(recursive: true);
      });

      TaskResult written() {
        return TaskResult.fromJson(json.decode(file.readAsStringSync()) as Map<String, dynamic>);
      }

      test('writes the result of a task that succeeds.', () async {
        printLog = <String>[];
        await runTasks(
          <String>['smoke_test_success'],
          isolateParams: isolateParams,
          print: print,
          logs: printLog,
          taskResultPath: file.path,
        );
        expect(printLog, <String>['Test passed on first attempt.', 'flaky: false']);
        expect(written().succeeded, isTrue);
      });

      test('writes the result of a task that fails every time: the last one.', () async {
        printLog = <String>[];
        // What an earlier attempt left is not what stands at the end.
        file.writeAsStringSync('an earlier attempt');
        await runTasks(
          <String>['smoke_test_failure'],
          isolateParams: isolateParams,
          print: print,
          logs: printLog,
          taskResultPath: file.path,
        );
        expect(printLog, <String>['Consistently failed across all 3 executions.', 'flaky: false']);
        final TaskResult result = written();
        expect(result.failed, isTrue);
        expect(result.message, 'Failed');
      });

      test('writes none without the path.', () async {
        printLog = <String>[];
        await runTasks(
          <String>['smoke_test_success'],
          isolateParams: isolateParams,
          print: print,
          logs: printLog,
        );
        expect(directory.listSync(), isEmpty);
      });
    });

    test('Ensures task results are received before task process shuts down.', () async {
      // Regression test for https://github.com/flutter/flutter/issues/155475
      //
      // Runs multiple concurrent instances of a short-lived task in an effort to
      // trigger the race between the VM service processing the response from
      // ext.cocoonRunTask and the VM shutting down, which will throw a RPCError
      // with a "Service connection disposed" message.
      //
      // Obviously this isn't foolproof, but this test becoming flaky or failing
      // consistently should signal that we're encountering a shutdown race
      // somewhere.
      const runs = 30;
      try {
        await Future.wait(<Future<void>>[
          for (int i = 0; i < runs; ++i)
            runTasks(<String>['smoke_test_success'], isolateParams: isolateParams),
        ], eagerError: true);
      } on RPCError catch (e) {
        fail('Unexpected RPCError: $e');
      }
    }, timeout: const Timeout.factor(2));
  });
}
