// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io;

import 'package:dtd/dtd.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/executable.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/commands/daemon.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/dart/analysis.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/widget_preview/dtd_services.dart';
import 'package:flutter_tools/src/widget_preview/dtd_types.dart';
import 'package:flutter_tools/src/widget_preview/preview_daemon.dart';
import 'package:flutter_tools/src/widget_preview/preview_git_exclude.dart';
import 'package:flutter_tools/src/widget_preview/preview_session_client.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:process/process.dart';
import 'package:test/fake.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart'
    show FakeCommand, FakeProcess, FakeProcessManager, hasNoRemainingExpectations;
import '../../../src/fakes.dart' hide FakeProcess;
import '../../../src/test_flutter_command_runner.dart';
import 'utils/fake_cli_dtd.dart';

const _kFailedRecompileMessage = 'Failed to recompile application.';
const _kProjectRootPath = '/project';
// POSIX EACCES (Permission denied).
const _kPosixEacces = 13;
// POSIX EEXIST (File exists).
const _kPosixEexist = 17;

String _encodeDtdListMachineJson(List<String> wsUris) => jsonEncode(<Map<String, Object?>>[
  for (final String wsUri in wsUris) <String, Object?>{'wsUri': wsUri},
]);

void main() {
  group('$WidgetPreviewSessionClient, $WidgetPreviewListCommand, '
      '$WidgetPreviewSnapshotCommand, and $WidgetPreviewStopCommand', () {
    const kDtdWsUri1 = 'ws://127.0.0.1:54321/secret1';
    const kDtdWsUri2 = 'ws://127.0.0.1:54322/secret2';
    const kPreviewServiceUuid = 'widget-preview-111';
    const kScaffoldServiceUuid = 'PreviewScaffold-111';
    const kScaffoldStreamUuid = 'WidgetPreviewScaffold-111';
    const kPreviewId = 'package:my_app/card.dart::cardPreview';
    // 8-byte PNG file signature used as synthetic image payload in unit tests.
    const kFakePngBytes = <int>[137, 80, 78, 71, 13, 10, 26, 10];
    final String kFakePngBase64 = base64.encode(kFakePngBytes);
    final testArtifacts = Artifacts.test();
    final String dartBinary = testArtifacts.getArtifactPath(Artifact.engineDartBinary);

    late MemoryFileSystem fs;
    late BufferLogger bufferLogger;
    late FakeStdio fakeStdio;
    late Logger machineLogger;
    late Directory projectDir;

    setUp(() {
      fs = MemoryFileSystem.test();
      bufferLogger = BufferLogger.test();
      fakeStdio = FakeStdio();
      machineLogger =
          LoggerFactory(
            outputPreferences: OutputPreferences.test(),
            stdio: fakeStdio,
            terminal: Terminal.test(),
          ).createLogger(
            daemon: false,
            machine: true,
            prefixedErrors: false,
            verbose: false,
            widgetPreviews: false,
            windows: false,
          );
      projectDir = fs.directory(_kProjectRootPath)..createSync(recursive: true);
      fs.currentDirectory = projectDir;
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: ^3.7.0
''');
    });

    PreviewServiceInfo createServiceInfo({
      String dtdUri = kDtdWsUri1,
      String previewService = kPreviewServiceUuid,
      String projectRoot = _kProjectRootPath,
      bool scaffoldConnected = true,
      String scaffoldService = kScaffoldServiceUuid,
      String scaffoldStream = kScaffoldStreamUuid,
      String? webPreviewUri = 'http://localhost:8080',
    }) => PreviewServiceInfo(
      dtdUri: dtdUri,
      previewService: previewService,
      projectRoot: projectRoot,
      scaffoldConnected: scaffoldConnected,
      scaffoldService: scaffoldService,
      scaffoldStream: scaffoldStream,
      webPreviewUri: webPreviewUri,
    );

    PreviewEntry createSampleEntry({
      String id = kPreviewId,
      String? name = 'Mobile Light',
      bool hasError = false,
      String? errorMessage,
    }) => PreviewEntry(
      brightness: 'light',
      column: 4,
      errorMessage: errorMessage,
      functionName: 'cardPreview',
      group: 'Cards',
      hasError: hasError,
      height: 220.0,
      id: id,
      libraryUri: 'package:my_app/card.dart',
      line: 12,
      name: name,
      packageName: 'my_app',
      scriptUri: 'file:///project/lib/card.dart',
      width: 375.0,
    );

    FakeCliDartToolingDaemon createSingleServiceDtd({
      StateError? callStateError,
      RpcException? captureError,
      CapturePreviewResponse? captureResponse,
      Exception? closeError,
      PreviewServiceInfo? info,
      PreviewListResponse? listPreviewsResponse,
      Future<void> Function()? onShutdown,
      RpcException? shutdownError,
    }) => FakeCliDartToolingDaemon(
      serviceNames: <String>[kPreviewServiceUuid],
      serviceInfos: <String, PreviewServiceInfo>{kPreviewServiceUuid: info ?? createServiceInfo()},
      callStateError: callStateError,
      captureError: captureError,
      captureResponse: captureResponse,
      closeError: closeError,
      listPreviewsResponse: listPreviewsResponse,
      onShutdown: onShutdown,
      shutdownError: shutdownError,
    );

    WidgetPreviewSessionClient createClient({
      Future<AnalysisServer> Function()? analysisServerFactory,
      BotDetector? botDetector,
      DtdConnector? dtdConnector,
      DtdLauncher? dtdLauncher,
      FileSystem? fileSystem,
      String flutterRoot = '/flutter',
      Logger? logger,
      bool machine = false,
      Platform? platform,
      ProcessManager? processManager,
      ShutdownHooks? shutdownHooks,
      SystemClock? systemClock,
    }) {
      final FileSystem activeFs = fileSystem ?? fs;
      return WidgetPreviewSessionClient(
        analysisServerFactory: analysisServerFactory,
        dtdConnector: dtdConnector ?? DartToolingDaemon.connect,
        dtdLauncher: dtdLauncher,
        toolContext: FakeToolContext(
          artifacts: testArtifacts,
          botDetector: botDetector,
          cache: FakeCache(fileSystem: activeFs, flutterRoot: flutterRoot),
          fs: activeFs,
          logger: logger ?? (machine ? machineLogger : bufferLogger),
          platform: platform ?? FakePlatform(),
          processManager: processManager ?? FakeProcessManager.empty(),
          shutdownHooks: shutdownHooks ?? ShutdownHooks(),
          signals: FakeSignals(),
          stdio: fakeStdio,
          systemClock: systemClock,
        ),
      );
    }

    List<int> encodeHeadlessEvents({
      String dtdUri = kDtdWsUri1,
      bool includeServices = true,
      int? initPid,
      String projectRoot = _kProjectRootPath,
    }) {
      final events = <Map<String, Object?>>[
        if (initPid != null)
          <String, Object?>{
            'event': 'widget_preview.initializing',
            'params': <String, Object?>{'pid': initPid},
          },
        <String, Object?>{
          'event': 'widget_preview.started',
          'params': <String, Object?>{
            'url': 'http://localhost:54321',
            'dtdUri': dtdUri,
            if (includeServices) ...<String, Object?>{
              'previewService': kPreviewServiceUuid,
              'scaffoldService': kScaffoldServiceUuid,
              'projectRoot': projectRoot,
            },
          },
        },
      ];
      return utf8.encode('${jsonEncode(events)}\n');
    }

    FakeCommand dtdListCommand({int exitCode = 1, List<String> wsUris = const <String>[]}) =>
        FakeCommand(
          command: <String>[dartBinary, 'tooling-daemon', '--list', '--machine'],
          exitCode: exitCode,
          stdout: exitCode == 0 ? _encodeDtdListMachineJson(wsUris) : '',
        );

    List<FakeCommand> headlessSpawnCommands({
      required FakeProcess process,
      Completer<void>? completer,
      List<String> extraStartArgs = const <String>[],
      String flutterBinary = '/flutter/bin/flutter',
      List<String> globalFlutterArgs = const <String>[],
      String workingDirectory = _kProjectRootPath,
    }) => <FakeCommand>[
      FakeCommand(
        command: <String>[
          flutterBinary,
          '--no-version-check',
          ...globalFlutterArgs,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
          ...extraStartArgs,
        ],
        completer: completer,
        workingDirectory: workingDirectory,
        process: process,
      ),
    ];

    FakeCommand warmDaemonSpawnCommand({
      required void Function(List<String> command) onRun,
      List<String> globalFlutterArgs = const <String>[],
    }) => FakeCommand(
      command: <String>[
        '/flutter/bin/flutter',
        '--no-version-check',
        ...globalFlutterArgs,
        'widget-preview',
        'start',
        '--headless',
        '--idle-timeout=900',
      ],
      processStartMode: io.ProcessStartMode.detached,
      workingDirectory: _kProjectRootPath,
      onRun: onRun,
    );

    File sessionFileForProject() =>
        projectDir.childDirectory('.widget_preview').childFile(WidgetPreviewSessionInfo.kFileName);

    void writeSampleSession({String dtdUri = kDtdWsUri1, int pid = 5555}) {
      writeWidgetPreviewSessionFile(
        sessionFileForProject(),
        WidgetPreviewSessionInfo(
          dtdUri: dtdUri,
          pid: pid,
          previewService: kPreviewServiceUuid,
          projectRoot: _kProjectRootPath,
          scaffoldService: kScaffoldServiceUuid,
        ),
      );
    }

    Future<int> runSubcommand({
      required List<String> args,
      required WidgetPreviewSessionClient client,
      required String subcommandName,
      BotDetector? botDetector,
      FileSystem? fileSystem,
      List<String> globalArgs = const <String>[],
      Logger? loggerOverride,
      bool machine = false,
      Platform? platform,
    }) async {
      final FileSystem activeFs = fileSystem ?? fs;
      final Logger activeLogger = loggerOverride ?? (machine ? machineLogger : bufferLogger);
      final toolContext = FakeToolContext(
        artifacts: testArtifacts,
        botDetector: botDetector,
        fs: activeFs,
        logger: activeLogger,
        platform: platform ?? FakePlatform(),
        processManager: FakeProcessManager.empty(),
        shutdownHooks: ShutdownHooks(),
        signals: FakeSignals(),
        stdio: fakeStdio,
      );

      final FlutterCommand subcommand = switch (subcommandName) {
        WidgetPreviewSnapshotCommand.kSnapshot => WidgetPreviewSnapshotCommand(
          toolContext: toolContext,
          sessionClientOverride: client,
        ),
        WidgetPreviewStopCommand.kStop => WidgetPreviewStopCommand(
          toolContext: toolContext,
          sessionClientOverride: client,
        ),
        'clean' => WidgetPreviewCleanCommand(
          toolContext: toolContext,
          sessionClientOverride: client,
        ),
        WidgetPreviewListCommand.kList => WidgetPreviewListCommand(
          toolContext: toolContext,
          sessionClientOverride: client,
        ),
        _ => fail('Unsupported subcommand $subcommandName'),
      };
      final runner = TestFlutterCommandRunner(toolContext: toolContext)..addCommand(subcommand);
      try {
        await runner.run(<String>[...globalArgs, subcommand.name, ...args]);
        return 0;
      } on ProcessExit catch (error) {
        return error.exitCode;
      }
    }

    ({List<int> killedPids, _PidTrackingFakeProcessManager processManager}) createPidTrackingPm({
      List<FakeCommand> commands = const <FakeCommand>[],
      bool killResult = true,
    }) {
      final killedPids = <int>[];
      final pm = _PidTrackingFakeProcessManager(
        commands: commands,
        onKillPid: (int pid, io.ProcessSignal _) {
          killedPids.add(pid);
          return killResult;
        },
      );
      return (killedPids: killedPids, processManager: pm);
    }

    Future<
      ({
        _FakeAnalysisServer analysisServer,
        FakeCliDartToolingDaemon dtd,
        _FakeDtdLauncher dtdLauncher,
        int exitCode,
        FakeProcessManager processManager,
      })
    >
    runColdList({
      List<String> args = const <String>['--machine'],
      StateError? callStateError,
      Exception? lspPreviewsError,
      FlutterWidgetPreviews? lspPreviewsResponse,
    }) async {
      final analysisServer = _FakeAnalysisServer();
      final dtdLauncher = _FakeDtdLauncher(Uri.parse(kDtdWsUri1));
      final dtd = FakeCliDartToolingDaemon(
        callStateError: callStateError,
        includeRequiredLspMethods: true,
        lspPreviewsError: lspPreviewsError,
        lspPreviewsResponse: lspPreviewsResponse,
        serviceInfos: const <String, PreviewServiceInfo>{},
        serviceNames: const <String>[],
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[dtdListCommand()]);
      final int exitCode = await runSubcommand(
        args: args,
        client: createClient(
          analysisServerFactory: () async => analysisServer,
          dtdConnector: (_) async => dtd,
          dtdLauncher: dtdLauncher,
          machine: true,
          processManager: processManager,
        ),
        machine: true,
        subcommandName: WidgetPreviewListCommand.kList,
      );
      return (
        analysisServer: analysisServer,
        dtd: dtd,
        dtdLauncher: dtdLauncher,
        exitCode: exitCode,
        processManager: processManager,
      );
    }

    test('connects via explicit --dtd-url, matches projectRoot or single-service fallback, and closes DTD', () async {
      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        info: createServiceInfo(projectRoot: '/other/project'),
        listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
      );
      final connectedUris = <Uri>[];
      final WidgetPreviewSessionClient client = createClient(
        machine: true,
        dtdConnector: (Uri uri) async {
          connectedUris.add(uri);
          return fakeDtd;
        },
      );

      final int exitCode = await runSubcommand(
        args: <String>['--dtd-url=$kDtdWsUri1', '--machine'],
        client: client,
        machine: true,
        subcommandName: WidgetPreviewListCommand.kList,
      );

      expect(exitCode, 0);
      expect(connectedUris, <Uri>[Uri.parse(kDtdWsUri1)]);
      expect(fakeDtd.closed, isTrue);
      expect(
        fakeDtd.calls,
        contains(
          equals(<String, Object?>{
            'service': kPreviewServiceUuid,
            'method': WidgetPreviewDtdServices.kListPreviews,
            'params': <String, Object?>{'sync': true},
          }),
        ),
      );
      final decoded = jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(PreviewListResponse.fromJson(decoded).previews.single.id, kPreviewId);
    });

    test(
      'auto-discovers active DTD via dart tooling-daemon --list --machine matching projectRoot',
      () async {
        final otherDtd = FakeCliDartToolingDaemon(
          serviceNames: <String>['widget-preview-other'],
          serviceInfos: <String, PreviewServiceInfo>{
            'widget-preview-other': createServiceInfo(
              previewService: 'widget-preview-other',
              projectRoot: '/unrelated/project',
            ),
          },
        );
        final FakeCliDartToolingDaemon matchingDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
          listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
        );
        final processManager = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1, kDtdWsUri2]),
        ]);
        final WidgetPreviewSessionClient client = createClient(
          processManager: processManager,
          dtdConnector: (Uri uri) async => switch (uri.toString()) {
            kDtdWsUri1 => otherDtd,
            kDtdWsUri2 => matchingDtd,
            _ => fail('Unexpected DTD URI: $uri'),
          },
        );

        final int exitCode = await runSubcommand(
          args: <String>['--no-sync', '--file=lib/card.dart'],
          client: client,
          subcommandName: WidgetPreviewListCommand.kList,
        );

        expect(exitCode, 0);
        expect(processManager, hasNoRemainingExpectations);
        expect(otherDtd.closed, isTrue);
        expect(matchingDtd.closed, isTrue);
        expect(
          matchingDtd.calls,
          contains(
            equals(<String, Object?>{
              'service': kPreviewServiceUuid,
              'method': WidgetPreviewDtdServices.kListPreviews,
              'params': <String, Object?>{
                'sync': false,
                'fileUri': 'file:///project/lib/card.dart',
              },
            }),
          ),
        );
        expect(bufferLogger.statusText, contains('Found 1 widget preview(s):'));
        expect(bufferLogger.statusText, contains(kPreviewId));
        expect(bufferLogger.statusText, contains('"Mobile Light"'));
      },
    );

    test('falls back to one-shot headless widget-preview start --headless --machine and terminates child process in finally', () async {
      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        listPreviewsResponse: const PreviewListResponse(previews: <PreviewEntry>[]),
      );
      final processCompleter = Completer<void>();
      final fakeHeadlessProcess = FakeProcess(
        completer: processCompleter,
        stdout: encodeHeadlessEvents(initPid: 4321),
      );
      final processManager = FakeProcessManager.list(
        headlessSpawnCommands(process: fakeHeadlessProcess),
      );
      final shutdownHooks = ShutdownHooks();
      final WidgetPreviewSessionClient client = createClient(
        processManager: processManager,
        shutdownHooks: shutdownHooks,
        dtdConnector: (Uri uri) async {
          expect(uri.toString(), kDtdWsUri1);
          return fakeDtd;
        },
      );

      final int exitCode = await runSubcommand(
        args: const <String>['--no-daemon', '--no-image', kPreviewId],
        client: client,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );

      expect(exitCode, 0);
      expect(processManager, hasNoRemainingExpectations);
      expect(fakeHeadlessProcess.signals, <io.ProcessSignal>[io.ProcessSignal.sigterm]);
      expect(processCompleter.isCompleted, isTrue);
      expect(fakeDtd.closed, isTrue);
      expect(bufferLogger.statusText, contains('Captured preview default'));

      await shutdownHooks.runShutdownHooks(bufferLogger);
      expect(fakeHeadlessProcess.signals, <io.ProcessSignal>[io.ProcessSignal.sigterm]);
    });

    test('cold list runs analysis server directly without Chrome, filters by fileUri, emits only machine JSON, and disposes resources', () async {
      final File cardFile = projectDir.childDirectory('lib').childFile('card.dart')
        ..createSync(recursive: true);
      final File otherFile = projectDir.childDirectory('lib').childFile('other.dart')
        ..createSync(recursive: true);
      final (
        :_FakeAnalysisServer analysisServer,
        :FakeCliDartToolingDaemon dtd,
        :_FakeDtdLauncher dtdLauncher,
        :int exitCode,
        :FakeProcessManager processManager,
      ) = await runColdList(
        args: const <String>['--machine', '--file=lib/card.dart'],
        lspPreviewsResponse: FlutterWidgetPreviews(
          namespaces: const <String, String>{},
          previews: <FlutterWidgetPreviewDetails>[
            FlutterWidgetPreviewDetails(
              dependencyHasErrors: false,
              functionName: 'cardPreview',
              hasError: false,
              isBuilder: false,
              isMultiPreview: false,
              libraryUri: Uri.parse('package:my_app/card.dart'),
              packageName: 'my_app',
              position: const Position(character: 1, line: 5),
              previewAnnotation: 'const Preview(name: "Card")',
              scriptUri: cardFile.uri,
            ),
            FlutterWidgetPreviewDetails(
              dependencyHasErrors: false,
              functionName: 'otherPreview',
              hasError: false,
              isBuilder: false,
              isMultiPreview: false,
              libraryUri: Uri.parse('package:my_app/other.dart'),
              packageName: 'my_app',
              position: const Position(character: 1, line: 8),
              previewAnnotation: 'const Preview(name: "Other")',
              scriptUri: otherFile.uri,
            ),
          ],
          scriptUris: <Uri>[cardFile.uri, otherFile.uri],
        ),
      );

      expect(exitCode, 0);
      expect(processManager, hasNoRemainingExpectations);
      expect(dtd.registeredMethods, isEmpty);
      expect(analysisServer.disposed, isTrue);
      expect(dtdLauncher.disposed, isTrue);
      expect(dtd.closed, isTrue);
      expect(fakeStdio.writtenToStdout, hasLength(1));
      final decoded = jsonDecode(fakeStdio.writtenToStdout.single) as Map<String, Object?>;
      expect(decoded['type'], PreviewListResponse.kTypeName);
      final previews = decoded['previews']! as List<Object?>;
      expect(previews, hasLength(1));
      expect((previews.single! as Map<String, Object?>)['scriptUri'], cardFile.uri.toString());
    });

    test('cold list disposes DTD even when analysisServer.dispose throws', () async {
      final analysisServer = _FakeAnalysisServer(disposeError: Exception('dispose failed'));
      final dtdLauncher = _FakeDtdLauncher(Uri.parse(kDtdWsUri1));
      final dtd = FakeCliDartToolingDaemon(
        includeRequiredLspMethods: true,
        serviceInfos: const <String, PreviewServiceInfo>{},
        serviceNames: const <String>[],
      );
      await expectLater(
        runSubcommand(
          args: const <String>['--machine'],
          client: createClient(
            analysisServerFactory: () async => analysisServer,
            dtdConnector: (_) async => dtd,
            dtdLauncher: dtdLauncher,
            machine: true,
            processManager: FakeProcessManager.list(<FakeCommand>[dtdListCommand()]),
          ),
          machine: true,
          subcommandName: WidgetPreviewListCommand.kList,
        ),
        throwsA(isA<Exception>()),
      );
      expect(analysisServer.disposed, isTrue);
      expect(dtdLauncher.disposed, isTrue);
      expect(dtd.closed, isTrue);
    });

    test('cold list maps closed-peer StateError to machine JSON error and disposes', () async {
      final (
        :_FakeAnalysisServer analysisServer,
        :FakeCliDartToolingDaemon dtd,
        :_FakeDtdLauncher dtdLauncher,
        :int exitCode,
        processManager: _,
      ) = await runColdList(
        callStateError: StateError('The client is closed.'),
      );

      expect(exitCode, 1);
      expect(
        jsonDecode(fakeStdio.writtenToStdout.single),
        containsPair('error', contains('DTD connection closed while querying widget previews')),
      );
      expect(analysisServer.disposed, isTrue);
      expect(dtdLauncher.disposed, isTrue);
      expect(dtd.closed, isTrue);
    });

    test('cold list maps LSP TimeoutException to machine JSON error and disposes', () async {
      final (
        :_FakeAnalysisServer analysisServer,
        :FakeCliDartToolingDaemon dtd,
        :_FakeDtdLauncher dtdLauncher,
        :int exitCode,
        processManager: _,
      ) = await runColdList(
        lspPreviewsError: TimeoutException('LSP timed out'),
      );

      expect(exitCode, 1);
      expect(
        jsonDecode(fakeStdio.writtenToStdout.single),
        containsPair('error', contains('Timed out waiting for the analysis server')),
      );
      expect(analysisServer.disposed, isTrue);
      expect(dtdLauncher.disposed, isTrue);
      expect(dtd.closed, isTrue);
    });

    test('reports captured error details and preserves exitCode when ephemeral headless child exits prematurely', () async {
      final String errorEventLine = jsonEncode(<Map<String, Object?>>[
        <String, Object?>{
          'event': 'widget_preview.initializing',
          'params': <String, Object?>{'pid': 4321},
        },
        <String, Object?>{
          'event': 'widget_preview.logMessage',
          'params': <String, Object?>{
            'level': 'error',
            'message': 'Failed to locate Chrome binary.',
          },
        },
      ]);
      final fakeHeadlessProcess = FakeProcess(
        exitCode: 2,
        stdout: utf8.encode('$errorEventLine\n'),
        stderr: utf8.encode('Fatal browser launch error.\n'),
      );
      final killedPids = <int>[];
      final processManager = _PidTrackingFakeProcessManager(
        commands: headlessSpawnCommands(process: fakeHeadlessProcess),
        onKillPid: (int pid, io.ProcessSignal _) {
          killedPids.add(pid);
          return true;
        },
      );
      final WidgetPreviewSessionClient client = createClient(
        machine: true,
        processManager: processManager,
        dtdConnector: (Uri uri) => fail('Should not connect to DTD: $uri'),
      );

      final int exitCode = await runSubcommand(
        args: const <String>['--no-daemon', '--no-image', kPreviewId, '--machine'],
        client: client,
        machine: true,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );

      expect(exitCode, 2);
      expect(processManager.base, hasNoRemainingExpectations);
      expect(killedPids, isEmpty);
      final errorJson = jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(
        errorJson['error'],
        allOf(
          contains('Headless widget preview exited prematurely with code 2.'),
          contains('Failed to locate Chrome binary.'),
          contains('Fatal browser launch error.'),
        ),
      );

      fakeStdio.stdout.writes.clear();
      final zeroExitProcessManager = FakeProcessManager.list(
        headlessSpawnCommands(process: FakeProcess()),
      );
      final int zeroExitResult = await runSubcommand(
        args: const <String>['--no-daemon', '--no-image', kPreviewId, '--machine'],
        client: createClient(
          machine: true,
          processManager: zeroExitProcessManager,
          dtdConnector: (Uri uri) => fail('Should not connect to DTD: $uri'),
        ),
        machine: true,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );
      expect(zeroExitResult, 1);
      expect(zeroExitProcessManager, hasNoRemainingExpectations);
      final zeroErrorJson =
          jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(
        zeroErrorJson['error'],
        contains('Headless widget preview exited prematurely with code 0.'),
      );
    });

    test('snapshot syncs previews, captures snapshot with overrides, forces includeImage when '
        '--output and --no-image are combined, and omits imageBase64 from stdout JSON', () async {
      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        captureResponse: CapturePreviewResponse(
          diagnostics: const <PreviewDiagnostic>[],
          hasErrors: false,
          imageBase64: kFakePngBase64,
          name: 'Mobile Dark',
          pixelRatio: 2.0,
          previewId: kPreviewId,
          renderedHeight: 640.0,
          renderedWidth: 360.0,
        ),
      );
      final WidgetPreviewSessionClient client = createClient(
        machine: true,
        dtdConnector: (_) async => fakeDtd,
      );

      const outputPath = '/project/snapshots/card.png';
      final int exitCode = await runSubcommand(
        args: <String>[
          kPreviewId,
          '--dtd-url=$kDtdWsUri1',
          '--width=360',
          '--height=640',
          '--brightness=dark',
          '--pixel-ratio=2.0',
          '--pump-ms=250',
          '--text-scale-factor=1.25',
          '--no-image',
          '--output=$outputPath',
          '--machine',
        ],
        client: client,
        machine: true,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );

      expect(exitCode, 0);
      expect(
        fakeDtd.calls,
        equals(<Map<String, Object?>>[
          <String, Object?>{
            'service': kPreviewServiceUuid,
            'method': WidgetPreviewDtdServices.kGetServiceInfo,
            'params': null,
          },
          <String, Object?>{
            'service': kPreviewServiceUuid,
            'method': WidgetPreviewDtdServices.kSyncPreviews,
            'params': null,
          },
          <String, Object?>{
            'service': kScaffoldServiceUuid,
            'method': WidgetPreviewDtdServices.kCapturePreview,
            'params': <String, Object?>{
              'previewId': kPreviewId,
              'includeImage': true,
              'width': 360.0,
              'height': 640.0,
              'pixelRatio': 2.0,
              'pumpMs': 250,
              'brightness': 'dark',
              'textScaleFactor': 1.25,
            },
          },
        ]),
      );

      expect(fs.file(outputPath).readAsBytesSync(), equals(kFakePngBytes));

      final String stdoutText = fakeStdio.writtenToStdout.single.trim();
      expect(stdoutText.startsWith('{'), isTrue);
      final CapturePreviewResponse parsed = CapturePreviewResponse.fromJson(
        jsonDecode(stdoutText) as Map<String, Object?>,
      );
      expect(parsed.previewId, kPreviewId);
      expect(parsed.imageBase64, isNull);
      expect(parsed.hasErrors, isFalse);
    });

    test('snapshot exits with code 1 when hasErrors is true while still writing --output PNG and full diagnostics', () async {
      const overflowDiag = PreviewDiagnostic(
        kind: .overflow,
        overflowAxis: 'horizontal',
        overflowPixels: 48.0,
        overflowSide: 'right',
        phase: .paint,
        summary: 'A RenderFlex overflowed by 48 pixels on the right.',
        targetType: 'RenderFlex',
      );
      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        captureResponse: CapturePreviewResponse(
          diagnostics: const <PreviewDiagnostic>[overflowDiag],
          hasErrors: true,
          imageBase64: kFakePngBase64,
          name: 'Overflowing Card',
          pixelRatio: 1.0,
          previewId: kPreviewId,
          renderedHeight: 220.0,
          renderedWidth: 375.0,
        ),
      );
      final WidgetPreviewSessionClient client = createClient(
        machine: true,
        dtdConnector: (_) async => fakeDtd,
      );

      const outputPath = '/project/snapshots/overflow.png';
      final int exitCode = await runSubcommand(
        args: <String>[
          kPreviewId,
          '--dtd-url=$kDtdWsUri1',
          '--no-sync',
          '--output=$outputPath',
          '--machine',
        ],
        client: client,
        machine: true,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );

      expect(exitCode, 1);
      expect(fs.file(outputPath).readAsBytesSync(), equals(kFakePngBytes));

      final CapturePreviewResponse parsed = CapturePreviewResponse.fromJson(
        jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>,
      );
      expect(parsed.hasErrors, isTrue);
      expect(parsed.imageBase64, kFakePngBase64);
      expect(parsed.diagnostics, equals(const <PreviewDiagnostic>[overflowDiag]));
    });

    test(
      'snapshot --no-sync waits for Connected event when scaffoldConnected is initially false',
      () async {
        final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
          info: createServiceInfo(scaffoldConnected: false),
          captureResponse: const CapturePreviewResponse(
            diagnostics: <PreviewDiagnostic>[],
            hasErrors: false,
            name: 'Mobile Light',
            pixelRatio: 1.0,
            previewId: kPreviewId,
            renderedHeight: 220.0,
            renderedWidth: 375.0,
          ),
        );
        fakeDtd.onStreamSubscribed = (String streamId) {
          if (streamId == kScaffoldStreamUuid) {
            scheduleMicrotask(() {
              fakeDtd.emitEvent(
                kScaffoldStreamUuid,
                WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent,
              );
            });
          }
        };

        final int exitCode = await runSubcommand(
          args: <String>[kPreviewId, '--dtd-url=$kDtdWsUri1', '--no-sync', '--no-image'],
          client: createClient(dtdConnector: (_) async => fakeDtd),
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );

        expect(exitCode, 0);
        expect(bufferLogger.statusText, contains('Captured preview $kPreviewId'));
      },
    );

    test('formats RpcException as structured JSON in --machine mode', () async {
      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        captureError: RpcException(
          WidgetPreviewDtdServices.kPreviewNotFoundErrorCode,
          'Preview "missingPreview" not found.',
        ),
      );
      final int rpcExitCode = await runSubcommand(
        args: <String>['missingPreview', '--dtd-url=$kDtdWsUri1', '--machine'],
        client: createClient(machine: true, dtdConnector: (_) async => fakeDtd),
        machine: true,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );
      expect(rpcExitCode, 1);
      final rpcErrorJson =
          jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(rpcErrorJson['error'], 'Preview "missingPreview" not found.');
      expect(rpcErrorJson['code'], WidgetPreviewDtdServices.kPreviewNotFoundErrorCode);
      expect(rpcErrorJson['previewId'], 'missingPreview');
      expect(fakeStdio.writtenToStderr, isEmpty);
    });

    test(
      'formats compile failure as JSON in --machine mode and throws ToolExit in human mode',
      () async {
        final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd()
          ..syncResponse = const SyncPreviewsResponse(
            compileError: _kFailedRecompileMessage,
            compileSuccess: false,
            errorPreviewCount: 1,
            fullRestart: false,
            reloaded: false,
          );
        final WidgetPreviewSessionClient client = createClient(
          machine: true,
          dtdConnector: (_) async => fakeDtd,
        );

        final int compileExitCode = await runSubcommand(
          args: <String>[kPreviewId, '--dtd-url=$kDtdWsUri1', '--machine'],
          client: client,
          machine: true,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(compileExitCode, 1);
        final compileErrorJson =
            jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
        expect(compileErrorJson['error'], _kFailedRecompileMessage);
        expect(compileErrorJson['previewId'], kPreviewId);

        await expectLater(
          runSubcommand(
            args: <String>[kPreviewId, '--dtd-url=$kDtdWsUri1'],
            client: client,
            subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
          ),
          throwsToolExit(message: _kFailedRecompileMessage),
        );
      },
    );

    group('rejects invalid snapshot option values in --machine mode', () {
      for (final testCase in const <({String flag, String expectedMessage})>[
        (flag: '--brightness=sepia', expectedMessage: 'Invalid value for "--brightness"'),
        (flag: '--output=', expectedMessage: 'Invalid value for "--output"'),
      ]) {
        test(testCase.flag, () async {
          final int exitCode = await runSubcommand(
            args: <String>[kPreviewId, testCase.flag, '--machine'],
            client: createClient(machine: true),
            machine: true,
            subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
          );
          expect(exitCode, 1);
          final errorJson =
              jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
          expect(errorJson['error'], contains(testCase.expectedMessage));
          expect(errorJson['previewId'], kPreviewId);
        });
      }
    });

    test('times out ephemeral headless startup, signals initializing VM pid, and escalates to sigkill on hung process exit', () async {
      final (
        :Future<int> exitCodeFuture,
        :_StubbornExitProcess hungProcess,
        :List<(int, io.ProcessSignal)> killedSignals,
        :_PidTrackingFakeProcessManager processManager,
      ) = FakeAsync().run((FakeAsync fakeAsync) {
        final String initOnlyLine = jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'event': 'widget_preview.initializing',
            'params': <String, Object?>{'pid': 4321},
          },
        ]);
        final hungProcess = _StubbornExitProcess(
          exitCompleter: Completer<void>(),
          stdoutBytes: utf8.encode('$initOnlyLine\n'),
        );
        final killedSignals = <(int, io.ProcessSignal)>[];
        final processManager = _PidTrackingFakeProcessManager(
          commands: headlessSpawnCommands(process: hungProcess),
          onKillPid: (int pid, io.ProcessSignal signal) {
            killedSignals.add((pid, signal));
            return false;
          },
        );
        final WidgetPreviewSessionClient client = createClient(
          machine: true,
          processManager: processManager,
          dtdConnector: (Uri uri) => fail('Should not connect to DTD: $uri'),
        );

        final Future<int> exitCodeFuture = runSubcommand(
          args: const <String>['--no-daemon', '--no-image', kPreviewId, '--machine'],
          client: client,
          machine: true,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        fakeAsync.elapse(Duration.zero);
        fakeAsync.flushMicrotasks();
        fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultHeadlessStartupTimeout);
        fakeAsync.flushMicrotasks();
        fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultProcessExitTimeout);
        fakeAsync.flushMicrotasks();
        expect(fakeAsync.pendingTimers, isEmpty);
        return (
          exitCodeFuture: exitCodeFuture,
          hungProcess: hungProcess,
          killedSignals: killedSignals,
          processManager: processManager,
        );
      });

      expect(await exitCodeFuture, 1);
      expect(processManager.base, hasNoRemainingExpectations);
      expect(
        killedSignals,
        equals(<(int, io.ProcessSignal)>[
          (1234, io.ProcessSignal.sigterm),
          (4321, io.ProcessSignal.sigterm),
          (4321, io.ProcessSignal.sigkill),
        ]),
      );
      expect(
        hungProcess.signals,
        equals(<io.ProcessSignal>[io.ProcessSignal.sigterm, io.ProcessSignal.sigkill]),
      );
      expect(hungProcess.exited, isTrue);
      final errorJson = jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(
        errorJson['error'],
        contains('Timed out waiting for headless widget preview to start'),
      );
    });

    test('snapshot --no-sync fails promptly when session.dtd.done completes early or scaffoldReadyTimeout expires', () async {
      final FakeCliDartToolingDaemon disconnectingDtd = createSingleServiceDtd(
        info: createServiceInfo(scaffoldConnected: false),
      );
      disconnectingDtd.onStreamSubscribed = (_) {
        scheduleMicrotask(disconnectingDtd.simulateUnexpectedDisconnect);
      };
      await expectLater(
        runSubcommand(
          args: <String>[kPreviewId, '--dtd-url=$kDtdWsUri1', '--no-sync', '--no-image'],
          client: createClient(dtdConnector: (_) async => disconnectingDtd),
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        ),
        throwsToolExit(
          message: 'Connection to DTD closed before the widget preview scaffold became ready.',
        ),
      );

      FakeAsync().run((FakeAsync fakeAsync) {
        final FakeCliDartToolingDaemon silentScaffoldDtd = createSingleServiceDtd(
          info: createServiceInfo(scaffoldConnected: false),
        );
        Object? caughtError;
        unawaited(
          runSubcommand(
            args: <String>[kPreviewId, '--dtd-url=$kDtdWsUri1', '--no-sync', '--no-image'],
            client: createClient(dtdConnector: (_) async => silentScaffoldDtd),
            subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
          ).then<void>((_) {}, onError: (Object error, StackTrace _) => caughtError = error),
        );
        fakeAsync.elapse(Duration.zero);
        fakeAsync.flushMicrotasks();
        fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultScaffoldReadyTimeout);
        fakeAsync.flushMicrotasks();

        expect(fakeAsync.pendingTimers, isEmpty);
        expect(silentScaffoldDtd.closed, isTrue);
        expect(
          caughtError,
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Timed out waiting for the widget preview scaffold to connect'),
          ),
        );
      });
    });

    test('restricts WidgetPreviewMachineAwareLogger to start and keeps list/snapshot --machine '
        'stdout clean under warnings, progress, and -v', () async {
      final factory = LoggerFactory(
        outputPreferences: OutputPreferences.test(),
        stdio: fakeStdio,
        terminal: Terminal.test(),
      );
      expect(
        factory.createLogger(
          daemon: false,
          machine: true,
          prefixedErrors: false,
          verbose: true,
          widgetPreviews: true,
          windows: false,
        ),
        isA<WidgetPreviewMachineAwareLogger>(),
      );

      final Logger cliMachineLogger = factory.createLogger(
        daemon: false,
        machine: true,
        prefixedErrors: false,
        verbose: false,
        widgetPreviews: false,
        windows: false,
      );
      expect(cliMachineLogger, isA<MachineOutputLogger>());
      expect(cliMachineLogger, isNot(isA<WidgetPreviewMachineAwareLogger>()));

      cliMachineLogger
          .startProgress('Waiting for another flutter command to release the startup lock...')
          .stop();
      cliMachineLogger.printWarning('Non-fatal pub warning');
      cliMachineLogger.printTrace('Verbose trace message');

      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
      );
      final int exitCode = await runSubcommand(
        args: <String>['--dtd-url=$kDtdWsUri1', '--machine'],
        client: createClient(logger: cliMachineLogger, dtdConnector: (_) async => fakeDtd),
        loggerOverride: cliMachineLogger,
        machine: true,
        subcommandName: WidgetPreviewListCommand.kList,
      );

      expect(exitCode, 0);
      final String fullStdout = fakeStdio.writtenToStdout.join();
      expect(fullStdout, isNot(contains('widget_preview.logMessage')));
      expect(fullStdout, isNot(contains('startup lock')));
      final decoded = jsonDecode(fullStdout.trim()) as Map<String, Object?>;
      expect(PreviewListResponse.fromJson(decoded).previews.single.id, kPreviewId);
      expect(fakeStdio.writtenToStderr.join(), contains('Non-fatal pub warning'));
    });

    test('converts closed-peer StateError to ToolExit, swallows dtd.close errors, and never '
        'swallows TestFailure or non-peer Errors', () async {
      final FakeCliDartToolingDaemon closingPeerDtd = createSingleServiceDtd(
        callStateError: StateError(
          'The client closed with pending request "$kPreviewServiceUuid.listPreviews".',
        ),
        closeError: const FormatException('WebSocket closed abnormally'),
      );
      final int exitCode = await runSubcommand(
        args: <String>['--dtd-url=$kDtdWsUri1', '--machine'],
        client: createClient(machine: true, dtdConnector: (_) async => closingPeerDtd),
        machine: true,
        subcommandName: WidgetPreviewListCommand.kList,
      );
      expect(exitCode, 1);
      expect(closingPeerDtd.closed, isTrue);
      final errorJson = jsonDecode(fakeStdio.writtenToStdout.single.trim()) as Map<String, Object?>;
      expect(errorJson['error'], contains('DTD connection closed while invoking'));

      final failingConnectorPm = FakeProcessManager.list(<FakeCommand>[
        dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1]),
      ]);
      final WidgetPreviewSessionClient failingConnectorClient = createClient(
        processManager: failingConnectorPm,
        dtdConnector: (Uri uri) => fail('Unexpected DTD URI: $uri'),
      );
      await expectLater(
        runSubcommand(
          args: const <String>['--no-image', kPreviewId],
          client: failingConnectorClient,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        ),
        throwsA(isA<TestFailure>()),
      );
      expect(failingConnectorPm, hasNoRemainingExpectations);

      final FakeCliDartToolingDaemon nonPeerStateErrorDtd = createSingleServiceDtd(
        callStateError: StateError('Bad state: No element'),
      );
      await expectLater(
        runSubcommand(
          args: <String>['--dtd-url=$kDtdWsUri1', '--no-image', kPreviewId],
          client: createClient(machine: true, dtdConnector: (_) async => nonPeerStateErrorDtd),
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        ),
        throwsStateError,
      );
    });

    test('resolves relative --file against fs.currentDirectory inside pub workspace member and '
        'falls back to positional projectDir', () async {
      final Directory workspaceDir = fs.directory('/workspace')..createSync(recursive: true);
      workspaceDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_workspace
environment:
  sdk: ^3.7.0
workspace:
  - packages/card_pkg
''');
      final Directory memberDir = workspaceDir.childDirectory('packages/card_pkg')
        ..createSync(recursive: true);
      memberDir.childFile('pubspec.yaml').writeAsStringSync('''
name: card_pkg
resolution: workspace
environment:
  sdk: ^3.7.0
''');
      memberDir.childDirectory('lib').childFile('card.dart').createSync(recursive: true);

      final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
        info: createServiceInfo(projectRoot: '/workspace'),
        listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
      );
      final WidgetPreviewSessionClient memberClient = createClient(
        dtdConnector: (_) async => fakeDtd,
      );
      const expectedCall = <String, Object?>{
        'service': kPreviewServiceUuid,
        'method': WidgetPreviewDtdServices.kListPreviews,
        'params': <String, Object?>{
          'sync': false,
          'fileUri': 'file:///workspace/packages/card_pkg/lib/card.dart',
        },
      };

      fs.currentDirectory = memberDir;
      final int memberExitCode = await runSubcommand(
        args: <String>['--dtd-url=$kDtdWsUri1', '--no-sync', '--file=lib/card.dart'],
        client: memberClient,
        subcommandName: WidgetPreviewListCommand.kList,
      );
      expect(memberExitCode, 0);
      expect(fakeDtd.calls.last, equals(expectedCall));

      fakeDtd.calls.clear();
      fs.currentDirectory = fs.directory('/outside')..createSync(recursive: true);
      final int positionalExitCode = await runSubcommand(
        args: <String>[
          '--dtd-url=$kDtdWsUri1',
          '--no-sync',
          '--file=lib/card.dart',
          memberDir.path,
        ],
        client: memberClient,
        subcommandName: WidgetPreviewListCommand.kList,
      );
      expect(positionalExitCode, 0);
      expect(fakeDtd.calls.last, equals(expectedCall));
    });

    test('supports Windows --file URI normalization and flutter.bat / taskkill teardown', () async {
      const windowsProjectRoot = r'C:\src\my_app';
      const windowsFlutterRoot = r'C:\flutter';
      final windowsFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final Directory winProjectDir = windowsFs.directory(windowsProjectRoot)
        ..createSync(recursive: true);
      windowsFs.currentDirectory = winProjectDir;
      winProjectDir.childFile('pubspec.yaml').writeAsStringSync('name: my_app\n');
      winProjectDir.childDirectory('lib').childFile('card.dart').createSync(recursive: true);

      final windowsPlatform = FakePlatform(operatingSystem: 'windows');
      final FakeCliDartToolingDaemon discoveryDtd = createSingleServiceDtd(
        info: createServiceInfo(projectRoot: windowsProjectRoot),
        listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
      );
      final discoveryProcessManager = FakeProcessManager.list(<FakeCommand>[
        dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1]),
      ]);
      final WidgetPreviewSessionClient discoveryClient = createClient(
        fileSystem: windowsFs,
        flutterRoot: windowsFlutterRoot,
        platform: windowsPlatform,
        processManager: discoveryProcessManager,
        dtdConnector: (Uri uri) async {
          expect(uri.toString(), kDtdWsUri1);
          return discoveryDtd;
        },
      );

      final int winListExitCode = await runSubcommand(
        args: const <String>[r'--file=lib\card.dart', '--no-sync'],
        client: discoveryClient,
        fileSystem: windowsFs,
        platform: windowsPlatform,
        subcommandName: WidgetPreviewListCommand.kList,
      );
      expect(winListExitCode, 0);
      expect(discoveryProcessManager, hasNoRemainingExpectations);
      expect(
        discoveryDtd.calls.last,
        equals(<String, Object?>{
          'service': kPreviewServiceUuid,
          'method': WidgetPreviewDtdServices.kListPreviews,
          'params': <String, Object?>{
            'sync': false,
            'fileUri': 'file:///C:/src/my_app/lib/card.dart',
          },
        }),
      );

      final winProcessCompleter = Completer<void>();
      final winHeadlessProcess = FakeProcess(
        completer: winProcessCompleter,
        stdout: encodeHeadlessEvents(
          dtdUri: kDtdWsUri2,
          initPid: 4321,
          projectRoot: windowsProjectRoot,
        ),
      );
      final FakeCliDartToolingDaemon ephemeralDtd = createSingleServiceDtd(
        info: createServiceInfo(dtdUri: kDtdWsUri2, projectRoot: windowsProjectRoot),
        listPreviewsResponse: const PreviewListResponse(previews: <PreviewEntry>[]),
      );
      final killedWinPids = <int>[];
      final ephemeralProcessManager = _PidTrackingFakeProcessManager(
        commands: <FakeCommand>[
          ...headlessSpawnCommands(
            flutterBinary: r'C:\flutter\bin\flutter.bat',
            process: winHeadlessProcess,
            workingDirectory: windowsProjectRoot,
          ),
          FakeCommand(
            command: const <String>['taskkill', '/F', '/T', '/PID', '1234'],
            onRun: (_) {
              if (!winProcessCompleter.isCompleted) {
                winProcessCompleter.complete();
              }
            },
          ),
        ],
        onKillPid: (int pid, io.ProcessSignal signal) {
          killedWinPids.add(pid);
          return true;
        },
      );
      final WidgetPreviewSessionClient ephemeralClient = createClient(
        fileSystem: windowsFs,
        flutterRoot: windowsFlutterRoot,
        platform: windowsPlatform,
        processManager: ephemeralProcessManager,
        dtdConnector: (Uri uri) async {
          expect(uri.toString(), kDtdWsUri2);
          return ephemeralDtd;
        },
      );

      final int winHeadlessExitCode = await runSubcommand(
        args: const <String>['--no-daemon', '--no-image', kPreviewId],
        client: ephemeralClient,
        fileSystem: windowsFs,
        platform: windowsPlatform,
        subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
      );
      expect(winHeadlessExitCode, 0);
      expect(ephemeralProcessManager.base, hasNoRemainingExpectations);
      expect(winProcessCompleter.isCompleted, isTrue);
      expect(killedWinPids, isEmpty);
      expect(ephemeralDtd.closed, isTrue);
    });

    test(
      'forwards --no-build-hooks and --web-browser-flag to ephemeral headless session on snapshot',
      () async {
        final processCompleter = Completer<void>();
        final fakeProcess = FakeProcess(
          completer: processCompleter,
          stdout: encodeHeadlessEvents(),
        );
        final processManager = FakeProcessManager.list(
          headlessSpawnCommands(
            completer: processCompleter,
            extraStartArgs: const <String>[
              '--no-build-hooks',
              '--web-browser-flag=--disable-gpu',
              '--web-browser-flag=--no-sandbox',
            ],
            process: fakeProcess,
          ),
        );
        final FakeCliDartToolingDaemon fakeDtd = createSingleServiceDtd(
          listPreviewsResponse: PreviewListResponse(previews: <PreviewEntry>[createSampleEntry()]),
        );

        final int exitCode = await runSubcommand(
          args: const <String>[
            kPreviewId,
            '--no-daemon',
            '--no-build-hooks',
            '--web-browser-flag=--disable-gpu',
            '--web-browser-flag=--no-sandbox',
            '--machine',
          ],
          client: createClient(
            machine: true,
            processManager: processManager,
            dtdConnector: (_) async => fakeDtd,
          ),
          machine: true,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );

        expect(exitCode, 0);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test(
      'fails fast on active incompatible older DTD widget-preview session with explicit --dtd-url',
      () async {
        final legacyDtd = FakeCliDartToolingDaemon(
          serviceNames: const <String>['widget-preview'],
          serviceInfos: const <String, PreviewServiceInfo>{},
        );
        final WidgetPreviewSessionClient client = createClient(
          dtdConnector: (_) async => legacyDtd,
        );

        await expectLater(
          client.withSession<void>(
            dtdUrl: kDtdWsUri1,
            reuseDaemon: false,
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (_) async {},
          ),
          throwsToolExit(message: 'incompatible older widget-preview session'),
        );
        expect(legacyDtd.closed, isTrue);
      },
    );

    group('ignores incompatible older DTD session', () {
      test('during machine-wide discovery even when .widget_preview exists', () async {
        projectDir.childDirectory('.widget_preview').createSync();
        final processManager = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1]),
          warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(dtdUri: kDtdWsUri2, pid: 4444)),
        ]);
        final legacyDtd = FakeCliDartToolingDaemon(
          serviceNames: <String>['widget-preview'],
          serviceInfos: const <String, PreviewServiceInfo>{},
        );
        final FakeCliDartToolingDaemon warmDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
        );
        final WidgetPreviewSessionClient client = createClient(
          processManager: processManager,
          dtdConnector: (Uri uri) async => uri.toString() == kDtdWsUri1 ? legacyDtd : warmDtd,
        );

        var actionCalled = false;
        await client.withSession<void>(
          rootProject: FlutterProject.fromDirectoryTest(projectDir),
          action: (WidgetPreviewActiveSession session) async {
            actionCalled = true;
            expect(session.info.dtdUri, kDtdWsUri2);
          },
        );
        expect(actionCalled, isTrue);
        expect(processManager, hasNoRemainingExpectations);
      });

      test('when explicit --dtd-url legacy service unregisters mid-call', () async {
        late final FakeCliDartToolingDaemon legacyDtd;
        legacyDtd = FakeCliDartToolingDaemon(
          serviceNames: <String>['widget-preview'],
          serviceInfos: const <String, PreviewServiceInfo>{},
          onGetServiceInfo: (_) => legacyDtd.serviceNames.clear(),
        );
        final WidgetPreviewSessionClient client = createClient(
          dtdConnector: (_) async => legacyDtd,
        );

        await expectLater(
          client.withSession<void>(
            dtdUrl: kDtdWsUri1,
            reuseDaemon: false,
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (_) async {},
          ),
          throwsToolExit(message: 'No active widget preview service'),
        );
        expect(legacyDtd.closed, isTrue);
      });
    });

    test('terminates child and throws incompatible error when widget_preview.started lacks service metadata', () async {
      final processCompleter = Completer<void>();
      final fakeProcess = FakeProcess(
        completer: processCompleter,
        stdout: encodeHeadlessEvents(includeServices: false),
      );
      final processManager = FakeProcessManager.list(
        headlessSpawnCommands(completer: processCompleter, process: fakeProcess),
      );
      final WidgetPreviewSessionClient client = createClient(processManager: processManager);

      await expectLater(
        client.withSession<void>(
          reuseDaemon: false,
          rootProject: FlutterProject.fromDirectoryTest(projectDir),
          action: (_) async {},
        ),
        throwsToolExit(message: 'incompatible older Flutter installation'),
      );
      expect(processCompleter.isCompleted, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('withSession times out hung DTD connect and wedged RPC probe, closing wedged DTD and connecting to next candidate', () {
      FakeAsync().run((FakeAsync fakeAsync) {
        final FakeCliDartToolingDaemon secondDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
        );
        final processManager = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1, kDtdWsUri2]),
        ]);
        final WidgetPreviewSessionClient client = createClient(
          processManager: processManager,
          dtdConnector: (Uri uri) => uri.toString() == kDtdWsUri1
              ? Completer<DartToolingDaemon>().future
              : Future<DartToolingDaemon>.value(secondDtd),
        );

        String? matchedUri;
        unawaited(
          client
              .withSession<String>(
                rootProject: FlutterProject.fromDirectoryTest(projectDir),
                action: (WidgetPreviewActiveSession session) async => session.info.dtdUri,
              )
              .then((String value) => matchedUri = value),
        );
        fakeAsync.flushMicrotasks();
        fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultDtdProbeTimeout);
        fakeAsync.flushMicrotasks();

        expect(matchedUri, kDtdWsUri2);
        expect(processManager, hasNoRemainingExpectations);
      });

      FakeAsync().run((FakeAsync fakeAsync) {
        final wedgedDtd = FakeCliDartToolingDaemon(
          hangGetRegisteredServices: true,
          serviceInfos: const <String, PreviewServiceInfo>{},
          serviceNames: const <String>[],
        );
        final FakeCliDartToolingDaemon secondDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
        );
        final processManager = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri1, kDtdWsUri2]),
        ]);
        final WidgetPreviewSessionClient client = createClient(
          processManager: processManager,
          dtdConnector: (Uri uri) async => uri.toString() == kDtdWsUri1 ? wedgedDtd : secondDtd,
        );

        String? matchedUri;
        unawaited(
          client
              .withSession<String>(
                rootProject: FlutterProject.fromDirectoryTest(projectDir),
                action: (WidgetPreviewActiveSession session) async => session.info.dtdUri,
              )
              .then((String value) => matchedUri = value),
        );
        fakeAsync.flushMicrotasks();
        fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultDtdProbeTimeout);
        fakeAsync.flushMicrotasks();

        expect(matchedUri, kDtdWsUri2);
        expect(wedgedDtd.closed, isTrue);
        expect(processManager, hasNoRemainingExpectations);
      });
    });

    test(
      'resolveFileFilter prefers explicitProjectDirectory over cwd and rejects malformed file URIs',
      () {
        final Directory cwdDir = fs.directory('/cwd')..createSync(recursive: true);
        final Directory targetDir = fs.directory('/target')..createSync(recursive: true);
        cwdDir.childDirectory('lib').childFile('foo.dart').createSync(recursive: true);
        targetDir.childDirectory('lib').childFile('foo.dart').createSync(recursive: true);
        fs.currentDirectory = cwdDir;

        final WidgetPreviewSessionClient client = createClient();
        expect(
          client.resolveFileFilter('lib/foo.dart', explicitProjectDirectory: targetDir),
          targetDir.childDirectory('lib').childFile('foo.dart').uri.toString(),
        );
        expect(
          () => client.resolveFileFilter('file:foo.dart'),
          throwsToolExit(message: 'Invalid file URI for "--file"'),
        );
        expect(
          () => client.resolveFileFilter('file://example.com/lib/foo.dart'),
          throwsToolExit(message: 'Invalid file URI for "--file"'),
        );
      },
    );

    test(
      'snapshot --no-daemon ignores active warm session.json and launches one-shot headless child',
      () async {
        writeSampleSession(pid: 8888);
        final processCompleter = Completer<void>();
        final fakeProcess = FakeProcess(
          completer: processCompleter,
          stdout: encodeHeadlessEvents(dtdUri: kDtdWsUri2),
        );
        final processManager = FakeProcessManager.list(
          headlessSpawnCommands(
            completer: processCompleter,
            extraStartArgs: const <String>['--no-build-hooks'],
            process: fakeProcess,
          ),
        );
        final FakeCliDartToolingDaemon ephemeralDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
        );
        final int exitCode = await runSubcommand(
          args: const <String>['--no-daemon', '--no-build-hooks', '--no-image', kPreviewId],
          client: createClient(
            processManager: processManager,
            dtdConnector: (Uri uri) async {
              expect(uri.toString(), kDtdWsUri2);
              return ephemeralDtd;
            },
          ),
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(exitCode, 0);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test(
      'snapshot forwards global local-engine flags to both ephemeral and warm daemon spawns',
      () async {
        fs.directory('/engine/src/out/host_debug_unopt').createSync(recursive: true);
        fs.directory('/engine/src/out/wasm_release').createSync(recursive: true);
        const localEngineArgs = <String>[
          '--local-engine-src-path=/engine/src',
          '--local-engine=host_debug_unopt',
          '--local-engine-host=host_debug_unopt',
          '--local-web-sdk=wasm_release',
        ];
        final processCompleter = Completer<void>();
        final fakeProcess = FakeProcess(
          completer: processCompleter,
          stdout: encodeHeadlessEvents(),
        );
        final ephemeralPm = FakeProcessManager.list(
          headlessSpawnCommands(
            completer: processCompleter,
            globalFlutterArgs: localEngineArgs,
            process: fakeProcess,
          ),
        );
        final int ephemeralExitCode = await runSubcommand(
          args: const <String>['--no-daemon', '--no-image', kPreviewId],
          client: createClient(
            processManager: ephemeralPm,
            dtdConnector: (_) async => createSingleServiceDtd(),
          ),
          globalArgs: localEngineArgs,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(ephemeralExitCode, 0);
        expect(ephemeralPm, hasNoRemainingExpectations);

        final warmPm = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(),
          warmDaemonSpawnCommand(
            globalFlutterArgs: localEngineArgs,
            onRun: (_) => writeSampleSession(pid: 8899),
          ),
        ]);
        final int warmExitCode = await runSubcommand(
          args: const <String>['--no-image', kPreviewId],
          client: createClient(
            processManager: warmPm,
            dtdConnector: (_) async => createSingleServiceDtd(),
          ),
          globalArgs: localEngineArgs,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(warmExitCode, 0);
        expect(warmPm, hasNoRemainingExpectations);
      },
    );

    test('withSession propagates ToolExit raised while probing a DTD candidate', () async {
      writeSampleSession(pid: 6001);
      final WidgetPreviewSessionClient client = createClient(
        dtdConnector: (_) async => throwToolExit('Fatal filesystem error'),
      );

      await expectLater(
        client.withSession<void>(
          rootProject: FlutterProject.fromDirectoryTest(projectDir),
          action: (_) async {},
        ),
        throwsToolExit(message: 'Fatal filesystem error'),
      );
    });

    group('warm headless daemon, session.json discovery, and stop command', () {
      test(
        'prefers session.json over DTD discovery without spawning dart tooling-daemon --list',
        () async {
          writeSampleSession();
          final FakeCliDartToolingDaemon sessionDtd = createSingleServiceDtd();
          final WidgetPreviewSessionClient fastClient = createClient(
            dtdConnector: (Uri uri) async {
              expect(uri.toString(), kDtdWsUri1);
              return sessionDtd;
            },
          );
          final String fastUri = await fastClient.withSession<String>(
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
          );
          expect(fastUri, kDtdWsUri1);
          expect(sessionDtd.closed, isTrue);
        },
      );

      test('deletes corrupt or unreachable session.json and falls back to DTD discovery', () async {
        final File sessionFile = sessionFileForProject();
        sessionFile.parent.createSync(recursive: true);
        sessionFile.writeAsStringSync('{not valid json');

        final fallbackPm = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri2]),
        ]);
        expect(
          await createClient(
            processManager: fallbackPm,
            dtdConnector: (_) async =>
                createSingleServiceDtd(info: createServiceInfo(dtdUri: kDtdWsUri2)),
          ).withSession<String>(
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
          ),
          kDtdWsUri2,
        );
        expect(sessionFile, isNot(exists));
        expect(fallbackPm, hasNoRemainingExpectations);

        writeSampleSession(pid: 6666);
        final unreachablePm = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(exitCode: 0, wsUris: const <String>[kDtdWsUri2]),
        ]);
        expect(
          await createClient(
            processManager: unreachablePm,
            dtdConnector: (Uri uri) async => uri.toString() == kDtdWsUri1
                ? throw const io.SocketException('Connection refused')
                : createSingleServiceDtd(info: createServiceInfo(dtdUri: kDtdWsUri2)),
          ).withSession<String>(
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
          ),
          kDtdWsUri2,
        );
        expect(sessionFile, isNot(exists));
        expect(unreachablePm, hasNoRemainingExpectations);
      });

      test(
        'snapshot spawns detached warm daemon, leaves it running, and reuses it on next snapshot',
        () async {
          final File sessionFile = sessionFileForProject();
          final processManager = FakeProcessManager.list(<FakeCommand>[
            dtdListCommand(),
            warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(pid: 4242)),
          ]);
          final int exitCode = await runSubcommand(
            args: const <String>['--no-image', kPreviewId, '--machine'],
            client: createClient(
              processManager: processManager,
              dtdConnector: (_) async => createSingleServiceDtd(),
            ),
            machine: true,
            subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
          );
          expect(exitCode, 0);
          expect(processManager, hasNoRemainingExpectations);
          expect(sessionFile, exists);
          expect(
            projectDir.childDirectory('.widget_preview').childFile(kDaemonStartingFileName),
            isNot(exists),
          );

          final int secondExitCode = await runSubcommand(
            args: const <String>['--no-image', kPreviewId, '--machine'],
            client: createClient(dtdConnector: (_) async => createSingleServiceDtd()),
            machine: true,
            subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
          );
          expect(secondExitCode, 0);
        },
      );

      test('warm daemon startup polling preserves session.json across transient probe failure', () {
        FakeAsync().run((FakeAsync fakeAsync) {
          final File sessionFile = sessionFileForProject();
          final processManager = FakeProcessManager.list(<FakeCommand>[
            dtdListCommand(),
            warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(pid: 4243)),
          ]);
          var probeAttempts = 0;
          String? attachedUri;
          unawaited(
            createClient(
                  processManager: processManager,
                  dtdConnector: (_) async {
                    probeAttempts++;
                    if (probeAttempts == 1) {
                      throw const io.SocketException('Transient startup race');
                    }
                    return createSingleServiceDtd();
                  },
                )
                .withSession<String>(
                  rootProject: FlutterProject.fromDirectoryTest(projectDir),
                  action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
                )
                .then((String uri) => attachedUri = uri),
          );
          fakeAsync.elapse(Duration.zero);
          fakeAsync.flushMicrotasks();
          expect(probeAttempts, 1);
          expect(sessionFile, exists);

          fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultDaemonPollInterval);
          fakeAsync.flushMicrotasks();
          expect(probeAttempts, 2);
          expect(attachedUri, kDtdWsUri1);
          expect(sessionFile, exists);
          expect(processManager, hasNoRemainingExpectations);
        });
      });

      test(
        'warm daemon fast-fails on daemon_error.txt and recovers on a subsequent launch',
        () async {
          final Directory scaffoldDir = projectDir.childDirectory('.widget_preview')..createSync();
          final File errorFile = scaffoldDir.childFile(kDaemonErrorFileName);
          final File startingFile = scaffoldDir.childFile(kDaemonStartingFileName);

          final failPm = FakeProcessManager.list(<FakeCommand>[
            dtdListCommand(),
            warmDaemonSpawnCommand(
              onRun: (_) => errorFile.writeAsStringSync('Chrome binary missing.'),
            ),
          ]);
          await expectLater(
            createClient(processManager: failPm).withSession<void>(
              rootProject: FlutterProject.fromDirectoryTest(projectDir),
              action: (_) async {},
            ),
            throwsToolExit(message: 'Chrome binary missing.'),
          );
          expect(startingFile, isNot(exists));
          expect(errorFile, exists);
          expect(failPm, hasNoRemainingExpectations);

          // A subsequent invocation clears the stale daemon_error.txt before
          // spawning a new daemon instead of failing immediately.
          final recoverPm = FakeProcessManager.list(<FakeCommand>[
            dtdListCommand(),
            warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(pid: 4244)),
          ]);
          expect(
            await createClient(
              processManager: recoverPm,
              dtdConnector: (_) async => createSingleServiceDtd(),
            ).withSession<String>(
              rootProject: FlutterProject.fromDirectoryTest(projectDir),
              action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
            ),
            kDtdWsUri1,
          );
          expect(errorFile, isNot(exists));
          expect(startingFile, isNot(exists));
          expect(recoverPm, hasNoRemainingExpectations);
        },
      );

      test(
        'ErrorHandlingFileSystem enforces exclusive daemon.starting across concurrent cold starts',
        () {
          final DateTime fsNow = projectDir.statSync().modified;
          final exclusiveFs = _ExclusiveCreateFileSystem(fs);
          final ehFs = ErrorHandlingFileSystem(delegate: exclusiveFs, platform: FakePlatform());
          FakeAsync().run((FakeAsync fakeAsync) {
            final FlutterProject ehProject = FlutterProject.fromDirectoryTest(
              ehFs.directory(_kProjectRootPath),
            );
            final shutdownHooks = ShutdownHooks();
            var spawnCount = 0;
            final racePm = FakeProcessManager.list(<FakeCommand>[
              dtdListCommand(),
              dtdListCommand(),
              warmDaemonSpawnCommand(onRun: (_) => spawnCount++),
            ]);
            final WidgetPreviewSessionClient raceClient = createClient(
              fileSystem: ehFs,
              processManager: racePm,
              shutdownHooks: shutdownHooks,
              systemClock: SystemClock.fixed(fsNow),
              dtdConnector: (_) async => createSingleServiceDtd(),
            );

            String? uri1;
            String? uri2;
            unawaited(
              raceClient
                  .withSession<String>(
                    rootProject: ehProject,
                    action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
                  )
                  .then((String value) => uri1 = value),
            );
            unawaited(
              raceClient
                  .withSession<String>(
                    rootProject: ehProject,
                    action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
                  )
                  .then((String value) => uri2 = value),
            );
            fakeAsync.elapse(Duration.zero);
            fakeAsync.flushMicrotasks();
            // Only one caller acquired `daemon.starting` via exclusive create and spawned.
            expect(spawnCount, 1);
            expect(
              exclusiveFs.exclusiveCreatedPaths,
              equals(<String>['$_kProjectRootPath/.widget_preview/$kDaemonStartingFileName']),
            );
            expect(
              ehFs.file('$_kProjectRootPath/.widget_preview/$kDaemonStartingFileName'),
              exists,
            );
            // Now simulate the daemon becoming ready and publishing session.json.
            writeSampleSession(pid: 7778);
            fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultDaemonPollInterval);
            fakeAsync.flushMicrotasks();

            expect(uri1, kDtdWsUri1);
            expect(uri2, kDtdWsUri1);
            expect(racePm, hasNoRemainingExpectations);
          });
        },
      );

      test('ShutdownHooks deletes daemon.starting when interrupted mid-startup', () {
        FakeAsync().run((FakeAsync fakeAsync) {
          final interruptFs = ErrorHandlingFileSystem(
            delegate: MemoryFileSystem.test(),
            platform: FakePlatform(),
          );
          final Directory interruptProject = interruptFs.directory(_kProjectRootPath)
            ..createSync(recursive: true);
          interruptProject.childFile('pubspec.yaml').writeAsStringSync('name: my_app\n');
          final shutdownHooks = ShutdownHooks();
          final interruptPm = FakeProcessManager.list(<FakeCommand>[
            dtdListCommand(),
            warmDaemonSpawnCommand(onRun: (_) {}),
          ]);
          unawaited(
            createClient(
              fileSystem: interruptFs,
              processManager: interruptPm,
              shutdownHooks: shutdownHooks,
              systemClock: SystemClock.fixed(interruptProject.statSync().modified),
              dtdConnector: (_) async => createSingleServiceDtd(),
            ).withSession<void>(
              rootProject: FlutterProject.fromDirectoryTest(interruptProject),
              action: (_) async {},
            ),
          );
          fakeAsync.elapse(Duration.zero);
          fakeAsync.flushMicrotasks();
          final File marker = interruptProject
              .childDirectory('.widget_preview')
              .childFile(kDaemonStartingFileName);
          expect(marker, exists);

          unawaited(shutdownHooks.runShutdownHooks(bufferLogger));
          fakeAsync.flushMicrotasks();
          expect(marker, isNot(exists));
          expect(interruptPm, hasNoRemainingExpectations);
        });
      });

      test('ErrorHandlingFileSystem fails fast on EACCES for daemon.starting while keeping reads and diagnostics best-effort', () async {
        final ehFs = ErrorHandlingFileSystem(
          delegate: _ExclusiveCreateFileSystem(fs),
          platform: FakePlatform(),
        );
        final File existingMarker = ehFs.file(
          '$_kProjectRootPath/.widget_preview/$kDaemonStartingFileName',
        )..createSync(recursive: true);
        await expectLater(
          existingMarker.create(exclusive: true),
          throwsA(isA<io.PathExistsException>()),
        );

        var denyOps = false;
        final delegateFs = MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (denyOps && (operation == FileSystemOp.open || operation == FileSystemOp.create)) {
              throw const io.FileSystemException(
                'Permission denied',
                '',
                io.OSError('Permission denied', _kPosixEacces),
              );
            }
          },
        );
        final roEhFs = ErrorHandlingFileSystem(delegate: delegateFs, platform: FakePlatform());
        final Directory repoDir = delegateFs.directory('/ro_project')..createSync(recursive: true);
        repoDir.childFile('pubspec.yaml').writeAsStringSync('name: ro_app\n');
        repoDir.childDirectory('.git/info').createSync(recursive: true);
        repoDir.childDirectory('.widget_preview').createSync();
        repoDir
            .childDirectory('.widget_preview')
            .childFile(WidgetPreviewSessionInfo.kFileName)
            .writeAsStringSync('{}');

        denyOps = true;
        final roPm = FakeProcessManager.list(<FakeCommand>[dtdListCommand()]);
        await expectLater(
          createClient(fileSystem: roEhFs, processManager: roPm).withSession<void>(
            rootProject: FlutterProject.fromDirectoryTest(roEhFs.directory('/ro_project')),
            action: (_) async {},
          ),
          throwsToolExit(message: 'Flutter failed to create'),
        );
        expect(roPm, hasNoRemainingExpectations);
        expect(
          tryReadWidgetPreviewSessionFile(
            roEhFs.file('/ro_project/.widget_preview/${WidgetPreviewSessionInfo.kFileName}'),
          ),
          isNull,
        );
        expect(
          () => writeWidgetPreviewDaemonErrorFile(
            roEhFs.directory('/ro_project/.widget_preview'),
            'Chrome binary missing.',
          ),
          returnsNormally,
        );
        expect(
          () => ensureWidgetPreviewGitExclude(
            projectDirectory: roEhFs.directory('/ro_project'),
            logger: bufferLogger,
          ),
          returnsNormally,
        );
      });

      test('stale daemon.starting older than startupTimeout is replaced by new spawner', () async {
        final Directory scaffoldDir = projectDir.childDirectory('.widget_preview')..createSync();
        final File startingFile = scaffoldDir.childFile(kDaemonStartingFileName)..createSync();
        final DateTime laterNow = startingFile.lastModifiedSync().add(const Duration(minutes: 10));
        final takeoverPm = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(),
          warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(dtdUri: kDtdWsUri2, pid: 9999)),
        ]);
        expect(
          await createClient(
            processManager: takeoverPm,
            systemClock: SystemClock.fixed(laterNow),
            dtdConnector: (_) async =>
                createSingleServiceDtd(info: createServiceInfo(dtdUri: kDtdWsUri2)),
          ).withSession<String>(
            rootProject: FlutterProject.fromDirectoryTest(projectDir),
            action: (WidgetPreviewActiveSession s) async => s.info.dtdUri,
          ),
          kDtdWsUri2,
        );
        expect(takeoverPm, hasNoRemainingExpectations);
      });

      test('snapshot defaults to one-shot ephemeral on bots unless --daemon is passed', () async {
        final ephemeralCompleter = Completer<void>();
        final botEphemeralProcess = FakeProcess(
          completer: ephemeralCompleter,
          stdout: encodeHeadlessEvents(),
        );
        final botPm = FakeProcessManager.list(
          headlessSpawnCommands(completer: ephemeralCompleter, process: botEphemeralProcess),
        );
        final int exitCode = await runSubcommand(
          args: const <String>['--no-image', kPreviewId, '--machine'],
          botDetector: const FakeBotDetector(true),
          client: createClient(
            botDetector: const FakeBotDetector(true),
            processManager: botPm,
            dtdConnector: (_) async => createSingleServiceDtd(),
          ),
          machine: true,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(exitCode, 0);
        expect(botPm, hasNoRemainingExpectations);

        final explicitPm = FakeProcessManager.list(<FakeCommand>[
          dtdListCommand(),
          warmDaemonSpawnCommand(onRun: (_) => writeSampleSession(pid: 3333)),
        ]);
        final int explicitExitCode = await runSubcommand(
          args: const <String>['--daemon', '--no-image', kPreviewId, '--machine'],
          botDetector: const FakeBotDetector(true),
          client: createClient(
            botDetector: const FakeBotDetector(true),
            processManager: explicitPm,
            dtdConnector: (_) async => createSingleServiceDtd(),
          ),
          machine: true,
          subcommandName: WidgetPreviewSnapshotCommand.kSnapshot,
        );
        expect(explicitExitCode, 0);
        expect(explicitPm, hasNoRemainingExpectations);
      });

      test(
        'widget-preview stop shuts down active daemon via RPC and reports --machine JSON',
        () async {
          final File sessionFile = sessionFileForProject();
          writeSampleSession(pid: 5150);

          var shutdownCalled = false;
          final FakeCliDartToolingDaemon activeDtd = createSingleServiceDtd(
            onShutdown: () async {
              shutdownCalled = true;
              sessionFile.deleteSync();
            },
          );
          final int exitCode = await runSubcommand(
            args: const <String>['--machine'],
            client: createClient(dtdConnector: (_) async => activeDtd),
            machine: true,
            subcommandName: WidgetPreviewStopCommand.kStop,
          );
          expect(exitCode, 0);
          expect(shutdownCalled, isTrue);
          expect(sessionFile, isNot(exists));
          expect(
            jsonDecode(fakeStdio.writtenToStdout.single.trim()),
            equals(const <String, Object?>{'stopped': true}),
          );
        },
      );

      test('widget-preview stop returns stopped:false and deletes stale session.json when daemon is dead', () async {
        final File sessionFile = sessionFileForProject();
        writeSampleSession(pid: 5151);

        final (:List<int> killedPids, :_PidTrackingFakeProcessManager processManager) =
            createPidTrackingPm(commands: <FakeCommand>[dtdListCommand()], killResult: false);
        final int exitCode = await runSubcommand(
          args: const <String>['--machine'],
          client: createClient(
            processManager: processManager,
            dtdConnector: (_) async => throw const io.SocketException('Connection refused'),
          ),
          machine: true,
          subcommandName: WidgetPreviewStopCommand.kStop,
        );
        expect(exitCode, 0);
        expect(killedPids, isEmpty);
        expect(processManager.base, hasNoRemainingExpectations);
        expect(sessionFile, isNot(exists));
        expect(
          jsonDecode(fakeStdio.writtenToStdout.single.trim()),
          equals(const <String, Object?>{'stopped': false}),
        );
      });

      test('widget-preview stop falls back to killPid when shutdown RPC fails', () async {
        final File sessionFile = sessionFileForProject();
        writeSampleSession(pid: 5152);

        final (:List<int> killedPids, :_PidTrackingFakeProcessManager processManager) =
            createPidTrackingPm();
        final FakeCliDartToolingDaemon unresponsiveDtd = createSingleServiceDtd(
          shutdownError: RpcException(RpcErrorCodes.kMethodNotFound, 'No shutdown'),
        );
        final int exitCode = await runSubcommand(
          args: const <String>[],
          client: createClient(
            processManager: processManager,
            dtdConnector: (_) async => unresponsiveDtd,
          ),
          subcommandName: WidgetPreviewStopCommand.kStop,
        );
        expect(exitCode, 0);
        expect(killedPids, <int>[5152]);
        expect(sessionFile, isNot(exists));
        expect(bufferLogger.statusText, contains('Stopped widget preview daemon.'));
      });

      test('widget-preview stop waits for async session.json removal without killPid when peer closes during shutdown', () {
        FakeAsync().run((FakeAsync fakeAsync) {
          final File sessionFile = sessionFileForProject();
          writeSampleSession(pid: 5156);

          final (:List<int> killedPids, :_PidTrackingFakeProcessManager processManager) =
              createPidTrackingPm(killResult: false);
          final FakeCliDartToolingDaemon fastExitDtd = createSingleServiceDtd(
            onShutdown: () async => throw StateError('The client is closed.'),
          );
          int? exitCode;
          unawaited(
            runSubcommand(
              args: const <String>['--machine'],
              client: createClient(
                processManager: processManager,
                dtdConnector: (_) async => fastExitDtd,
              ),
              machine: true,
              subcommandName: WidgetPreviewStopCommand.kStop,
            ).then((int code) => exitCode = code),
          );
          fakeAsync.flushMicrotasks();
          // Daemon deletes session.json asynchronously after closing DTD.
          expect(exitCode, isNull);
          expect(killedPids, isEmpty);
          sessionFile.deleteSync();
          fakeAsync.elapse(WidgetPreviewSessionClient.kDefaultDaemonPollInterval);
          fakeAsync.flushMicrotasks();

          expect(exitCode, 0);
          expect(killedPids, isEmpty);
          expect(sessionFile, isNot(exists));
          expect(
            jsonDecode(fakeStdio.writtenToStdout.single.trim()),
            equals(const <String, Object?>{'stopped': true}),
          );
        });
      });

      test('widget-preview stop with --dtd-url returns stopped:true when daemon closes peer before replying', () async {
        final FakeCliDartToolingDaemon fastExitDtd = createSingleServiceDtd(
          info: createServiceInfo(dtdUri: kDtdWsUri2),
          onShutdown: () async => throw StateError('The client is closed.'),
        );
        final int exitCode = await runSubcommand(
          args: const <String>['--dtd-url=$kDtdWsUri2', '--machine'],
          client: createClient(dtdConnector: (_) async => fastExitDtd),
          machine: true,
          subcommandName: WidgetPreviewStopCommand.kStop,
        );
        expect(exitCode, 0);
        expect(
          jsonDecode(fakeStdio.writtenToStdout.single.trim()),
          equals(const <String, Object?>{'stopped': true}),
        );
      });

      test('widget-preview clean stops active session before deleting .widget_preview', () async {
        writeSampleSession(pid: 5153);
        var cleanShutdownCalled = false;
        final FakeCliDartToolingDaemon cleanDtd = createSingleServiceDtd(
          onShutdown: () async {
            cleanShutdownCalled = true;
            sessionFileForProject().deleteSync();
          },
        );
        await runSubcommand(
          args: const <String>[],
          client: createClient(dtdConnector: (_) async => cleanDtd),
          subcommandName: 'clean',
        );
        expect(cleanShutdownCalled, isTrue);
        expect(projectDir.childDirectory('.widget_preview'), isNot(exists));
      });

      test('widget-preview stop preserves session.json when replaced by a newer daemon PID during shutdown', () async {
        final File sessionFile = sessionFileForProject();
        writeSampleSession(pid: 5155);

        final (:List<int> killedPids, :_PidTrackingFakeProcessManager processManager) =
            createPidTrackingPm();
        final FakeCliDartToolingDaemon replacedDtd = createSingleServiceDtd(
          onShutdown: () async {
            writeSampleSession(dtdUri: kDtdWsUri2, pid: 9999);
          },
        );
        final int exitCode = await runSubcommand(
          args: const <String>['--machine'],
          client: createClient(
            processManager: processManager,
            dtdConnector: (_) async => replacedDtd,
          ),
          machine: true,
          subcommandName: WidgetPreviewStopCommand.kStop,
        );
        expect(exitCode, 0);
        expect(killedPids, isEmpty);
        expect(sessionFile, exists);
        expect(tryReadWidgetPreviewSessionFile(sessionFile)?.pid, 9999);
        expect(
          jsonDecode(fakeStdio.writtenToStdout.single.trim()),
          equals(const <String, Object?>{'stopped': true}),
        );
      });

      test(
        'widget-preview stop with --dtd-url leaves non-matching session.json untouched',
        () async {
          final File sessionFile = sessionFileForProject();
          writeSampleSession(pid: 5154);

          final (:List<int> killedPids, :_PidTrackingFakeProcessManager processManager) =
              createPidTrackingPm();
          var shutdownCalled = false;
          final FakeCliDartToolingDaemon otherDtd = createSingleServiceDtd(
            info: createServiceInfo(dtdUri: kDtdWsUri2),
            onShutdown: () async {
              shutdownCalled = true;
            },
          );
          final int exitCode = await runSubcommand(
            args: const <String>['--dtd-url=$kDtdWsUri2', '--machine'],
            client: createClient(
              processManager: processManager,
              dtdConnector: (_) async => otherDtd,
            ),
            machine: true,
            subcommandName: WidgetPreviewStopCommand.kStop,
          );
          expect(exitCode, 0);
          expect(shutdownCalled, isTrue);
          expect(killedPids, isEmpty);
          expect(sessionFile, exists);
          expect(
            jsonDecode(fakeStdio.writtenToStdout.single.trim()),
            equals(const <String, Object?>{'stopped': true}),
          );
        },
      );
    });
  });
}

class _FakeDtdLauncher extends Fake implements DtdLauncher {
  _FakeDtdLauncher(this.uri);

  final Uri uri;
  bool disposed = false;

  @override
  Future<Uri> launch() async => uri;

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _StubbornExitProcess extends FakeProcess {
  _StubbornExitProcess({required this._exitCompleter, required List<int> stdoutBytes})
    : super(completer: _exitCompleter, stdout: stdoutBytes);

  final Completer<void> _exitCompleter;
  bool exited = false;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    super.kill(signal);
    if (signal == io.ProcessSignal.sigkill && !_exitCompleter.isCompleted) {
      exited = true;
      _exitCompleter.complete();
    }
    return true;
  }
}

class _PidTrackingFakeProcessManager extends Fake implements ProcessManager {
  _PidTrackingFakeProcessManager({required List<FakeCommand> commands, required this.onKillPid})
    : base = FakeProcessManager.list(commands);

  final FakeProcessManager base;
  final bool Function(int pid, io.ProcessSignal signal) onKillPid;

  @override
  bool canRun(Object? executable, {String? workingDirectory}) =>
      base.canRun(executable, workingDirectory: workingDirectory);

  @override
  Future<io.Process> start(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    io.ProcessStartMode mode = io.ProcessStartMode.normal,
  }) => base.start(
    command,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    runInShell: runInShell,
    mode: mode,
  );

  @override
  Future<io.ProcessResult> run(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = io.systemEncoding,
    Encoding? stderrEncoding = io.systemEncoding,
  }) => base.run(
    command,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    runInShell: runInShell,
    stdoutEncoding: stdoutEncoding,
    stderrEncoding: stderrEncoding,
  );

  @override
  bool killPid(int pid, [io.ProcessSignal signal = io.ProcessSignal.sigterm]) =>
      onKillPid(pid, signal);
}

class _FakeAnalysisServer extends Fake implements AnalysisServer {
  _FakeAnalysisServer({this.disposeError});

  final Exception? disposeError;
  bool disposed = false;

  @override
  Future<void> start() async {}

  @override
  Future<void> connectToDtd({required Uri dtdUri}) async {}

  @override
  Future<bool?> dispose() async {
    disposed = true;
    if (disposeError case final Exception error) {
      throw error;
    }
    return true;
  }

  @override
  Future<void> waitForAnalysis({Duration delay = const Duration(milliseconds: 100)}) async {}
}

class _ExclusiveCreateFileSystem extends ForwardingFileSystem {
  _ExclusiveCreateFileSystem(super.delegate);

  final exclusiveCreatedPaths = <String>[];

  @override
  File file(Object? path) => _ExclusiveCreateFile(this, delegate.file(path));
}

class _ExclusiveCreateFile extends ForwardingFileSystemEntity<File, io.File> with ForwardingFile {
  _ExclusiveCreateFile(this.fileSystem, this.delegate);

  @override
  final _ExclusiveCreateFileSystem fileSystem;

  @override
  final io.File delegate;

  @override
  File wrapFile(io.File delegate) => _ExclusiveCreateFile(fileSystem, delegate);

  @override
  Directory wrapDirectory(io.Directory delegate) => fileSystem.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => fileSystem.link(delegate.path);

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    if (exclusive) {
      if (delegate.existsSync()) {
        throw io.PathExistsException(
          delegate.path,
          const io.OSError('File exists', _kPosixEexist),
          'Creation failed',
        );
      }
      fileSystem.exclusiveCreatedPaths.add(delegate.path);
    }
    return wrapFile(await delegate.create(recursive: recursive, exclusive: exclusive));
  }
}
