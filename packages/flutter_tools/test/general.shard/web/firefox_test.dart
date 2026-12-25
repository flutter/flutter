// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/test/flutter_web_platform.dart';
import 'package:flutter_tools/src/test/runner.dart';
import 'package:flutter_tools/src/test/test_wrapper.dart';
import 'package:flutter_tools/src/test/web_test_compiler.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/firefox.dart';
import 'package:flutter_tools/src/web/memory_fs.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;

final _kFirefoxProfilePattern = RegExp(r'flutter_tools_firefox_profile\.');

const _kXvfbCommand = <String>[
  'Xvfb',
  '-displayfd',
  '1',
  '-screen',
  '0',
  '1280x800x24',
  '-ac',
  '-nolisten',
  'tcp',
];

class _FakeFlutterTestRunnerContext extends Fake implements FlutterTestRunnerContext {
  _FakeFlutterTestRunnerContext({required this.toolContext});

  @override
  final ToolContext toolContext;

  @override
  Analytics get analytics => const NoOpAnalytics();

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  BotDetector get botDetector => toolContext.botDetector;

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Logger get logger => toolContext.logger;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  Platform get platform => toolContext.platform;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  TemplateRenderer get templateRenderer => const MustacheTemplateRenderer();

  @override
  AnsiTerminal get terminal => toolContext.terminal;
}

class _FakeServer implements shelf.Server {
  _FakeServer({this.closeError});

  final Error? closeError;
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
    if (closeError != null) {
      throw closeError!;
    }
  }

  @override
  void mount(shelf.Handler handler) {}

  @override
  Uri get url => Uri.parse('http://localhost');
}

class _StreamingProcess extends FakeProcess {
  _StreamingProcess({super.pid = 9001});

  final stdoutController = StreamController<List<int>>();
  final stderrController = StreamController<List<int>>();
  final exitCompleter = Completer<int>();
  final killedSignals = <io.ProcessSignal>[];
  void Function(io.ProcessSignal)? onKill;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    killedSignals.add(signal);
    onKill?.call(signal);
    return true;
  }
}

class _RecordingWebTestCompiler extends Fake implements WebTestCompiler {
  List<String>? lastTestFiles;
  String? lastTestOutputDir;
  bool? lastUseWasm;

  @override
  Future<WebMemoryFS> initialize({
    required Directory projectDirectory,
    required String testOutputDir,
    required List<String> testFiles,
    required BuildInfo buildInfo,
    required WebRendererMode webRenderer,
    required bool useWasm,
  }) async {
    lastTestFiles = List<String>.from(testFiles);
    lastTestOutputDir = testOutputDir;
    lastUseWasm = useWasm;
    return WebMemoryFS();
  }
}

class _RecordingTestWrapper implements TestWrapper {
  _RecordingTestWrapper({this.errorToThrow});

  final Error? errorToThrow;
  List<String>? lastArgs;
  List<Runtime>? registeredRuntimes;
  PlatformPlugin? createdPlatform;

  FutureOr<PlatformPlugin> Function()? _platformFactory;

  @override
  void registerPlatformPlugin(
    Iterable<Runtime> runtimes,
    FutureOr<PlatformPlugin> Function() platforms,
  ) {
    registeredRuntimes = List<Runtime>.from(runtimes);
    _platformFactory = platforms;
  }

  @override
  Future<void> main(List<String> args) async {
    lastArgs = List<String>.from(args);
    if (_platformFactory != null) {
      createdPlatform = await _platformFactory!();
    }
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
  }
}

_StreamingProcess _createXvfbProcess({int pid = 1001, bool exitOnKill = true}) {
  final process = _StreamingProcess(pid: pid);
  if (exitOnKill) {
    process.onKill = (_) {
      if (!process.exitCompleter.isCompleted) {
        process.exitCompleter.complete(0);
      }
    };
  }
  return process;
}

void main() {
  group('findFirefoxExecutable', () {
    test('respects FIREFOX_EXECUTABLE environment variable', () {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();
      final platform = FakePlatform(
        environment: <String, String>{kFirefoxEnvironment: '/custom/firefox'},
      );

      expect(findFirefoxExecutable(platform, fs, processManager), '/custom/firefox');
    });

    test('defaults to platform-specific executable when unset', () {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();

      expect(findFirefoxExecutable(FakePlatform(), fs, processManager), kLinuxFirefoxExecutable);
      expect(
        findFirefoxExecutable(FakePlatform(operatingSystem: 'macos'), fs, processManager),
        kMacOSFirefoxExecutable,
      );
    });

    test('resolves Windows installation prefixes and falls back to current directory', () {
      final fs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final processManager = FakeProcessManager.empty();
      final String programFilesExe = fs.path.join(r'C:\Program Files', kWindowsFirefoxExecutable);
      fs.file(programFilesExe).createSync(recursive: true);

      final windowsPlatform = FakePlatform(
        operatingSystem: 'windows',
        environment: const <String, String>{
          'LOCALAPPDATA': r'C:\Users\dev\AppData\Local',
          'PROGRAMFILES': r'C:\Program Files',
          'PROGRAMFILES(X86)': r'C:\Program Files (x86)',
        },
      );
      expect(findFirefoxExecutable(windowsPlatform, fs, processManager), programFilesExe);

      final fallbackPlatform = FakePlatform(
        operatingSystem: 'windows',
        environment: const <String, String>{'LOCALAPPDATA': r'C:\Missing'},
      );
      expect(
        findFirefoxExecutable(fallbackPlatform, fs, processManager),
        fs.path.join('.', kWindowsFirefoxExecutable),
      );
    });
  });

  group('FirefoxLauncher and Firefox', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late FakeProcessManager processManager;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      processManager = FakeProcessManager.empty();
    });

    test(
      'preserves GPU and sandbox on local Linux with DISPLAY set and defaults viewport to 800x600',
      () async {
        final exitCompleter = Completer<void>();
        final platform = FakePlatform(
          environment: <String, String>{
            kFirefoxEnvironment: '/opt/firefox/firefox',
            'DISPLAY': ':99',
          },
        );
        processManager.addCommand(
          FakeCommand(
            command: <Pattern>[
              '/opt/firefox/firefox',
              '--profile',
              _kFirefoxProfilePattern,
              '--headless',
              '-width',
              '800',
              '-height',
              '600',
              '-no-remote',
              '-new-instance',
              '--devtools',
              'http://localhost:8080/index.html',
            ],
            environment: const <String, String>{
              kFirefoxEnvironment: '/opt/firefox/firefox',
              'DISPLAY': ':99',
              'MOZ_CRASHREPORTER_DISABLE': '1',
              'LANG': 'en_US.UTF-8',
              'MOZ_HEADLESS': '1',
            },
            completer: exitCompleter,
          ),
        );

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
          webBrowserFlags: const <String>['--devtools'],
        );

        expect(firefox.name, 'Firefox');
        expect(firefox.profileDirectory, exists);
        final File userJs = firefox.profileDirectory.childFile('user.js');
        expect(userJs, exists);
        final String prefs = userJs.readAsStringSync();
        expect(prefs, contains('user_pref("webgl.force-enabled", true);'));
        expect(prefs, isNot(contains('gfx.webrender.software')));
        expect(prefs, isNot(contains('security.sandbox.content.level')));
        expect(prefs, contains('user_pref("intl.accept_languages", "en-US, en");'));
        expect(
          prefs,
          contains('user_pref("network.proxy.no_proxies_on", "localhost, 127.0.0.1, ::1");'),
        );

        exitCompleter.complete();
        await firefox.close();

        expect(firefox.profileDirectory, isNot(exists));
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test(
      'enables Linux container workarounds on bot runs and allows overriding -width/-height',
      () async {
        final exitCompleter = Completer<void>();
        final platform = FakePlatform(
          environment: <String, String>{
            kFirefoxEnvironment: '/opt/firefox/firefox',
            'DISPLAY': ':99',
          },
        );
        processManager.addCommand(
          FakeCommand(
            command: <Pattern>[
              '/opt/firefox/firefox',
              '--profile',
              _kFirefoxProfilePattern,
              '--headless',
              '-no-remote',
              '-new-instance',
              '-width',
              '1024',
              '--height=768',
              'http://localhost:8080/index.html',
            ],
            environment: const <String, String>{
              kFirefoxEnvironment: '/opt/firefox/firefox',
              'DISPLAY': ':99',
              'MOZ_CRASHREPORTER_DISABLE': '1',
              'LANG': 'en_US.UTF-8',
              'MOZ_HEADLESS': '1',
              'LIBGL_ALWAYS_SOFTWARE': '1',
              'MOZ_DISABLE_CONTENT_SANDBOX': '1',
              'MOZ_DISABLE_GPU_SANDBOX': '1',
              'MOZ_DISABLE_RDD_SANDBOX': '1',
              'MOZ_DISABLE_SOCKET_PROCESS_SANDBOX': '1',
            },
            completer: exitCompleter,
          ),
        );

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
          isRunningOnBot: true,
        );
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
          webBrowserFlags: const <String>['-width', '1024', '--height=768'],
        );

        final String prefs = firefox.profileDirectory.childFile('user.js').readAsStringSync();
        expect(prefs, contains('user_pref("gfx.webrender.software", true);'));
        expect(prefs, contains('user_pref("security.sandbox.content.level", 0);'));

        exitCompleter.complete();
        await firefox.close();
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('omits Linux container prefs, --headless, and MOZ_HEADLESS for headed Linux and headless macOS', () async {
      for (final scenario in <({String os, bool headless, String executable})>[
        (os: 'linux', headless: false, executable: '/opt/firefox/firefox'),
        (os: 'macos', headless: true, executable: '/Applications/Firefox'),
      ]) {
        final exitCompleter = Completer<void>();
        final localProcessManager = FakeProcessManager.empty();
        final platform = FakePlatform(
          operatingSystem: scenario.os,
          environment: <String, String>{
            kFirefoxEnvironment: scenario.executable,
            'LANG': 'en_US.UTF-8',
          },
        );
        localProcessManager.addCommand(
          FakeCommand(
            command: <Pattern>[
              scenario.executable,
              '--profile',
              _kFirefoxProfilePattern,
              if (scenario.headless) '--headless',
              '-width',
              '800',
              '-height',
              '600',
              '-no-remote',
              '-new-instance',
              'http://localhost:8080/index.html',
            ],
            environment: <String, String>{
              kFirefoxEnvironment: scenario.executable,
              'LANG': 'en_US.UTF-8',
              'MOZ_CRASHREPORTER_DISABLE': '1',
              if (scenario.headless) 'MOZ_HEADLESS': '1',
            },
            completer: exitCompleter,
          ),
        );

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: localProcessManager,
          logger: logger,
          isRunningOnBot: true,
        );
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: scenario.headless,
        );
        final String prefs = firefox.profileDirectory.childFile('user.js').readAsStringSync();
        expect(prefs, isNot(contains('gfx.webrender.software')));
        expect(prefs, isNot(contains('security.sandbox.content.level')));

        exitCompleter.complete();
        await firefox.close();
        expect(localProcessManager, hasNoRemainingExpectations);
      }
    });

    test('auto-starts Xvfb with container workarounds when DISPLAY is unset on headless Linux and terminates it on close', () async {
      final _StreamingProcess xvfbProcess = _createXvfbProcess();
      final firefoxExit = Completer<void>();
      final platform = FakePlatform(
        environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
      );
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: _kXvfbCommand,
          process: xvfbProcess,
          onRun: (_) {
            xvfbProcess.stdoutController.add(utf8.encode('42\n'));
          },
        ),
        FakeCommand(
          command: <Pattern>[
            '/opt/firefox/firefox',
            '--profile',
            _kFirefoxProfilePattern,
            '--headless',
            '-width',
            '800',
            '-height',
            '600',
            '-no-remote',
            '-new-instance',
            'http://localhost:8080/index.html',
          ],
          environment: const <String, String>{
            kFirefoxEnvironment: '/opt/firefox/firefox',
            'DISPLAY': ':42',
            'MOZ_CRASHREPORTER_DISABLE': '1',
            'LANG': 'en_US.UTF-8',
            'MOZ_HEADLESS': '1',
            'LIBGL_ALWAYS_SOFTWARE': '1',
            'MOZ_DISABLE_CONTENT_SANDBOX': '1',
            'MOZ_DISABLE_GPU_SANDBOX': '1',
            'MOZ_DISABLE_RDD_SANDBOX': '1',
            'MOZ_DISABLE_SOCKET_PROCESS_SANDBOX': '1',
          },
          completer: firefoxExit,
        ),
      ]);

      final launcher = FirefoxLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        logger: logger,
      );
      final Firefox firefox = await launcher.launch(
        'http://localhost:8080/index.html',
        headless: true,
      );

      final String prefs = firefox.profileDirectory.childFile('user.js').readAsStringSync();
      expect(prefs, contains('user_pref("gfx.webrender.software", true);'));
      expect(prefs, contains('user_pref("security.sandbox.content.level", 0);'));

      firefoxExit.complete();
      await firefox.close();

      expect(xvfbProcess.killedSignals, contains(io.ProcessSignal.sigterm));
      expect(processManager, hasNoRemainingExpectations);
      await xvfbProcess.stdoutController.close();
      await xvfbProcess.stderrController.close();
    });

    test(
      'ignores non-numeric Xvfb stdout lines and fails if no valid display integer is emitted',
      () async {
        final _StreamingProcess noisyXvfb = _createXvfbProcess(pid: 1002);
        final firefoxExit = Completer<void>();
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );
        processManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: _kXvfbCommand,
            process: noisyXvfb,
            onRun: (_) {
              noisyXvfb.stdoutController.add(utf8.encode('wrapper notice\n-1\n42\n'));
            },
          ),
          FakeCommand(
            command: <Pattern>[
              '/opt/firefox/firefox',
              '--profile',
              _kFirefoxProfilePattern,
              '--headless',
              '-width',
              '800',
              '-height',
              '600',
              '-no-remote',
              '-new-instance',
              'http://localhost:8080/index.html',
            ],
            environment: const <String, String>{
              kFirefoxEnvironment: '/opt/firefox/firefox',
              'DISPLAY': ':42',
              'MOZ_CRASHREPORTER_DISABLE': '1',
              'LANG': 'en_US.UTF-8',
              'MOZ_HEADLESS': '1',
              'LIBGL_ALWAYS_SOFTWARE': '1',
              'MOZ_DISABLE_CONTENT_SANDBOX': '1',
              'MOZ_DISABLE_GPU_SANDBOX': '1',
              'MOZ_DISABLE_RDD_SANDBOX': '1',
              'MOZ_DISABLE_SOCKET_PROCESS_SANDBOX': '1',
            },
            completer: firefoxExit,
          ),
        ]);

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
        );
        expect(logger.traceText, contains('[XVFB STDOUT]: wrapper notice'));

        firefoxExit.complete();
        await firefox.close();
        await noisyXvfb.stdoutController.close();
        await noisyXvfb.stderrController.close();

        final _StreamingProcess bogusXvfb = _createXvfbProcess(pid: 1003);
        processManager.addCommand(
          FakeCommand(
            command: _kXvfbCommand,
            process: bogusXvfb,
            onRun: (_) {
              bogusXvfb.stdoutController.add(utf8.encode('not-a-display\n'));
              unawaited(bogusXvfb.stdoutController.close());
            },
          ),
        );
        await expectLater(
          () => launcher.launch('http://localhost:8080/index.html', headless: true),
          throwsToolExit(message: 'exited before reporting a display number'),
        );
        expect(processManager, hasNoRemainingExpectations);
        await bogusXvfb.stderrController.close();
      },
    );

    test(
      'aborts _startXvfb early and terminates Xvfb when cancel completes during startup',
      () async {
        final _StreamingProcess xvfbProcess = _createXvfbProcess(pid: 1004);
        final cancelCompleter = Completer<void>();
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );
        processManager.addCommand(FakeCommand(command: _kXvfbCommand, process: xvfbProcess));

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        final Future<Firefox> launchFuture = launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
          cancel: cancelCompleter.future,
        );
        await pumpEventQueue();
        expect(xvfbProcess.killedSignals, isEmpty);

        cancelCompleter.complete();
        await expectLater(launchFuture, throwsStateError);
        expect(xvfbProcess.killedSignals, contains(io.ProcessSignal.sigterm));
        expect(processManager, hasNoRemainingExpectations);
        await xvfbProcess.stdoutController.close();
        await xvfbProcess.stderrController.close();
      },
    );

    test(
      'pre-completed cancel aborts before spawning Xvfb and leaks no uncaught zone errors',
      () async {
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );
        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        final uncaughtErrors = <Object>[];
        Object? caughtError;
        await runZonedGuarded(
          () async {
            try {
              await launcher.launch(
                'http://localhost:8080/index.html',
                headless: true,
                cancel: Future<void>.value(),
              );
            } on Object catch (error) {
              caughtError = error;
            }
            await pumpEventQueue();
          },
          (Object error, StackTrace stackTrace) {
            uncaughtErrors.add(error);
          },
        );

        expect(caughtError, isA<StateError>());
        expect(uncaughtErrors, isEmpty);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('cancel completing while _processManager.start(xvfbArgs) runs terminates Xvfb with no uncaught errors', () async {
      final _StreamingProcess xvfbProcess = _createXvfbProcess(pid: 1005);
      final cancelCompleter = Completer<void>();
      final platform = FakePlatform(
        environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
      );
      processManager.addCommand(
        FakeCommand(
          command: _kXvfbCommand,
          process: xvfbProcess,
          onRun: (_) {
            cancelCompleter.complete();
          },
        ),
      );
      final launcher = FirefoxLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        logger: logger,
      );
      final uncaughtErrors = <Object>[];
      Object? caughtError;
      await runZonedGuarded(
        () async {
          try {
            await launcher.launch(
              'http://localhost:8080/index.html',
              headless: true,
              cancel: cancelCompleter.future,
            );
          } on Object catch (error) {
            caughtError = error;
          }
          await pumpEventQueue();
        },
        (Object error, StackTrace stackTrace) {
          uncaughtErrors.add(error);
        },
      );

      expect(caughtError, isA<StateError>());
      expect(uncaughtErrors, isEmpty);
      expect(xvfbProcess.killedSignals, contains(io.ProcessSignal.sigterm));
      expect(processManager, hasNoRemainingExpectations);
      // stdout/stderr were never subscribed because launch aborted right after
      // start(); avoid awaiting close() on unlistened StreamControllers.
      unawaited(xvfbProcess.stdoutController.close());
      unawaited(xvfbProcess.stderrController.close());
    });

    test('throws ToolExit when DISPLAY is unset on headless Linux and Xvfb is missing', () async {
      final platform = FakePlatform(
        environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
      );
      processManager.excludedExecutables.add('Xvfb');

      final launcher = FirefoxLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        logger: logger,
      );

      await expectLater(
        () => launcher.launch('http://localhost:8080/index.html', headless: true),
        throwsToolExit(message: 'DISPLAY is unset and Xvfb could not be found'),
      );
    });

    test('escalates Xvfb startup timeout to SIGKILL and throws ToolExit', () {
      FakeAsync().run((FakeAsync time) {
        final _StreamingProcess xvfbProcess = _createXvfbProcess(exitOnKill: false);
        xvfbProcess.onKill = (io.ProcessSignal signal) {
          if (signal == io.ProcessSignal.sigkill && !xvfbProcess.exitCompleter.isCompleted) {
            xvfbProcess.exitCompleter.complete(0);
          }
        };
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );
        processManager.addCommand(FakeCommand(command: _kXvfbCommand, process: xvfbProcess));

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        Object? caughtError;
        launcher
            .launch('http://localhost:8080/index.html', headless: true)
            .then<void>((_) {}, onError: (Object error) => caughtError = error);

        // 10s Xvfb startup timeout + 1s SIGTERM grace period -> SIGKILL.
        time.elapse(const Duration(seconds: 12));

        expect(caughtError, isA<ToolExit>());
        expect(xvfbProcess.killedSignals, <io.ProcessSignal>[
          io.ProcessSignal.sigterm,
          io.ProcessSignal.sigkill,
        ]);
        unawaited(xvfbProcess.stdoutController.close());
        unawaited(xvfbProcess.stderrController.close());
      });
    });

    test(
      'cleans up Xvfb and profile on launch failure, profile error, and natural process exit',
      () async {
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );

        // 1. ProcessException launching Firefox closes Xvfb and deletes profile.
        final _StreamingProcess xvfbLaunchFail = _createXvfbProcess(pid: 2001);
        processManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: _kXvfbCommand,
            process: xvfbLaunchFail,
            onRun: (_) => xvfbLaunchFail.stdoutController.add(utf8.encode('51\n')),
          ),
          FakeCommand(
            command: <Pattern>[
              '/opt/firefox/firefox',
              '--profile',
              _kFirefoxProfilePattern,
              '--headless',
              '-width',
              '800',
              '-height',
              '600',
              '-no-remote',
              '-new-instance',
              'http://localhost:8080/index.html',
            ],
            exception: const ProcessException('/opt/firefox/firefox', <String>[], 'spawn failed'),
          ),
        ]);

        final launcher = FirefoxLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        await expectLater(
          () => launcher.launch('http://localhost:8080/index.html', headless: true),
          throwsToolExit(message: 'Failed to launch Firefox'),
        );
        expect(xvfbLaunchFail.killedSignals, contains(io.ProcessSignal.sigterm));
        expect(fileSystem.systemTempDirectory.listSync(), isEmpty);
        await xvfbLaunchFail.stdoutController.close();
        await xvfbLaunchFail.stderrController.close();

        // 2. FileSystemException creating profile closes already-started Xvfb.
        final _StreamingProcess xvfbProfileFail = _createXvfbProcess(pid: 2002);
        final failCreateFs = MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (operation == FileSystemOp.create) {
              throw const FileSystemException('Disk full');
            }
          },
        );
        final profileFailProcessManager = FakeProcessManager.list(<FakeCommand>[
          FakeCommand(
            command: _kXvfbCommand,
            process: xvfbProfileFail,
            onRun: (_) => xvfbProfileFail.stdoutController.add(utf8.encode('52\n')),
          ),
        ]);
        final profileFailLauncher = FirefoxLauncher(
          fileSystem: failCreateFs,
          platform: platform,
          processManager: profileFailProcessManager,
          logger: logger,
        );
        await expectLater(
          () => profileFailLauncher.launch('http://localhost:8080/index.html', headless: true),
          throwsToolExit(message: 'Disk full'),
        );
        expect(xvfbProfileFail.killedSignals, contains(io.ProcessSignal.sigterm));
        await xvfbProfileFail.stdoutController.close();
        await xvfbProfileFail.stderrController.close();

        // 3. Natural Firefox exit closes Xvfb and deletes profile without close().
        final _StreamingProcess xvfbNaturalExit = _createXvfbProcess(pid: 2003);
        final naturalExit = Completer<void>();
        processManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: _kXvfbCommand,
            process: xvfbNaturalExit,
            onRun: (_) => xvfbNaturalExit.stdoutController.add(utf8.encode('53\n')),
          ),
          FakeCommand(
            command: <Pattern>[
              '/opt/firefox/firefox',
              '--profile',
              _kFirefoxProfilePattern,
              '--headless',
              '-width',
              '800',
              '-height',
              '600',
              '-no-remote',
              '-new-instance',
              'http://localhost:8080/index.html',
            ],
            completer: naturalExit,
          ),
        ]);
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
        );
        expect(firefox.profileDirectory, exists);
        naturalExit.complete();
        await firefox.onExit;
        await pumpEventQueue();
        expect(xvfbNaturalExit.killedSignals, contains(io.ProcessSignal.sigterm));
        expect(firefox.profileDirectory, isNot(exists));
        await xvfbNaturalExit.stdoutController.close();
        await xvfbNaturalExit.stderrController.close();
      },
    );

    test('rethrows non-Exception Error after cleaning up Xvfb and profile instead of masking as ToolExit', () async {
      final _StreamingProcess xvfbProcess = _createXvfbProcess(pid: 2004);
      final platform = FakePlatform(
        environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
      );
      // Only register Xvfb so FakeProcessManager throws TestFailure on Firefox start.
      processManager.addCommand(
        FakeCommand(
          command: _kXvfbCommand,
          process: xvfbProcess,
          onRun: (_) => xvfbProcess.stdoutController.add(utf8.encode('54\n')),
        ),
      );

      final launcher = FirefoxLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        logger: logger,
      );
      await expectLater(
        () => launcher.launch('http://localhost:8080/index.html', headless: true),
        throwsA(isA<TestFailure>()),
      );
      expect(xvfbProcess.killedSignals, contains(io.ProcessSignal.sigterm));
      expect(fileSystem.systemTempDirectory.listSync(), isEmpty);
      await xvfbProcess.stdoutController.close();
      await xvfbProcess.stderrController.close();
    });

    test('catches ErrorHandlingFileSystem Windows lock errors during profile deletion and only attempts deletion once', () async {
      overrideWindowsRetryBackoffs = const <Duration>[];
      addTearDown(() => overrideWindowsRetryBackoffs = null);

      var deleteAttempts = 0;
      final delegateFs = MemoryFileSystem.test(
        style: FileSystemStyle.windows,
        opHandle: (String context, FileSystemOp operation) {
          if (operation == FileSystemOp.delete) {
            deleteAttempts++;
            throw FileSystemException(
              'Sharing violation',
              context,
              const io.OSError('Sharing violation', kSystemCodeSharingViolation),
            );
          }
        },
      );
      final windowsPlatform = FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{kFirefoxEnvironment: r'C:\firefox\firefox.exe'},
      );
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: delegateFs,
        platform: windowsPlatform,
      );
      final process = _StreamingProcess();
      process.onKill = (_) {
        if (!process.exitCompleter.isCompleted) {
          process.exitCompleter.complete(0);
        }
      };
      processManager.addCommand(
        FakeCommand(
          command: <Pattern>[
            r'C:\firefox\firefox.exe',
            '--profile',
            _kFirefoxProfilePattern,
            '--headless',
            '-width',
            '800',
            '-height',
            '600',
            '-no-remote',
            '-new-instance',
            'http://localhost:8080/index.html',
          ],
          process: process,
        ),
      );

      final launcher = FirefoxLauncher(
        fileSystem: errorHandlingFs,
        platform: windowsPlatform,
        processManager: processManager,
        logger: logger,
      );
      final Firefox firefox = await launcher.launch(
        'http://localhost:8080/index.html',
        headless: true,
      );

      await firefox.close();
      await pumpEventQueue();

      expect(deleteAttempts, 1);
      expect(logger.traceText, contains('Failed to delete temporary Firefox profile directory'));
      await process.stdoutController.close();
      await process.stderrController.close();
    });

    test(
      'tolerates malformed UTF-8 output and preserves shutdown stderr emitted before exit',
      () async {
        final Directory profileDir = fileSystem.systemTempDirectory.createTempSync('ff.');
        final process = _StreamingProcess();
        process.onKill = (_) {
          // Emit malformed UTF-8 and shutdown diagnostic after SIGTERM before exiting.
          process.stderrController.add(<int>[0xff, 0xfe, ...utf8.encode(' shutdown warning\n')]);
          if (!process.exitCompleter.isCompleted) {
            process.exitCompleter.complete(0);
          }
        };
        final firefox = Firefox(process: process, profileDirectory: profileDir, logger: logger);

        process.stdoutController.add(<int>[0xff, ...utf8.encode(' stdout line\n')]);
        await pumpEventQueue();
        await firefox.close();
        await pumpEventQueue();

        expect(logger.traceText, contains('stdout line'));
        expect(logger.traceText, contains('shutdown warning'));
        await process.stdoutController.close();
        await process.stderrController.close();
      },
    );

    test('escalates from SIGTERM to SIGKILL if Firefox does not exit promptly', () {
      FakeAsync().run((FakeAsync time) {
        final Directory profileDir = fileSystem.systemTempDirectory.createTempSync('ff.');
        final process = FakeProcess(duration: const Duration(seconds: 7));
        final firefox = Firefox(process: process, profileDirectory: profileDir, logger: logger);

        var closed = false;
        firefox.close().then((_) => closed = true);
        time.elapse(const Duration(seconds: 8));

        expect(closed, isTrue);
        expect(process.signals, <io.ProcessSignal>[
          io.ProcessSignal.sigterm,
          io.ProcessSignal.sigkill,
        ]);
        expect(profileDir, isNot(exists));
      });
    });

    test('LaunchCancelToken.delay cancels pending timer immediately on cancellation', () {
      FakeAsync().run((FakeAsync time) {
        final cancelCompleter = Completer<void>();
        var delayCompleted = false;
        LaunchCancelToken.create(cancelCompleter.future).then((LaunchCancelToken token) {
          token.delay(const Duration(seconds: 30)).then((_) => delayCompleted = true);
        });

        time.flushMicrotasks();
        expect(delayCompleted, isFalse);
        expect(time.pendingTimers, hasLength(1));

        cancelCompleter.complete();
        time.flushMicrotasks();

        expect(delayCompleted, isTrue);
        expect(time.pendingTimers, isEmpty);
      });
    });
  });

  group('matchesWebSuitePlatform and FlutterTestRunner web path', () {
    test(
      'webSuitePlatform maps injected Platform OS, inGoogle, and supported compiler accurately',
      () {
        final SuitePlatform linuxWasm = webSuitePlatform(
          Runtime.firefox,
          platform: FakePlatform(version: '3.13.0 (stable)'),
          useWasm: true,
        );
        expect(linuxWasm.runtime, Runtime.firefox);
        expect(linuxWasm.compiler, Compiler.dart2wasm);
        expect(linuxWasm.os.identifier, 'linux');
        expect(linuxWasm.inGoogle, isFalse);

        final SuitePlatform macJs = webSuitePlatform(
          Runtime.chrome,
          platform: FakePlatform(operatingSystem: 'macos', version: '3.13.0 (google3)'),
          useWasm: false,
        );
        expect(macJs.runtime, Runtime.chrome);
        expect(macJs.compiler, Compiler.dart2js);
        expect(macJs.os.identifier, 'mac-os');
        expect(macJs.inGoogle, isTrue);

        final SuitePlatform windowsJs = webSuitePlatform(
          Runtime.firefox,
          platform: FakePlatform(operatingSystem: 'windows'),
          useWasm: false,
        );
        expect(windowsJs.os.identifier, 'windows');
        expect(windowsJs.os.isPosix, isFalse);

        final SuitePlatform unknownOs = webSuitePlatform(
          Runtime.firefox,
          platform: FakePlatform(operatingSystem: 'fuchsia'),
          useWasm: false,
        );
        expect(unknownOs.os.identifier, 'none');

        // Runtimes that do not support dart2wasm fall back to their default compiler.
        final SuitePlatform safariWasm = webSuitePlatform(
          Runtime.safari,
          platform: FakePlatform(operatingSystem: 'macos'),
          useWasm: true,
        );
        expect(safariWasm.compiler, Compiler.dart2js);
      },
    );

    test('filters @TestOn selectors accurately for Firefox and Chrome', () {
      final fs = MemoryFileSystem.test();
      final File vmOnlyTest = fs.file('vm_only_test.dart')
        ..writeAsStringSync("@TestOn('!browser')\nlibrary;\nvoid main() {}\n");
      final File browserTest = fs.file('browser_test.dart')
        ..writeAsStringSync("@TestOn('browser')\nlibrary;\nvoid main() {}\n");
      final File notFirefoxTest = fs.file('not_firefox_test.dart')
        ..writeAsStringSync("@TestOn('!firefox')\nlibrary;\nvoid main() {}\n");
      final File posixTest = fs.file('posix_test.dart')
        ..writeAsStringSync("@TestOn('posix')\nlibrary;\nvoid main() {}\n");
      final File googleTest = fs.file('google_test.dart')
        ..writeAsStringSync("@TestOn('google')\nlibrary;\nvoid main() {}\n");
      final File plainTest = fs.file('plain_test.dart')..writeAsStringSync('void main() {}\n');

      final SuitePlatform firefoxPlatform = webSuitePlatform(
        Runtime.firefox,
        platform: FakePlatform(),
        useWasm: true,
      );
      final SuitePlatform chromeWindowsPlatform = webSuitePlatform(
        Runtime.chrome,
        platform: FakePlatform(operatingSystem: 'windows', version: '3.13.0 (google3)'),
        useWasm: false,
      );

      expect(matchesWebSuitePlatform(vmOnlyTest, firefoxPlatform), isFalse);
      expect(matchesWebSuitePlatform(vmOnlyTest, chromeWindowsPlatform), isFalse);
      expect(matchesWebSuitePlatform(browserTest, firefoxPlatform), isTrue);
      expect(matchesWebSuitePlatform(browserTest, chromeWindowsPlatform), isTrue);
      expect(matchesWebSuitePlatform(notFirefoxTest, firefoxPlatform), isFalse);
      expect(matchesWebSuitePlatform(notFirefoxTest, chromeWindowsPlatform), isTrue);
      expect(matchesWebSuitePlatform(posixTest, firefoxPlatform), isTrue);
      expect(matchesWebSuitePlatform(posixTest, chromeWindowsPlatform), isFalse);
      expect(matchesWebSuitePlatform(googleTest, firefoxPlatform), isFalse);
      expect(matchesWebSuitePlatform(googleTest, chromeWindowsPlatform), isTrue);
      expect(matchesWebSuitePlatform(plainTest, firefoxPlatform), isTrue);
    });

    test('FlutterTestRunner.runTests selects FirefoxLauncher, forwards --platform/--compiler, deduplicates query URIs, filters @TestOn, and cleans up', () async {
      final fs = MemoryFileSystem.test();
      final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
      final File vmTest = projectDir.childFile('test/vm_only_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("@TestOn('!browser')\nlibrary;\nvoid main() {}\n");
      final File webTest = projectDir.childFile('test/widget_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
      final Uri webTestQueryOne = webTest.uri.replace(query: 'name=one');
      final Uri webTestQueryTwo = webTest.uri.replace(query: 'name=two');

      final server = _FakeServer();
      final compiler = _RecordingWebTestCompiler();
      final testWrapper = _RecordingTestWrapper();
      final shutdownHooks = FakeShutdownHooks();
      final logger = BufferLogger.test();
      final runner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: logger,
            platform: FakePlatform(),
            processManager: FakeProcessManager.empty(),
            shutdownHooks: shutdownHooks,
          ),
        ),
        webTestCompiler: compiler,
        webServerFactory: () async => server,
        testPackageUri: Uri.parse('file:///test_pkg/'),
      );

      const buildInfo = BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      );
      await runner.runTests(
        testWrapper,
        <Uri>[vmTest.uri, webTestQueryOne, webTestQueryTwo],
        TestExecutionSpecification(
          debuggingOptions: DebuggingOptions.enabled(
            buildInfo,
            platformOptions: const <PlatformDebuggingOptions>[
              WebDebugConfig(
                useWasm: true,
                renderer: WebRendererMode.skwasm,
                browserFlags: <String>['-devtools', '--window-size=1024,768'],
              ),
            ],
          ),
          buildInfo: buildInfo,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          web: true,
          webRuntime: Runtime.firefox,
        ),
      );

      // Pre-filter excluded vm_only_test.dart and deduplicated query-scoped URIs.
      expect(compiler.lastTestFiles, <String>[webTest.path]);
      expect(compiler.lastUseWasm, isTrue);
      expect(testWrapper.registeredRuntimes, <Runtime>[Runtime.firefox]);
      expect(
        testWrapper.lastArgs,
        containsAllInOrder(<String>[
          '--platform=firefox',
          '--compiler=dart2wasm',
          '--',
          vmTest.uri.toString(),
          webTestQueryOne.toString(),
          webTestQueryTwo.toString(),
        ]),
      );
      final createdFirefoxPlatform = testWrapper.createdPlatform! as FlutterWebPlatform;
      expect(createdFirefoxPlatform.browserLauncher, isA<FirefoxLauncher>());
      expect(createdFirefoxPlatform.headless, isTrue);
      expect(createdFirefoxPlatform.webBrowserFlags, <String>[
        '-devtools',
        '--window-size=1024,768',
      ]);
      // Finally block closed webPlatform and deleted tempBuildDir.
      expect(server.closed, isTrue);
      expect(fs.directory(compiler.lastTestOutputDir), isNot(exists));
      expect(shutdownHooks.registeredHooks, isNotEmpty);

      // Chrome JS run selects ChromiumLauncher, omits --compiler=dart2wasm, and cleans up on throw.
      final chromeServer = _FakeServer();
      final chromeCompiler = _RecordingWebTestCompiler();
      final failingWrapper = _RecordingTestWrapper(errorToThrow: StateError('boom'));
      final chromeRunner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: logger,
            platform: FakePlatform(),
            processManager: FakeProcessManager.empty(),
            shutdownHooks: FakeShutdownHooks(),
          ),
        ),
        webTestCompiler: chromeCompiler,
        webServerFactory: () async => chromeServer,
        testPackageUri: Uri.parse('file:///test_pkg/'),
      );

      await expectLater(
        () => chromeRunner.runTests(
          failingWrapper,
          <Uri>[webTest.uri],
          TestExecutionSpecification(
            debuggingOptions: DebuggingOptions.enabled(buildInfo),
            buildInfo: buildInfo,
            flutterProject: FlutterProject.fromDirectoryTest(projectDir),
            web: true,
            webRuntime: Runtime.chrome,
            webHeadless: false,
          ),
        ),
        throwsStateError,
      );
      expect(failingWrapper.lastArgs, contains('--platform=chrome'));
      expect(failingWrapper.lastArgs, isNot(contains('--compiler=dart2wasm')));
      final createdChromePlatform = failingWrapper.createdPlatform! as FlutterWebPlatform;
      expect(createdChromePlatform.browserLauncher, isA<ChromiumLauncher>());
      expect(createdChromePlatform.headless, isFalse);
      expect(createdChromePlatform.webBrowserFlags, isEmpty);
      expect(chromeServer.closed, isTrue);
      expect(fs.directory(chromeCompiler.lastTestOutputDir), isNot(exists));

      // Unsupported runtimes fail loudly instead of silently falling back to Chrome.
      await expectLater(
        () => chromeRunner.runTests(
          _RecordingTestWrapper(),
          <Uri>[webTest.uri],
          TestExecutionSpecification(
            debuggingOptions: DebuggingOptions.enabled(buildInfo),
            buildInfo: buildInfo,
            flutterProject: FlutterProject.fromDirectoryTest(projectDir),
            web: true,
            webRuntime: Runtime.safari,
          ),
        ),
        throwsUnsupportedError,
      );
    });

    test('FlutterTestRunner.runTests does not mask exit code or test error when Windows temp build dir deletion fails', () async {
      overrideWindowsRetryBackoffs = const <Duration>[];
      addTearDown(() => overrideWindowsRetryBackoffs = null);

      var deleteAttempts = 0;
      final delegateFs = MemoryFileSystem.test(
        style: FileSystemStyle.windows,
        opHandle: (String context, FileSystemOp operation) {
          if (operation == FileSystemOp.delete && context.contains('flutter_test.')) {
            deleteAttempts++;
            throw FileSystemException(
              'Sharing violation',
              context,
              const io.OSError('Sharing violation', kSystemCodeSharingViolation),
            );
          }
        },
      );
      final windowsPlatform = FakePlatform(operatingSystem: 'windows');
      final fs = ErrorHandlingFileSystem(delegate: delegateFs, platform: windowsPlatform);
      final Directory projectDir = fs.directory(r'C:\project')..createSync(recursive: true);
      final File webTest = projectDir.childFile(r'test\widget_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');

      const buildInfo = BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      );

      final logger = BufferLogger.test();
      final shutdownHooks = FakeShutdownHooks();
      final passingRunner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: logger,
            platform: windowsPlatform,
            processManager: FakeProcessManager.empty(),
            shutdownHooks: shutdownHooks,
          ),
        ),
        webTestCompiler: _RecordingWebTestCompiler(),
        webServerFactory: () async => _FakeServer(),
        testPackageUri: Uri.parse('file:///C:/test_pkg/'),
      );

      await passingRunner.runTests(
        _RecordingTestWrapper(),
        <Uri>[webTest.uri],
        TestExecutionSpecification(
          debuggingOptions: DebuggingOptions.enabled(buildInfo),
          buildInfo: buildInfo,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          web: true,
          webRuntime: Runtime.firefox,
        ),
      );
      for (final FutureOr<void> Function() hook in shutdownHooks.registeredHooks) {
        await hook();
      }
      expect(deleteAttempts, 1);
      expect(logger.traceText, contains('Failed to delete temporary web test build directory'));

      // Also ensure a test failure is not masked by ToolExit from finally cleanup.
      final failingRunner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: logger,
            platform: windowsPlatform,
            processManager: FakeProcessManager.empty(),
            shutdownHooks: FakeShutdownHooks(),
          ),
        ),
        webTestCompiler: _RecordingWebTestCompiler(),
        webServerFactory: () async => _FakeServer(),
        testPackageUri: Uri.parse('file:///C:/test_pkg/'),
      );

      await expectLater(
        () => failingRunner.runTests(
          _RecordingTestWrapper(errorToThrow: StateError('boom')),
          <Uri>[webTest.uri],
          TestExecutionSpecification(
            debuggingOptions: DebuggingOptions.enabled(buildInfo),
            buildInfo: buildInfo,
            flutterProject: FlutterProject.fromDirectoryTest(projectDir),
            web: true,
            webRuntime: Runtime.firefox,
          ),
        ),
        throwsStateError,
      );
    });

    test('FlutterTestRunner.runTests deletes tempBuildDir when close throws and closes late-starting platform after shutdown hook', () async {
      final fs = MemoryFileSystem.test();
      final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
      final File webTest = projectDir.childFile('test/widget_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
      const buildInfo = BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      );

      // 1. If webPlatform.close() throws, tempBuildDir is still deleted.
      final throwCompiler = _RecordingWebTestCompiler();
      final throwRunner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: BufferLogger.test(),
            platform: FakePlatform(),
            processManager: FakeProcessManager.empty(),
            shutdownHooks: FakeShutdownHooks(),
          ),
        ),
        webTestCompiler: throwCompiler,
        webServerFactory: () async => _FakeServer(closeError: StateError('server close failed')),
        testPackageUri: Uri.parse('file:///test_pkg/'),
      );

      await expectLater(
        () => throwRunner.runTests(
          _RecordingTestWrapper(),
          <Uri>[webTest.uri],
          TestExecutionSpecification(
            debuggingOptions: DebuggingOptions.enabled(buildInfo),
            buildInfo: buildInfo,
            flutterProject: FlutterProject.fromDirectoryTest(projectDir),
            web: true,
            webRuntime: Runtime.firefox,
          ),
        ),
        throwsStateError,
      );
      expect(fs.directory(throwCompiler.lastTestOutputDir), isNot(exists));

      // 2. If a shutdown hook runs cleanup() while FlutterWebPlatform.start is
      // still awaiting, the late-starting platform is closed immediately.
      final serverCompleter = Completer<shelf.Server>();
      final lateServer = _FakeServer();
      final lateCompiler = _RecordingWebTestCompiler();
      final lateShutdownHooks = FakeShutdownHooks();
      final lateRunner = FlutterTestRunner(
        context: _FakeFlutterTestRunnerContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(fileSystem: fs),
            fs: fs,
            logger: BufferLogger.test(),
            platform: FakePlatform(),
            processManager: FakeProcessManager.empty(),
            shutdownHooks: lateShutdownHooks,
          ),
        ),
        webTestCompiler: lateCompiler,
        webServerFactory: () => serverCompleter.future,
        testPackageUri: Uri.parse('file:///test_pkg/'),
      );

      Object? caughtError;
      final Future<void> runFuture = lateRunner
          .runTests(
            _RecordingTestWrapper(),
            <Uri>[webTest.uri],
            TestExecutionSpecification(
              debuggingOptions: DebuggingOptions.enabled(buildInfo),
              buildInfo: buildInfo,
              flutterProject: FlutterProject.fromDirectoryTest(projectDir),
              web: true,
              webRuntime: Runtime.firefox,
            ),
          )
          .then<void>((_) {}, onError: (Object error) => caughtError = error);

      await pumpEventQueue();
      expect(lateShutdownHooks.registeredHooks, isNotEmpty);
      for (final FutureOr<void> Function() hook in lateShutdownHooks.registeredHooks) {
        await hook();
      }
      expect(fs.directory(lateCompiler.lastTestOutputDir), isNot(exists));

      serverCompleter.complete(lateServer);
      await runFuture;
      expect(lateServer.closed, isTrue);
      expect(caughtError, isA<StateError>());
    });
  });
}
