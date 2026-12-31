// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_devicelab/framework/bazel_tasks.dart';
import 'package:path/path.dart' as path;

import 'common.dart';

/// The tasks the package's BUILD.bazel declares as tests: the names of the
/// lists its devicelab_task rules run over, one list to a facsimile.
Set<String> declaredTasks(String build) {
  final List<String> lines = const LineSplitter().convert(build);
  final names = <String>{};
  var next = 0;
  while (true) {
    final int rule = lines.indexWhere((String line) => line.trim() == 'devicelab_task(', next);
    if (rule < 0) {
      return names;
    }
    final int list = lines.indexWhere((String line) => line.trim() == 'for task in [', rule);
    if (list < 0) {
      return names;
    }
    next = list + 1;
    while (next < lines.length) {
      final RegExpMatch? name = RegExp(r'^\s*"([a-z0-9_]+)",\s*$').firstMatch(lines[next]);
      if (name == null) {
        break;
      }
      names.add(name.group(1)!);
      next += 1;
    }
  }
}

void main() {
  const task = 'gradle_plugin_light_apk_test';
  const noEnvironment = <String, String>{};

  group('handsTaskToBazel', () {
    const bot = <String, String>{'LUCI_CI': 'True'};

    bool hands(
      String name, {
      bool? asked,
      bool plain = true,
      bool isLinux = true,
      Map<String, String> environment = bot,
    }) {
      return handsTaskToBazel(
        name,
        asked: asked,
        plain: plain,
        isLinux: isLinux,
        environment: environment,
      );
    }

    test('hands a task with a test over on a Linux bot', () {
      expect(hands(task), isTrue);
    });

    test('keeps a task without a test', () {
      expect(kBazelTasks, isNot(contains('complex_layout__start_up')));
      expect(hands('complex_layout__start_up'), isFalse);
      expect(hands('complex_layout__start_up', asked: true), isFalse);
    });

    test('keeps a task on another host', () {
      expect(hands(task, isLinux: false), isFalse);
      expect(hands(task, asked: true, isLinux: false), isFalse);
    });

    test('keeps a task off a bot, unless the run says --bazel', () {
      expect(hands(task, environment: noEnvironment), isFalse);
      expect(hands(task, environment: const <String, String>{'LUCI_CI': 'False'}), isFalse);
      expect(hands(task, asked: true, environment: noEnvironment), isTrue);
    });

    test('keeps a task under --no-bazel, on a bot too', () {
      expect(hands(task, asked: false), isFalse);
      expect(hands(task, asked: false, environment: noEnvironment), isFalse);
    });

    test('keeps a task whose run has an option the test cannot honour', () {
      expect(hands(task, plain: false), isFalse);
      expect(hands(task, asked: true, plain: false), isFalse);
    });

    test('keeps a task inside a Bazel test', () {
      const inside = <String, String>{'LUCI_CI': 'True', 'BAZEL_TEST': '1'};
      expect(hands(task, environment: inside), isFalse);
      expect(hands(task, asked: true, environment: inside), isFalse);
    });
  });

  group('isBazelTrial', () {
    test("is a bot's run of a task on trial", () {
      expect(kBazelTasksOnTrial, contains(task));
      expect(isBazelTrial(task, asked: null), isTrue);
    });

    test('is no run that asked for the test, or against it', () {
      expect(isBazelTrial(task, asked: true), isFalse);
      expect(isBazelTrial(task, asked: false), isFalse);
    });

    test('is no run of a task that is not on trial', () {
      expect(kBazelTasksOnTrial, isNot(contains('complex_layout__start_up')));
      expect(isBazelTrial('complex_layout__start_up', asked: null), isFalse);
    });
  });

  group('bazelTaskCommand', () {
    test("names dev/bots' script in the SDK, and the task", () {
      expect(bazelTaskCommand(task, flutterRoot: path.join('a', 'flutter')), <String>[
        path.join('a', 'flutter', 'dev', 'bots', 'devicelab_bazel.dart'),
        '--task',
        task,
      ]);
    });

    test('says when the run is a trial of the test', () {
      expect(bazelTaskCommand(task, flutterRoot: 'flutter', trial: true).skip(1), <String>[
        '--task',
        task,
        '--trial',
      ]);
      expect(bazelTaskCommand(task, flutterRoot: 'flutter'), isNot(contains('--trial')));
    });

    test('hands on what the results file needs, its path made absolute', () {
      expect(
        bazelTaskCommand(
          task,
          flutterRoot: 'flutter',
          resultsPath: 'results.json',
          luciBuilder: 'Linux gradle_plugin_light_apk_test',
          gitBranch: 'master',
        ).skip(3),
        <String>[
          '--results-file',
          path.absolute('results.json'),
          '--luci-builder',
          'Linux gradle_plugin_light_apk_test',
          '--git-branch',
          'master',
        ],
      );
    });
  });

  group('kBazelTasks', () {
    test('names tasks of the package', () {
      for (final String name in kBazelTasks) {
        expect(File(path.join('bin', 'tasks', '$name.dart')).existsSync(), isTrue, reason: name);
      }
    });

    test("names tasks the package's BUILD file declares as tests", () {
      final Set<String> declared = declaredTasks(File('BUILD.bazel').readAsStringSync());
      expect(declared, isNotEmpty);
      expect(declared, containsAll(kBazelTasks));
    });

    test('holds every task that is on trial', () {
      expect(kBazelTasks, containsAll(kBazelTasksOnTrial));
    });
  });

  group("the package's BUILD file", () {
    test('declares tasks of the package as tests, and nothing else', () {
      final Set<String> declared = declaredTasks(File('BUILD.bazel').readAsStringSync());
      expect(declared, isNotEmpty);
      for (final name in declared) {
        expect(File(path.join('bin', 'tasks', '$name.dart')).existsSync(), isTrue, reason: name);
      }
    });
  });

  group('declaredTasks', () {
    test('reads the names of every list, whatever the line ends', () {
      const lines = <String>[
        'load("//build_defs/dart:devicelab_task.bzl", "devicelab_task")',
        '',
        '[',
        '    devicelab_task(',
        '        name = task,',
        '        facsimile = "//packages/flutter_tools:devicelab_android_facsimile",',
        '    )',
        '    for task in [',
        '        "build_aar_module_test",',
        '        "gradle_plugin_light_apk_test",',
        '    ]',
        ']',
        '',
        '[',
        '    devicelab_task(',
        '        name = task,',
        '        facsimile = "//packages/flutter_tools:devicelab_linux_facsimile",',
        '    )',
        '    for task in [',
        '        "run_debug_test_linux",',
        '    ]',
        ']',
        '',
      ];
      const names = <String>{
        'build_aar_module_test',
        'gradle_plugin_light_apk_test',
        'run_debug_test_linux',
      };
      expect(declaredTasks(lines.join('\n')), names);
      expect(declaredTasks(lines.join('\r\n')), names);
    });

    test('finds none in a file without the rule', () {
      expect(declaredTasks('filegroup(name = "sources")\n'), isEmpty);
    });
  });
}
