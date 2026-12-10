// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:http/http.dart';

import '../src/common.dart';
import 'test_data/basic_project.dart';
import 'test_utils.dart';

typedef ExpectedEvent = ({String event, FutureOr<bool> Function(Map<String, Object?>)? validator});

final launchEvents = <ExpectedEvent>[
  (
    event: 'widget_preview.initializing',
    validator: (Map<String, Object?> params) {
      return params.containsKey('pid');
    },
  ),
  (
    event: 'widget_preview.started',
    validator: (Map<String, Object?> params) async {
      if (params case {'url': final String uri}) {
        try {
          final Response response = await get(Uri.parse(uri));
          return response.statusCode == HttpStatus.ok;
          // ignore: avoid_catches_without_on_clauses
        } catch (e) {
          printOnFailure('Failed to access widget previewer: $e');
        }
      }
      return false;
    },
  ),
];

void main() {
  late Directory tempDir;
  Process? process;
  final project = BasicProject();

  setUp(() async {
    tempDir = createResolvedTempDirectorySync('widget_preview_test.');
    await project.setUpIn(tempDir);
  });

  tearDown(() async {
    process?.kill();
    process = null;
    tryToDelete(tempDir);
  });

  Future<void> runWidgetPreviewMachineMode({
    required List<ExpectedEvent> expectedEvents,
    bool useWebServer = false,
  }) async {
    expect(expectedEvents, isNotEmpty);
    process = await processManager.start(<String>[
      flutterBin,
      'widget-preview',
      'start',
      '--machine',
      '--${WidgetPreviewStartCommand.kHeadless}',
      if (useWebServer) '--${WidgetPreviewStartCommand.kWebServer}',
    ], workingDirectory: tempDir.path);

    final completer = Completer<void>();
    var nextExpectationIndex = 0;
    process!.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
      String message,
    ) async {
      printOnFailure('STDOUT: $message');
      if (completer.isCompleted) {
        return;
      }
      try {
        final Object? event = json.decode(message);
        if (event case [final Map<String, Object?> eventObject]) {
          final ExpectedEvent expectation = expectedEvents[nextExpectationIndex];
          if (expectation.event == eventObject['event']) {
            expect(
              await expectation.validator?.call(eventObject['params']! as Map<String, Object?>),
              true,
              reason: 'Validator[$nextExpectationIndex] failed.',
            );
            ++nextExpectationIndex;
          }
        }
        if (nextExpectationIndex == expectedEvents.length) {
          completer.complete();
        }
      } on FormatException {
        // Do nothing.
      }
    });

    process!.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((String msg) {
      printOnFailure('STDERR: $msg');
    });

    unawaited(
      process!.exitCode.then((int exitCode) {
        if (completer.isCompleted) {
          return;
        }
        completer.completeError(
          TestFailure('The widget previewer exited unexpectedly (exit code: $exitCode)'),
        );
      }),
    );
    await completer.future;
  }

  group('flutter widget-preview start --machine', () {
    test('launches in browser', () async {
      await runWidgetPreviewMachineMode(expectedEvents: launchEvents);
    });

    test('launches web server', () async {
      await runWidgetPreviewMachineMode(expectedEvents: launchEvents, useWebServer: true);
    });
  });

  group('flutter widget-preview list and snapshot --machine', () {
    test('lists and captures snapshot end-to-end with headless Chrome', () async {
      tempDir.childDirectory('lib').childFile('preview.dart').writeAsStringSync('''
import 'package:flutter/widgets.dart';
import 'package:flutter/widget_previews.dart';

@Preview(name: 'MachineTestPreview')
Widget machineTestPreview() => const Text('Hello');
''');

      final ProcessResult listResult = await processManager.run(<String>[
        flutterBin,
        '--suppress-analytics',
        '--no-version-check',
        ...getLocalEngineArguments(),
        'widget-preview',
        'list',
        '--machine',
      ], workingDirectory: tempDir.path);
      expect(
        listResult.exitCode,
        0,
        reason: 'STDOUT: ${listResult.stdout}\nSTDERR: ${listResult.stderr}',
      );
      final Object? listDecoded = jsonDecode(listResult.stdout as String);
      expect(
        listDecoded,
        isA<Map<String, Object?>>().having(
          (Map<String, Object?> m) => m['previews'],
          'previews',
          contains(
            isA<Map<String, Object?>>().having(
              (Map<String, Object?> p) => p['functionName'],
              'functionName',
              'machineTestPreview',
            ),
          ),
        ),
      );

      final ProcessResult snapshotResult = await processManager.run(<String>[
        flutterBin,
        '--suppress-analytics',
        '--no-version-check',
        ...getLocalEngineArguments(),
        'widget-preview',
        'snapshot',
        '--no-daemon',
        '--machine',
        'MachineTestPreview',
      ], workingDirectory: tempDir.path);
      expect(
        snapshotResult.exitCode,
        0,
        reason: 'STDOUT: ${snapshotResult.stdout}\nSTDERR: ${snapshotResult.stderr}',
      );
      final Object? snapshotDecoded = jsonDecode(snapshotResult.stdout as String);
      expect(
        snapshotDecoded,
        isA<Map<String, Object?>>()
            .having((Map<String, Object?> m) => m['hasErrors'], 'hasErrors', isFalse)
            .having((Map<String, Object?> m) => m['imageBase64'], 'imageBase64', isNotEmpty),
      );
    });
  });
}
