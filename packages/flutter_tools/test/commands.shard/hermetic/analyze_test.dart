// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/analyze.dart';
import 'package:flutter_tools/src/commands/analyze_base.dart';
import 'package:flutter_tools/src/project_validator.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;
import '../../src/test_flutter_command_runner.dart';
import 'analysis_server_mock.dart';

const _kFlutterRoot = '/data/flutter';
const SIGABRT = -6;

void main() {
  test('analyze generate correct errors message', () async {
    expect(
      AnalyzeBase.generateErrorsMessage(issueCount: 0, seconds: '0.1'),
      'No issues found! (ran in 0.1s)',
    );

    expect(
      AnalyzeBase.generateErrorsMessage(issueCount: 3, issueDiff: 2, files: 1, seconds: '0.1'),
      '3 issues found. (2 new) • analyzed 1 file (ran in 0.1s)',
    );
  });

  group('analyze command', () {
    late FileSystem fileSystem;
    late Platform platform;
    late BufferLogger logger;
    late FakeProcessManager processManager;
    late _TestAnalyzeCommandContext commandContext;
    late AnalyzeCommand command;
    late CommandRunner<void> runner;

    setUpAll(() {
      Cache.disableLocking();
    });

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      platform = FakePlatform();
      logger = BufferLogger.test();
      processManager = FakeProcessManager.empty();
      // Setup repo roots
      const homePath = '/home/user/flutter';
      commandContext = _TestAnalyzeCommandContext(
        artifacts: Artifacts.test(),
        cache: FakeCache(fileSystem: fileSystem, flutterRoot: homePath),
        fs: fileSystem,
        logger: logger,
        platform: platform,
        processManager: processManager,
      );
      command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[],
        suppressAnalytics: true,
        context: commandContext,
      );
      runner = createTestCommandRunner(command);

      for (final dir in <String>['dev', 'examples', 'packages']) {
        fileSystem.directory(homePath).childDirectory(dir).createSync(recursive: true);
      }
    });

    test('SIGABRT throws Exception', () async {
      const stderr = 'Something bad happened!';
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          // artifact paths are from Artifacts.test() and stable
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--suppress-analytics',
          ],
          exitCode: SIGABRT,
          stderr: stderr,
        ),
      ]);
      await expectLater(
        runner.run(<String>['analyze']),
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'description',
            contains('analysis server exited with code $SIGABRT and output:\n[stderr] $stderr'),
          ),
        ),
      );
    });

    test('Analysis server premature exit with 255 throws ToolExit', () async {
      const stderr = 'Fatal error in analyzer';
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--suppress-analytics',
          ],
          exitCode: 255,
          stderr: stderr,
        ),
      ]);
      await expectLater(
        runner.run(<String>['analyze']),
        throwsA(
          isA<ToolExit>()
              .having(
                (ToolExit e) => e.message,
                'message',
                contains('analysis server exited with code 255 and output:\n[stderr] $stderr'),
              )
              .having((ToolExit e) => e.exitCode, 'exitCode', equals(255)),
        ),
      );
    });

    test('--flutter-repo analyzes everything in the flutterRoot', () async {
      final process = MockLspServerProcess();
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          // artifact paths are from Artifacts.test() and stable
          command: const <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--suppress-analytics',
          ],
          process: process,
        ),
      ]);
      await runner.run(<String>['analyze', '--flutter-repo']);

      final Map<String, Object?> request = await process.initializeRequest;
      final params = request['params']! as Map<String, Object?>;
      expect(
        params['workspaceFolders'] as List<Object?>?,
        contains(
          equals(<String, Object?>{
            'name': '/home/user/flutter',
            'uri': 'file:///home/user/flutter/',
          }),
        ),
      );
    });

    test('only the latest diagnostics published for a file are reported', () async {
      final process = MockLspServerProcess();
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: const <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--suppress-analytics',
          ],
          process: process,
        ),
      ]);
      final Uri targetUri = Uri.parse('file:///directoryA/foo');
      await process.runSimulatedAnalysis(diagnosticsFor: targetUri);
      await process.runSimulatedAnalysis(diagnosticsFor: targetUri, diagnosticsCount: 2);

      await expectLater(
        runner.run(<String>['analyze']),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            startsWith('2 issues found.'),
          ),
        ),
      );
    });

    test('--no-plugins passes --no-plugins to language-server', () async {
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--no-plugins',
            '--suppress-analytics',
          ],
          exitCode: 255,
          stderr: 'error',
        ),
      ]);
      await expectLater(runner.run(<String>['analyze', '--no-plugins']), throwsA(isA<ToolExit>()));
    });

    test('--benchmark passes --no-plugins to language-server by default', () async {
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--no-plugins',
            '--suppress-analytics',
          ],
          exitCode: 255,
          stderr: 'error',
        ),
      ]);
      await expectLater(runner.run(<String>['analyze', '--benchmark']), throwsA(isA<ToolExit>()));
    });

    test('--benchmark with --plugins enables plugins', () async {
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            '--plugins',
            '--suppress-analytics',
          ],
          exitCode: 255,
          stderr: 'error',
        ),
      ]);
      await expectLater(
        runner.run(<String>['analyze', '--benchmark', '--plugins']),
        throwsA(isA<ToolExit>()),
      );
    });

    Future<void> expectServerArgs({
      required List<String> analyzeArgs,
      required List<String> expectedServerFlags,
      bool isRunningOnBot = false,
    }) async {
      final localProcessManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'Artifact.engineDartSdkPath/bin/dart',
            'language-server',
            '--dart-sdk',
            'Artifact.engineDartSdkPath',
            '--disable-server-feature-completion',
            '--disable-server-feature-search',
            '--client-id=flutter-analyze',
            '--no-with-fine-dependencies',
            ...expectedServerFlags,
            '--suppress-analytics',
          ],
          exitCode: 255,
          stderr: 'error',
        ),
      ]);
      final localCommand = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          botDetector: FakeBotDetector(isRunningOnBot),
          cache: FakeCache(fileSystem: fileSystem, flutterRoot: '/home/user/flutter'),
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: localProcessManager,
        ),
      );
      final CommandRunner<void> localRunner = createTestCommandRunner(localCommand);
      await expectLater(
        localRunner.run(<String>['analyze', ...analyzeArgs]),
        throwsA(isA<ToolExit>()),
      );
      expect(localProcessManager, hasNoRemainingExpectations);
    }

    test('--plugins passes --plugins to language-server', () async {
      await expectServerArgs(
        analyzeArgs: <String>['--plugins'],
        expectedServerFlags: <String>['--plugins'],
      );
    });

    test('plugin trust flags pass expected flags to language-server', () async {
      await expectServerArgs(
        analyzeArgs: <String>['--trust-plugins'],
        expectedServerFlags: <String>['--trust-plugins'],
      );
      await expectServerArgs(
        analyzeArgs: <String>['--always-trust-plugins'],
        expectedServerFlags: <String>['--always-trust-plugins'],
      );
      await expectServerArgs(
        analyzeArgs: <String>['--never-trust-plugins'],
        expectedServerFlags: <String>['--never-trust-plugins'],
      );
    });

    test('plugin trust flags are mutually exclusive', () async {
      for (final args in const <List<String>>[
        <String>['--trust-plugins', '--always-trust-plugins'],
        <String>['--trust-plugins', '--never-trust-plugins'],
        <String>['--always-trust-plugins', '--never-trust-plugins'],
        <String>['--trust-plugins', '--always-trust-plugins', '--never-trust-plugins'],
      ]) {
        await expectLater(
          runner.run(<String>['analyze', ...args]),
          throwsToolExit(
            message:
                'Cannot specify more than one of "--trust-plugins", '
                '"--always-trust-plugins", and "--never-trust-plugins".',
          ),
        );
      }
      expect(processManager, hasNoRemainingExpectations);
    });

    test('plugin trust flags are not negatable', () async {
      for (final flag in const <String>[
        '--no-trust-plugins',
        '--no-always-trust-plugins',
        '--no-never-trust-plugins',
      ]) {
        await expectLater(runner.run(<String>['analyze', flag]), throwsA(isA<UsageException>()));
      }
    });

    test('enables plugins by default when running on a bot', () async {
      await expectServerArgs(
        analyzeArgs: const <String>[],
        expectedServerFlags: <String>['--plugins'],
        isRunningOnBot: true,
      );
      await expectServerArgs(
        analyzeArgs: <String>['--no-plugins'],
        expectedServerFlags: <String>['--no-plugins'],
        isRunningOnBot: true,
      );
      await expectServerArgs(
        analyzeArgs: <String>['--benchmark'],
        expectedServerFlags: <String>['--no-plugins'],
        isRunningOnBot: true,
      );
      await expectServerArgs(
        analyzeArgs: <String>['--never-trust-plugins'],
        expectedServerFlags: <String>['--never-trust-plugins'],
        isRunningOnBot: true,
      );
      await expectServerArgs(
        analyzeArgs: <String>['--trust-plugins'],
        expectedServerFlags: <String>['--plugins', '--trust-plugins'],
        isRunningOnBot: true,
      );
      await expectServerArgs(
        analyzeArgs: <String>['--always-trust-plugins'],
        expectedServerFlags: <String>['--plugins', '--always-trust-plugins'],
        isRunningOnBot: true,
      );
    });
  });

  test('analyze inRepo', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.directory(_kFlutterRoot).createSync(recursive: true);
    final Directory tempDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_analysis_test.',
    );

    // Absolute paths
    expect(inRepo(<String>[tempDir.path], fileSystem, _kFlutterRoot), isFalse);
    expect(
      inRepo(<String>[fileSystem.path.join(tempDir.path, 'foo')], fileSystem, _kFlutterRoot),
      isFalse,
    );
    expect(inRepo(<String>[_kFlutterRoot], fileSystem, _kFlutterRoot), isTrue);
    expect(
      inRepo(<String>[fileSystem.path.join(_kFlutterRoot, 'foo')], fileSystem, _kFlutterRoot),
      isTrue,
    );

    // Relative paths
    fileSystem.currentDirectory = _kFlutterRoot;
    expect(inRepo(<String>['.'], fileSystem, _kFlutterRoot), isTrue);
    expect(inRepo(<String>['foo'], fileSystem, _kFlutterRoot), isTrue);
    fileSystem.currentDirectory = tempDir.path;
    expect(inRepo(<String>['.'], fileSystem, _kFlutterRoot), isFalse);
    expect(inRepo(<String>['foo'], fileSystem, _kFlutterRoot), isFalse);

    // Ensure no exceptions
    inRepo(null, fileSystem, _kFlutterRoot);
    inRepo(<String>[], fileSystem, _kFlutterRoot);
  });
}

bool inRepo(List<String>? fileList, FileSystem fileSystem, String flutterRoot) {
  if (fileList == null || fileList.isEmpty) {
    fileList = <String>[fileSystem.path.current];
  }
  final String root = fileSystem.path.normalize(fileSystem.path.absolute(flutterRoot));
  final String prefix = root + fileSystem.path.separator;
  for (String file in fileList) {
    file = fileSystem.path.normalize(fileSystem.path.absolute(file));
    if (file == root || file.startsWith(prefix)) {
      return true;
    }
  }
  return false;
}

class _TestAnalyzeCommandContext extends TestPubAndToolingCommandContext
    implements AnalyzeCommandContext {
  _TestAnalyzeCommandContext({
    this._artifacts,
    this._botDetector,
    this._processManager,
    super.cache,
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
