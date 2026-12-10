// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:http/http.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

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

    test(
      '/live toolbar updates URL fragment and file edit hot-reloads in-place in Chrome',
      () async {
        final File previewFile = tempDir.childDirectory('lib').childFile('preview.dart');
        previewFile.writeAsStringSync('''
import 'package:flutter/widgets.dart';
import 'package:flutter/widget_previews.dart';

@Preview(name: 'LiveReloadPreview')
Widget liveReloadPreview() => const Text('BeforeLiveReload');
''');

        Uri? startedUri;
        await runWidgetPreviewMachineMode(
          expectedEvents: <ExpectedEvent>[
            launchEvents.first,
            (
              event: 'widget_preview.started',
              validator: (Map<String, Object?> params) async {
                if (params case {'url': final String rawUrl}) {
                  startedUri = Uri.parse(rawUrl);
                  return true;
                }
                return false;
              },
            ),
          ],
        );
        final Uri baseUri = startedUri!;

        Future<void> waitFor(Future<bool> Function() predicate) async {
          while (!await predicate()) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
        }

        // Wait until the headless scaffold finishes connecting to DTD.
        await waitFor(() async {
          final Response statusRes = await get(baseUri.resolve('__api/status'));
          if (statusRes.statusCode == HttpStatus.ok) {
            if (jsonDecode(statusRes.body) case {'scaffoldConnected': true}) {
              return true;
            }
          }
          return false;
        });

        // Launch a second headless Chrome tab on /live using ChromiumLauncher
        // to verify live toolbar interaction and in-place hot reload end-to-end.
        final chromeLogger = BufferLogger.test();
        final chromeLauncher = ChromiumLauncher(
          browserFinder: findChromeExecutable,
          fileSystem: fileSystem,
          logger: chromeLogger,
          operatingSystemUtils: OperatingSystemUtils(
            fileSystem: fileSystem,
            logger: chromeLogger,
            platform: platform,
            processManager: processManager,
          ),
          platform: platform,
          processManager: processManager,
        );
        final Chromium chrome = await chromeLauncher.launch(
          baseUri.resolve('live').toString(),
          headless: true,
        );
        WipConnection? wip;
        addTearDown(() async {
          await wip?.close();
          await chrome.close();
        });

        final ChromeTab? tab = await chrome.chromeConnection.getTab(
          (ChromeTab t) => t.url.contains('/live'),
        );
        expect(tab, isNotNull, reason: 'No /live tab appeared in headless Chrome.');
        wip = await tab!.connect();
        await wip.runtime.enable();
        wip.runtime.onConsoleAPICalled.listen((ConsoleAPIEvent event) {
          final String text = event.args
              .map((RemoteObject a) => '${a.value ?? a.description}')
              .join(' ');
          printOnFailure('CHROME CONSOLE [${event.type}]: $text');
        });
        wip.runtime.onExceptionThrown.listen((ExceptionThrownEvent event) {
          final String text = event.exceptionDetails.text;
          final String? desc = event.exceptionDetails.exception?.description;
          printOnFailure('CHROME EXCEPTION: $text ${desc ?? ''}');
        });

        Future<Object?> evalJs(String expression) async {
          final RemoteObject result = await wip!.runtime.evaluate(expression);
          return result.value;
        }

        // Wait for Flutter Web + DDC embedder to finish loading on /live.
        await waitFor(() async {
          return (await evalJs(
                'typeof window.dartDevEmbedder?.hotReload === "function" && '
                'typeof window.__wpLiveRevision === "number" && '
                'document.querySelector("flutter-view") !== null',
              )) ==
              true;
        });

        // Enable Flutter Web semantics and wait for the /live toolbar's 375px
        // preset button and initial preview text to render.
        const findPresetButtonJs =
            r'''Array.from(document.querySelectorAll('flt-semantics[role="button"]'))'''
            ".find(b => (b.textContent || b.getAttribute('aria-label') || '').trim() === '375px')";
        await waitFor(() async {
          await evalJs('document.querySelector("flt-semantics-placeholder")?.click()');
          return (await evalJs('''
Boolean($findPresetButtonJs) &&
Array.from(document.querySelectorAll('flt-semantics')).some(
  el => (el.textContent || el.getAttribute('aria-label') || '').includes('BeforeLiveReload'),
)''')) ==
              true;
        });

        final initialGen = (await evalJs('window.dartDevEmbedder.hotReloadGeneration'))! as int;
        await evalJs('window.__wpInPlaceCheck = "alive"');

        // Click the 375px toolbar preset and verify replaceEmbedUrl updates
        // window.location.hash in-place without reloading the page.
        final Object? clickedPreset = await evalJs('''
(() => {
  const button = $findPresetButtonJs;
  if (!button) {
    return false;
  }
  button.click();
  return true;
})()''');
        expect(clickedPreset, isTrue, reason: 'Failed to click 375px preset in /live toolbar.');

        await waitFor(() async {
          final Object? hash = await evalJs('window.location.hash');
          return hash is String && hash.contains('width=375');
        });

        // Edit the preview widget and verify the file watcher hot-reloads /live
        // in-place while preserving both the page instance and #width=375.
        writeFile(previewFile.path, '''
import 'package:flutter/widgets.dart';
import 'package:flutter/widget_previews.dart';

@Preview(name: 'LiveReloadPreview')
Widget liveReloadPreview() => const Text('AfterLiveReload');
''', writeFutureModifiedDate: true);

        await waitFor(() async {
          final Object? gen = await evalJs('window.dartDevEmbedder.hotReloadGeneration');
          if (gen is! int || gen <= initialGen) {
            return false;
          }
          return (await evalJs(r'''
Array.from(document.querySelectorAll('flt-semantics')).some(
  el => (el.textContent || el.getAttribute('aria-label') || '').includes('AfterLiveReload'),
)''')) ==
              true;
        });
        expect(
          await evalJs('window.__wpInPlaceCheck'),
          'alive',
          reason: '/live performed a full page reload instead of an in-place hot reload.',
        );
        expect(
          await evalJs('window.location.hash'),
          contains('width=375'),
          reason: 'In-place hot reload lost toolbar URL fragment state.',
        );
      },
    );
  });
}
