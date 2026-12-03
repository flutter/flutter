// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: missing_whitespace_between_adjacent_strings

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/analyze.dart';
import 'package:flutter_tools/src/dart/analysis.dart';
import 'package:flutter_tools/src/project_validator.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';
import 'analysis_server_mock.dart';

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  late Directory tempDir;
  late FileSystem fileSystem;
  late Platform platform;
  late AnsiTerminal terminal;
  late BufferLogger logger;

  setUp(() {
    fileSystem = MemoryFileSystem.test(
      style: const LocalPlatform().isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
    );
    platform = const LocalPlatform();
    terminal = AnsiTerminal(platform: platform, stdio: Stdio());
    logger = BufferLogger(outputPreferences: OutputPreferences.test(), terminal: terminal);
    tempDir = fileSystem.systemTempDirectory.createTempSync('flutter_analysis_test.');
  });

  tearDown(() {
    tryToDelete(tempDir);
  });

  void createSampleProject(Directory directory, {bool brokenCode = false}) {
    final File pubspecFile = directory.fileSystem.file(
      directory.fileSystem.path.join(directory.path, 'pubspec.yaml'),
    );
    pubspecFile.writeAsStringSync('''
  name: foo_project
  environment:
    sdk: ^3.7.0-0
  ''');

    final File dartFile = directory.fileSystem.file(
      directory.fileSystem.path.join(directory.path, 'lib', 'main.dart'),
    );
    dartFile.parent.createSync();
    dartFile.writeAsStringSync('''
  void main() {
    print('hello world');
    ${brokenCode ? 'prints("hello world");' : ''}
  }
  ''');
  }

  test('AnalysisServer success', () async {
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_analysis_test.',
    );
    createSampleProject(tempDir);

    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final server = AnalysisServer(
      'Artifact.engineDartSdkPath',
      <String>[tempDir.path],
      context: _TestAnalysisServerContext(
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
        terminal: terminal,
      ),
      suppressAnalytics: true,
    );

    var errorCount = 0;
    server.onErrors.listen((FileAnalysisErrors errors) => errorCount += errors.errors.length);

    await server.start();
    process.triggerSimulatedAnalysis();
    await server.waitForAnalysis();

    expect(errorCount, 0);

    await server.dispose();
    expect(processManager, hasNoRemainingExpectations);
  });

  test(
    'AnalysisServer handles server-initiated requests with same ID as outstanding request',
    () async {
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_analysis_test.',
      );
      createSampleProject(tempDir);

      final process = MockLspServerProcess();
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--suppress-analytics',
          ],
          process: process,
        ),
      ]);

      final server = AnalysisServer(
        'Artifact.engineDartSdkPath',
        <String>[tempDir.path],
        context: _TestAnalysisServerContext(
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(),
          processManager: processManager,
          terminal: terminal,
        ),
        suppressAnalytics: true,
      );

      await server.start();
      // Start simulated analysis so dart/workspace/analysis/complete will wait for it.
      process.startSimulatedAnalysis();

      final analysisCompleteReceived = Completer<int>();
      process.onRequest = (Map<String, Object?> request) {
        if (request['method'] == 'dart/workspace/analysis/complete') {
          analysisCompleteReceived.complete(request['id']! as int);
        }
      };

      // Start waiting for analysis. The client sends dart/workspace/analysis/complete.
      final Future<void> waitFuture = server.waitForAnalysis(delay: Duration.zero);
      final int requestId = await analysisCompleteReceived.future;

      // Simulate server sending a request to the client (e.g. window/workDoneProgress/create)
      // with the same ID while client request is still outstanding.
      process.sendServerRequest('window/workDoneProgress/create', <String, Object?>{
        'token': 'ANALYZING',
      }, id: requestId);

      await pumpEventQueue();

      // Finish simulated analysis, allowing the server to respond to client request.
      process.endSimulatedAnalysis();

      // The client's waitForAnalysis future should complete successfully and not fail
      // due to the server's request being mistaken for a response.
      await expectLater(waitFuture, completes);

      await server.dispose();
      expect(processManager, hasNoRemainingExpectations);
    },
  );

  test(
    'AnalysisServer does not throw when progress notifications arrive during or after dispose',
    () async {
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_analysis_test.',
      );
      createSampleProject(tempDir);

      final process = MockLspServerProcess();
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--suppress-analytics',
          ],
          process: process,
        ),
      ]);

      final server = AnalysisServer(
        'Artifact.engineDartSdkPath',
        <String>[tempDir.path],
        context: _TestAnalysisServerContext(
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(),
          processManager: processManager,
          terminal: terminal,
        ),
        suppressAnalytics: true,
      );

      final analyzingEvents = <bool>[];
      server.onAnalyzing.listen(analyzingEvents.add);

      await server.start();

      // Queue a progress notification immediately before calling dispose(), and
      // send another progress notification after dispose() completes.
      process.startSimulatedAnalysis();
      await server.dispose();
      process.endSimulatedAnalysis();
      await pumpEventQueue();

      expect(analyzingEvents, isEmpty);
      expect(processManager, hasNoRemainingExpectations);
    },
  );

  test('AnalysisServer handles non-ASCII project path', () async {
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_analysis_test_’_dir.',
    );
    createSampleProject(tempDir);

    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final server = AnalysisServer(
      'Artifact.engineDartSdkPath',
      <String>[tempDir.path],
      context: _TestAnalysisServerContext(
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
        terminal: terminal,
      ),
      suppressAnalytics: true,
    );

    var errorCount = 0;
    server.onErrors.listen((FileAnalysisErrors errors) => errorCount += errors.errors.length);

    await server.start();
    process.triggerSimulatedAnalysis();
    await server.waitForAnalysis();

    expect(errorCount, 0);

    await server.dispose();
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AnalysisServer errors', () async {
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_analysis_test.',
    );
    createSampleProject(tempDir, brokenCode: true);

    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final server = AnalysisServer(
      'Artifact.engineDartSdkPath',
      <String>[tempDir.path],
      context: _TestAnalysisServerContext(
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
        terminal: terminal,
      ),
      suppressAnalytics: true,
    );

    var errorCount = 0;
    server.onErrors.listen((FileAnalysisErrors errors) => errorCount += errors.errors.length);

    await server.start();
    process.triggerSimulatedAnalysis(diagnosticsFor: Uri.parse('file:///directoryA/foo'));
    await server.waitForAnalysis();

    expect(errorCount, greaterThan(0));

    await server.dispose();
    expect(processManager, hasNoRemainingExpectations);
  });

  test('Returns no errors when source is error-free', () async {
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_analysis_test.',
    );
    createSampleProject(tempDir);

    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final server = AnalysisServer(
      'Artifact.engineDartSdkPath',
      <String>[tempDir.path],
      context: _TestAnalysisServerContext(
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
        terminal: terminal,
      ),
      suppressAnalytics: true,
    );

    var errorCount = 0;
    server.onErrors.listen((FileAnalysisErrors errors) {
      errorCount += errors.errors.length;
    });
    await server.start();
    process.triggerSimulatedAnalysis();
    await server.waitForAnalysis();
    expect(errorCount, 0);
    await server.dispose();
    expect(processManager, hasNoRemainingExpectations);
  });

  test('Can run AnalysisService without suppressing analytics', () async {
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: const <String>[
          'Artifact.engineDartSdkPath/bin/dart',
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: false,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;

    expect(processManager, hasNoRemainingExpectations);
  });

  test('Can run AnalysisService with customized cache location', () async {
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: const <String>[
          'Artifact.engineDartSdkPath/bin/dart',
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: true,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;

    expect(processManager, hasNoRemainingExpectations);
  });

  test('Can run AnalysisService with customized cache location --watch', () async {
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: true,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;

    // Trigger analysis and diagnostics for an existing file.
    final File targetFile = fileSystem.directory('directoryA').childFile('foo')
      ..createSync(recursive: true);
    final Uri targetUri = fileSystem.path.toUri(targetFile.path);
    process.triggerSimulatedAnalysis(diagnosticsFor: targetUri);

    while (!logger.statusText.contains('analyzed 1 file')) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final String expectedPath = fileSystem.path.join('directoryA', 'foo');
    expect(logger.statusText, contains("warning • It's an error • $expectedPath:100:5 • 500"));
    expect(logger.statusText, contains('1 issue found. (1 new)'));
    expect(logger.errorText, isEmpty);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AnalysisService --watch skips errors from non-files', () async {
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: const <String>[
          'Artifact.engineDartSdkPath/bin/dart',
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: true,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: MemoryFileSystem.test(),
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;

    // Trigger analysis and diagnostics for a non-existing file.
    final File targetFile = fileSystem.directory('directoryA').childFile('foo');
    final Uri targetUri = fileSystem.path.toUri(targetFile.path);
    process.triggerSimulatedAnalysis(diagnosticsFor: targetUri);

    while (!logger.statusText.contains('analyzed 1 file')) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    expect(logger.statusText, contains('No issues found!'));
    expect(logger.errorText, isEmpty);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AnalysisService --watch does not crash when the VM service is enabled', () async {
    // Pretend the VM service was enabled by sending SIGQUIT (CTRL + \) to ensure we don't try to
    // invoke json.decode(...) on the VM service message.
    //
    // Regression test for https://github.com/flutter/flutter/issues/58391.
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: const <String>[
          'Artifact.engineDartSdkPath/bin/dart',
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: true,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: MemoryFileSystem.test(),
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;
    process
      ..triggerVmServiceUriBanner()
      ..triggerSimulatedAnalysis(diagnosticsFor: Uri.parse('file:///directoryA/foo'));

    while (!logger.statusText.contains('analyzed 1 file')) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    expect(logger.statusText, contains('No issues found!'));
    expect(logger.errorText, isEmpty);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AnalysisService --watch handles errors coming and going', () async {
    final process = MockLspServerProcess();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[
          fileSystem.path.join('Artifact.engineDartSdkPath', 'bin', 'dart'),
          'language-server',
          '--dart-sdk',
          'Artifact.engineDartSdkPath',
          '--disable-server-feature-completion',
          '--disable-server-feature-search',
          '--client-id=flutter-analyze',
          '--suppress-analytics',
        ],
        process: process,
      ),
    ]);

    final artifacts = Artifacts.test();
    final command = AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[],
      suppressAnalytics: true,
      context: _TestAnalyzeCommandContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: processManager,
      ),
    );

    final commandRunner = TestFlutterCommandRunner(
      context: TestFlutterCommandRunnerContext.from(command.context),
    );
    commandRunner.addCommand(command);
    unawaited(commandRunner.run(<String>['analyze', '--watch']));
    await process.initializeRequest;

    // Simulate some diagnostics coming and going. The file must exist.
    final File targetFile = fileSystem.directory('directoryA').childFile('foo')
      ..createSync(recursive: true);
    final Uri targetUri = fileSystem.path.toUri(targetFile.path);

    await process.runSimulatedAnalysis(diagnosticsFor: targetUri); // 1 new
    await process.runSimulatedAnalysis(diagnosticsFor: targetUri, diagnosticsCount: 0); // 1 fixed
    await process.runSimulatedAnalysis(diagnosticsFor: targetUri, diagnosticsCount: 2); // 2 new
    await process.runSimulatedAnalysis(diagnosticsFor: targetUri, diagnosticsCount: 0); // 2 fixed

    // Wait for the final line we expect.
    while (!logger.statusText.contains('2 fixed')) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    expect(
      logger.statusText.split('\n'),
      containsAllInOrder([
        contains('1 new'),
        contains('1 fixed'),
        contains('2 new'),
        contains('2 fixed'),
      ]),
    );
    expect(logger.errorText, isEmpty);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AnalysisService --watch forwards plugin trust flags', () async {
    Future<void> expectWatchServerFlags({
      required List<String> analyzeArgs,
      required List<String> expectedFlags,
      bool isRunningOnBot = false,
    }) async {
      final process = MockLspServerProcess();
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            ...expectedFlags,
            '--suppress-analytics',
          ],
          process: process,
        ),
      ]);

      final command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          botDetector: FakeBotDetector(isRunningOnBot),
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: processManager,
        ),
      );

      unawaited(
        createTestCommandRunner(command).run(<String>['analyze', '--watch', ...analyzeArgs]),
      );
      await process.initializeRequest;

      expect(processManager, hasNoRemainingExpectations);
    }

    await expectWatchServerFlags(
      analyzeArgs: <String>['--plugins'],
      expectedFlags: <String>['--plugins'],
    );
    await expectWatchServerFlags(
      analyzeArgs: <String>['--no-plugins'],
      expectedFlags: <String>['--no-plugins'],
    );
    await expectWatchServerFlags(
      analyzeArgs: <String>['--trust-plugins'],
      expectedFlags: <String>['--trust-plugins'],
    );
    await expectWatchServerFlags(
      analyzeArgs: <String>['--always-trust-plugins'],
      expectedFlags: <String>['--always-trust-plugins'],
    );
    await expectWatchServerFlags(
      analyzeArgs: <String>['--never-trust-plugins'],
      expectedFlags: <String>['--never-trust-plugins'],
    );
    await expectWatchServerFlags(
      analyzeArgs: const <String>[],
      expectedFlags: <String>['--plugins'],
      isRunningOnBot: true,
    );
    await expectWatchServerFlags(
      analyzeArgs: <String>['--never-trust-plugins'],
      expectedFlags: <String>['--never-trust-plugins'],
      isRunningOnBot: true,
    );
  });
}

class _TestAnalyzeCommandContext extends TestPubAndToolingCommandContext
    implements AnalyzeCommandContext {
  _TestAnalyzeCommandContext({
    this._artifacts,
    this._botDetector,
    this._processManager,
    super.fs,
    super.logger,
    super.platform,
  });

  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final ProcessManager? _processManager;

  @override
  AndroidBuilder get androidBuilder => throw UnimplementedError('androidBuilder');

  @override
  late final Artifacts artifacts = _artifacts ?? Artifacts.test();

  @override
  late final BotDetector botDetector = _botDetector ?? const FakeBotDetector(false);

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.empty();

  @override
  final ShutdownHooks shutdownHooks = ShutdownHooks();

  @override
  late final AnsiTerminal terminal = AnsiTerminal(platform: platform, stdio: stdio);
}

class _TestAnalysisServerContext implements AnalysisServerContext {
  const _TestAnalysisServerContext({
    required this.fs,
    required this.logger,
    required this.platform,
    required this.processManager,
    required this.terminal,
  });

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  @override
  final AnsiTerminal terminal;
}
