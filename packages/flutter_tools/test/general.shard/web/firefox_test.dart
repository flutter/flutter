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
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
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
import 'package:package_config/package_config.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:stream_channel/stream_channel.dart';
import 'package:test/fake.dart';
import 'package:test_core/backend.dart' show SuiteConfiguration;
import 'package:unified_analytics/unified_analytics.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;

final _kFirefoxProfilePattern = RegExp(r'flutter_tools_firefox_profile\.');

class _TestBrowserLaunchException implements Exception {
  const _TestBrowserLaunchException();
}

class _RecordingWebTestBrowserLauncher implements WebTestBrowserLauncher {
  _RecordingWebTestBrowserLauncher({this.onLaunch});

  final Never Function()? onLaunch;
  String? lastUrl;
  bool? lastHeadless;
  List<String>? lastWebBrowserFlags;
  int launchCount = 0;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
  }) {
    launchCount++;
    lastUrl = url;
    lastHeadless = headless;
    lastWebBrowserFlags = List<String>.from(webBrowserFlags);
    if (onLaunch != null) {
      onLaunch!();
    }
    throw const _TestBrowserLaunchException();
  }
}

class _CloseTrackingBrowser implements WebTestBrowser {
  _CloseTrackingBrowser({this.closeCompleter, this.closeError});

  final Completer<void>? closeCompleter;
  final Error? closeError;
  final _exitCompleter = Completer<int>();
  bool closed = false;

  @override
  String get name => 'Firefox';

  @override
  int? get pid => 4242;

  @override
  Future<int> get onExit => _exitCompleter.future;

  @override
  Uri? get remoteDebuggerUrl => null;

  @override
  Future<void> close() async {
    closed = true;
    if (closeCompleter != null) {
      await closeCompleter!.future;
    }
    if (closeError != null) {
      throw closeError!;
    }
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(0);
    }
  }
}

class _FixedBrowserLauncher implements WebTestBrowserLauncher {
  _FixedBrowserLauncher(this.browser);

  final WebTestBrowser browser;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
  }) async => browser;
}

class _FakeServer implements shelf.Server {
  shelf.Handler? mountedHandler;
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  void mount(shelf.Handler handler) {
    mountedHandler = handler;
  }

  @override
  Uri get url => Uri.parse('http://localhost');
}

class _FakeWebSocketSink implements WebSocketSink {
  _FakeWebSocketSink(this._sink);

  final StreamSink<Object?> _sink;
  bool closed = false;

  @override
  void add(Object? data) => _sink.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) => _sink.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<Object?> stream) => _sink.addStream(stream);

  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closed = true;
    return _sink.close();
  }

  @override
  Future<void> get done => _sink.done;
}

class _FakeWebSocketChannel extends StreamChannelMixin<Object?> implements WebSocketChannel {
  _FakeWebSocketChannel(this.controller) : sink = _FakeWebSocketSink(controller.foreign.sink);

  final StreamChannelController<Object?> controller;

  @override
  Stream<Object?> get stream => controller.foreign.stream;

  @override
  final _FakeWebSocketSink sink;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;

  @override
  Future<void> get ready async {}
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

    test('creates isolated user.js with headless Linux workarounds, passes flags, preserves DISPLAY, and deletes profile on close', () async {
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
            '1280',
            '-height',
            '800',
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
      expect(prefs, contains('user_pref("gfx.webrender.software", true);'));
      expect(prefs, contains('user_pref("security.sandbox.content.level", 0);'));
      expect(prefs, contains('user_pref("intl.accept_languages", "en-US, en");'));
      expect(
        prefs,
        contains('user_pref("network.proxy.no_proxies_on", "localhost, 127.0.0.1, ::1");'),
      );

      exitCompleter.complete();
      await firefox.close();

      expect(firefox.profileDirectory, isNot(exists));
      expect(processManager, hasNoRemainingExpectations);
    });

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
              '1280',
              '-height',
              '800',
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

    test(
      'auto-starts Xvfb when DISPLAY is unset on headless Linux and terminates it on close',
      () async {
        final xvfbProcess = _StreamingProcess(pid: 1001);
        xvfbProcess.onKill = (_) {
          if (!xvfbProcess.exitCompleter.isCompleted) {
            xvfbProcess.exitCompleter.complete(0);
          }
        };
        final firefoxExit = Completer<void>();
        final platform = FakePlatform(
          environment: <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        );
        processManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: const <String>[
              'Xvfb',
              '-displayfd',
              '1',
              '-screen',
              '0',
              '1280x800x24',
              '-ac',
              '-nolisten',
              'tcp',
            ],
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
              '1280',
              '-height',
              '800',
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

        firefoxExit.complete();
        await firefox.close();

        expect(xvfbProcess.killedSignals, contains(io.ProcessSignal.sigterm));
        expect(processManager, hasNoRemainingExpectations);
        await xvfbProcess.stdoutController.close();
        await xvfbProcess.stderrController.close();
      },
    );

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

    test('cleans up profile and Xvfb on launch failure and natural process exit', () async {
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
            '1280',
            '-height',
            '800',
            '-no-remote',
            '-new-instance',
            'http://localhost:8080/index.html',
          ],
          exception: const ProcessException('/opt/firefox/firefox', <String>[], 'spawn failed'),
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
        throwsToolExit(message: 'Failed to launch Firefox'),
      );
      expect(fileSystem.systemTempDirectory.listSync(), isEmpty);

      // Natural exit cleans up profile directory without close() being called.
      final naturalExit = Completer<void>();
      processManager.addCommand(
        FakeCommand(
          command: <Pattern>[
            '/opt/firefox/firefox',
            '--profile',
            _kFirefoxProfilePattern,
            '--headless',
            '-width',
            '1280',
            '-height',
            '800',
            '-no-remote',
            '-new-instance',
            'http://localhost:8080/index.html',
          ],
          completer: naturalExit,
        ),
      );
      final Firefox firefox = await launcher.launch(
        'http://localhost:8080/index.html',
        headless: true,
      );
      expect(firefox.profileDirectory, exists);
      naturalExit.complete();
      await firefox.onExit;
      await pumpEventQueue();
      expect(firefox.profileDirectory, isNot(exists));
    });

    test(
      'catches FileSystemException during profile deletion on exit and close without crashing',
      () async {
        final busyFs = MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (operation == FileSystemOp.delete) {
              throw const FileSystemException('Directory busy', '', io.OSError('EBUSY', 16));
            }
          },
        );
        final process = _StreamingProcess();
        process.onKill = (_) {
          if (!process.exitCompleter.isCompleted) {
            process.exitCompleter.complete(0);
          }
        };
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
              '1280',
              '-height',
              '800',
              '-no-remote',
              '-new-instance',
              'http://localhost:8080/index.html',
            ],
            process: process,
          ),
        );

        final launcher = FirefoxLauncher(
          fileSystem: busyFs,
          platform: platform,
          processManager: processManager,
          logger: logger,
        );
        final Firefox firefox = await launcher.launch(
          'http://localhost:8080/index.html',
          headless: true,
        );

        await firefox.close();
        await pumpEventQueue();

        expect(logger.traceText, contains('Failed to delete temporary Firefox profile directory'));
        await process.stdoutController.close();
        await process.stderrController.close();
      },
    );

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
  });

  group('matchesWebSuitePlatform and FlutterTestRunner web path', () {
    test('webSuitePlatform maps injected Platform OS, inGoogle, and compiler accurately', () {
      final SuitePlatform linuxWasm = webSuitePlatform(
        Runtime.firefox,
        platform: FakePlatform(version: '3.13.0 (stable)'),
        useWasm: true,
      );
      expect(linuxWasm.runtime, Runtime.firefox);
      expect(linuxWasm.compiler, Compiler.dart2wasm);
      expect(linuxWasm.os, OperatingSystem.linux);
      expect(linuxWasm.inGoogle, isFalse);

      final SuitePlatform macJs = webSuitePlatform(
        Runtime.chrome,
        platform: FakePlatform(operatingSystem: 'macos', version: '3.13.0 (google3)'),
        useWasm: false,
      );
      expect(macJs.runtime, Runtime.chrome);
      expect(macJs.compiler, Compiler.dart2js);
      expect(macJs.os, OperatingSystem.macOS);
      expect(macJs.inGoogle, isTrue);

      final SuitePlatform windowsJs = webSuitePlatform(
        Runtime.firefox,
        platform: FakePlatform(operatingSystem: 'windows'),
        useWasm: false,
      );
      expect(windowsJs.os, OperatingSystem.windows);
      expect(windowsJs.os.isPosix, isFalse);

      final SuitePlatform unknownOs = webSuitePlatform(
        Runtime.firefox,
        platform: FakePlatform(operatingSystem: 'fuchsia'),
        useWasm: false,
      );
      expect(unknownOs.os, OperatingSystem.none);
    });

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

    test('FlutterTestRunner.runTests selects FirefoxLauncher, forwards --platform/--compiler, filters @TestOn with query URIs, and cleans up', () async {
      final fs = MemoryFileSystem.test();
      final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
      final File vmTest = projectDir.childFile('test/vm_only_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("@TestOn('!browser')\nlibrary;\nvoid main() {}\n");
      final File webTest = projectDir.childFile('test/widget_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
      final Uri webTestWithQuery = webTest.uri.replace(query: 'name=renders');

      final server = _FakeServer();
      final compiler = _RecordingWebTestCompiler();
      final testWrapper = _RecordingTestWrapper();
      final shutdownHooks = FakeShutdownHooks();
      final logger = BufferLogger.test();
      final runner = FlutterTestRunner(
        analytics: const NoOpAnalytics(),
        templateRenderer: const MustacheTemplateRenderer(),
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(fileSystem: fs),
          fs: fs,
          logger: logger,
          platform: FakePlatform(),
          processManager: FakeProcessManager.empty(),
          shutdownHooks: shutdownHooks,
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
        <Uri>[vmTest.uri, webTestWithQuery],
        TestExecutionSpecification(
          debuggingOptions: DebuggingOptions.enabled(
            buildInfo,
            platformOptions: const <PlatformDebuggingOptions>[
              WebDebugConfig(useWasm: true, renderer: WebRendererMode.skwasm),
            ],
          ),
          buildInfo: buildInfo,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          web: true,
          webRuntime: Runtime.firefox,
        ),
      );

      // Pre-filter excluded vm_only_test.dart and stripped query from widget_test.dart.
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
          webTestWithQuery.toString(),
        ]),
      );
      expect(
        (testWrapper.createdPlatform! as FlutterWebPlatform).browserLauncher,
        isA<FirefoxLauncher>(),
      );
      // Finally block closed webPlatform and deleted tempBuildDir.
      expect(server.closed, isTrue);
      expect(fs.directory(compiler.lastTestOutputDir), isNot(exists));
      expect(shutdownHooks.registeredHooks, isNotEmpty);

      // Chrome JS run selects ChromiumLauncher, omits --compiler=dart2wasm, and cleans up on throw.
      final chromeServer = _FakeServer();
      final chromeCompiler = _RecordingWebTestCompiler();
      final failingWrapper = _RecordingTestWrapper(errorToThrow: StateError('boom'));
      final chromeRunner = FlutterTestRunner(
        analytics: const NoOpAnalytics(),
        templateRenderer: const MustacheTemplateRenderer(),
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(fileSystem: fs),
          fs: fs,
          logger: logger,
          platform: FakePlatform(),
          processManager: FakeProcessManager.empty(),
          shutdownHooks: FakeShutdownHooks(),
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
          ),
        ),
        throwsStateError,
      );
      expect(failingWrapper.lastArgs, contains('--platform=chrome'));
      expect(failingWrapper.lastArgs, isNot(contains('--compiler=dart2wasm')));
      expect(
        (failingWrapper.createdPlatform! as FlutterWebPlatform).browserLauncher,
        isA<ChromiumLauncher>(),
      );
      expect(chromeServer.closed, isTrue);
      expect(fs.directory(chromeCompiler.lastTestOutputDir), isNot(exists));
    });
  });

  group('FlutterWebPlatform and BrowserManager', () {
    Future<({FlutterWebPlatform webPlatform, _FakeServer server, BufferLogger logger})>
    startPlatform({
      required MemoryFileSystem fs,
      required Runtime runtime,
      required WebTestBrowserLauncher launcher,
      required bool crossOriginIsolation,
      required WebRendererMode webRenderer,
      bool useWasm = false,
      bool headless = true,
      List<String> webBrowserFlags = const <String>[],
      PackageConfig? packageConfig,
    }) async {
      final logger = BufferLogger.test();
      final artifacts = Artifacts.test(fileSystem: fs);
      final Directory projectDir = fs.systemTempDirectory.createTempSync('project.');
      final server = _FakeServer();
      final Directory flutterJsDir = fs.directory(
        artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      )..createSync(recursive: true);
      flutterJsDir.childFile('flutter.js').writeAsStringSync('// flutter.js');

      final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
        projectDir.path,
        buildDirectory: projectDir.childDirectory('build'),
        buildInfo: BuildInfo(
          BuildMode.debug,
          '',
          packageConfigPath: '.dart_tool/package_config.json',
          packageConfig: packageConfig ?? PackageConfig.empty,
          treeShakeIcons: false,
        ),
        browserLauncher: launcher,
        runtime: runtime,
        headless: headless,
        webBrowserFlags: webBrowserFlags,
        crossOriginIsolation: crossOriginIsolation,
        flutterProject: FlutterProject.fromDirectoryTest(projectDir),
        flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
        toolContext: FakeToolContext(
          artifacts: artifacts,
          fs: fs,
          logger: logger,
          processManager: FakeProcessManager.empty(),
        ),
        useWasm: useWasm,
        webMemoryFS: WebMemoryFS(),
        webRenderer: webRenderer,
        serverFactory: () async => server,
        testPackageUri: Uri.parse('test'),
        templateRenderer: const MustacheTemplateRenderer(),
      );
      return (webPlatform: webPlatform, server: server, logger: logger);
    }

    test('serves full CanvasKit variant, wasmAllowList, loader .catch, and require-corp COI headers across wrapper, static, directory, and CanvasKit routes', () async {
      final fs = MemoryFileSystem.test();
      final artifacts = Artifacts.test(fileSystem: fs);
      final Directory pkgRoot = fs.directory('/pkg_root')..createSync(recursive: true);
      final Directory pkgLib = pkgRoot.childDirectory('lib')..createSync(recursive: true);
      pkgLib.childFile('worker.mjs').writeAsStringSync('export default 1;');
      pkgLib.childFile('helper.js').writeAsStringSync('// helper');
      fs.file('test/support.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// support');
      final Directory canvasKitDir = fs.directory(
        fs.path.join(artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path, 'canvaskit'),
      )..createSync(recursive: true);
      canvasKitDir.childFile('canvaskit.js').writeAsStringSync('// ck js');
      canvasKitDir.childFile('canvaskit.wasm').writeAsBytesSync(<int>[0, 97, 115, 109]);

      final recordingLauncher = _RecordingWebTestBrowserLauncher();
      final (
        :FlutterWebPlatform webPlatform,
        :_FakeServer server,
        :BufferLogger logger,
      ) = await startPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: recordingLauncher,
        crossOriginIsolation: true,
        webRenderer: WebRendererMode.skwasm,
        useWasm: true,
        headless: false,
        webBrowserFlags: const <String>['--custom-ff-flag'],
        packageConfig: PackageConfig(<Package>[
          Package('my_pkg', pkgRoot.uri, packageUriRoot: pkgLib.uri),
        ]),
      );

      expect(logger.statusText, contains('Skia Gold does not currently maintain baselines'));

      final shelf.Handler handler = server.mountedHandler!;
      final shelf.Response wrapperResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
      );
      expect(wrapperResponse.statusCode, HttpStatus.ok);
      expect(wrapperResponse.headers['Cross-Origin-Opener-Policy'], 'same-origin');
      expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      final String wrapperHtml = await wrapperResponse.readAsString();
      expect(wrapperHtml, contains('canvasKitVariant: "full"'));
      expect(wrapperHtml, contains('gecko: true'));
      expect(wrapperHtml, contains('webkit: true'));
      expect(wrapperHtml, contains("type: 'loadException'"));

      final shelf.Response flutterJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/flutter.js')),
      );
      expect(flutterJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await flutterJsResponse.read().drain<void>();

      // _serveFileFromDirectory .js and .mjs branches (test/ and packages/).
      final shelf.Response testJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/support.js')),
      );
      expect(testJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await testJsResponse.read().drain<void>();

      final shelf.Response pkgMjsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/packages/my_pkg/worker.mjs')),
      );
      expect(pkgMjsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await pkgMjsResponse.read().drain<void>();

      // _localCanvasKitHandler .js gets COEP on Firefox, .wasm does not.
      final shelf.Response ckJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.js')),
      );
      expect(ckJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await ckJsResponse.read().drain<void>();

      final shelf.Response ckWasmResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.wasm')),
      );
      expect(ckWasmResponse.headers['Cross-Origin-Embedder-Policy'], isNull);
      await ckWasmResponse.read().drain<void>();

      try {
        await webPlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}

      expect(recordingLauncher.lastHeadless, isFalse);
      expect(recordingLauncher.lastWebBrowserFlags, <String>['--custom-ff-flag']);

      await webPlatform.close();
    });

    test(
      'omits wrapper HTML COI headers when crossOriginIsolation is false even for skwasm',
      () async {
        final fs = MemoryFileSystem.test();
        final (
          :FlutterWebPlatform webPlatform,
          :_FakeServer server,
          logger: _,
        ) = await startPlatform(
          fs: fs,
          runtime: Runtime.firefox,
          launcher: _RecordingWebTestBrowserLauncher(),
          crossOriginIsolation: false,
          webRenderer: WebRendererMode.skwasm,
          useWasm: true,
        );

        final shelf.Response wrapperResponse = await server.mountedHandler!(
          shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
        );
        expect(wrapperResponse.headers['Cross-Origin-Opener-Policy'], isNull);
        expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], isNull);
        await wrapperResponse.read().drain<void>();

        await webPlatform.close();
      },
    );

    test('Chrome applies default --window-size=800,600 unless overridden and sends COI headers when enabled', () async {
      final fs = MemoryFileSystem.test();
      final defaultLauncher = _RecordingWebTestBrowserLauncher();
      final (
        webPlatform: FlutterWebPlatform defaultPlatform,
        server: _FakeServer defaultServer,
        logger: _,
      ) = await startPlatform(
        fs: fs,
        runtime: Runtime.chrome,
        launcher: defaultLauncher,
        crossOriginIsolation: true,
        webRenderer: WebRendererMode.canvaskit,
      );
      final shelf.Response wrapperResponse = await defaultServer.mountedHandler!(
        shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
      );
      expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], 'credentialless');
      expect(await wrapperResponse.readAsString(), contains("type: 'loadException'"));
      try {
        await defaultPlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.chrome),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}
      expect(defaultLauncher.lastWebBrowserFlags, contains('--window-size=800,600'));
      await defaultPlatform.close();

      final overrideLauncher = _RecordingWebTestBrowserLauncher();
      final (
        webPlatform: FlutterWebPlatform overridePlatform,
        server: _,
        logger: _,
      ) = await startPlatform(
        fs: fs,
        runtime: Runtime.chrome,
        launcher: overrideLauncher,
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
        webBrowserFlags: const <String>['--window-size=1024,768'],
      );
      try {
        await overridePlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.chrome),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}
      expect(overrideLauncher.lastWebBrowserFlags, contains('--window-size=1024,768'));
      expect(overrideLauncher.lastWebBrowserFlags, isNot(contains('--window-size=800,600')));
      await overridePlatform.close();
    });

    test('caches first browser launch ToolExit so subsequent suites fail immediately without relaunching', () async {
      final fs = MemoryFileSystem.test();
      final launcher = _RecordingWebTestBrowserLauncher(
        onLaunch: () => throwToolExit('Timed out waiting for Firefox'),
      );
      final (:FlutterWebPlatform webPlatform, server: _, logger: _) = await startPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: launcher,
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
      );

      await expectLater(
        () => webPlatform.load(
          'test/a_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        ),
        throwsToolExit(message: 'Timed out waiting for Firefox'),
      );
      await expectLater(
        () => webPlatform.load(
          'test/b_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        ),
        throwsToolExit(message: 'Timed out waiting for Firefox'),
      );
      expect(launcher.launchCount, 1);

      await webPlatform.close();
    });

    test(
      'BrowserManager.start closes browser and throws ToolExit when WebSocket connection times out',
      () {
        FakeAsync().run((FakeAsync time) {
          final browser = _CloseTrackingBrowser();
          final neverSocket = Completer<WebSocketChannel>();
          Object? caughtError;

          BrowserManager.start(
            _FixedBrowserLauncher(browser),
            Runtime.firefox,
            Uri.parse('http://localhost/static/index.html'),
            neverSocket.future,
            connectTimeout: const Duration(seconds: 10),
            logger: BufferLogger.test(),
            systemClock: const SystemClock(),
          ).then<void>((_) {}, onError: (Object error) => caughtError = error);

          time.elapse(const Duration(seconds: 11));

          expect(browser.closed, isTrue);
          expect(caughtError, isA<ToolExit>());
          expect(
            (caughtError! as ToolExit).message,
            contains('Timed out waiting for Firefox to connect to the test host'),
          );
        });
      },
    );

    test('BrowserManager.start closes late WebSocket arriving during timeout teardown and still throws ToolExit', () {
      FakeAsync().run((FakeAsync time) {
        final closeCompleter = Completer<void>();
        final browser = _CloseTrackingBrowser(closeCompleter: closeCompleter);
        final socketCompleter = Completer<WebSocketChannel>();
        final channel = _FakeWebSocketChannel(StreamChannelController<Object?>());
        Object? caughtError;
        BrowserManager? manager;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          socketCompleter.future,
          connectTimeout: const Duration(seconds: 10),
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((BrowserManager m) => manager = m, onError: (Object e) => caughtError = e);

        time.elapse(const Duration(seconds: 11));
        expect(browser.closed, isTrue);
        expect(caughtError, isNull);

        // Late WebSocket arrives while browser.close() is still pending.
        socketCompleter.complete(channel);
        time.flushMicrotasks();
        expect(channel.sink.closed, isTrue);
        expect(manager, isNull);

        closeCompleter.complete();
        time.flushMicrotasks();
        expect(caughtError, isA<ToolExit>());
      });
    });

    test('BrowserManager.start still throws ToolExit on connect timeout even if browser.close() throws', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser(closeError: StateError('close failed'));
        final neverSocket = Completer<WebSocketChannel>();
        final logger = BufferLogger.test();
        Object? caughtError;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          neverSocket.future,
          connectTimeout: const Duration(seconds: 10),
          logger: logger,
          systemClock: const SystemClock(),
        ).then<void>((_) {}, onError: (Object error) => caughtError = error);

        time.elapse(const Duration(seconds: 11));

        expect(caughtError, isA<ToolExit>());
        expect(logger.traceText, contains('Failed to close Firefox after connect timeout'));
      });
    });

    test('BrowserManager.start disables connectTimeout when debug is true', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser();
        final socketCompleter = Completer<WebSocketChannel>();
        final channel = _FakeWebSocketChannel(StreamChannelController<Object?>());
        Object? caughtError;
        BrowserManager? manager;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          socketCompleter.future,
          debug: true,
          connectTimeout: const Duration(seconds: 10),
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((BrowserManager m) => manager = m, onError: (Object e) => caughtError = e);

        time.elapse(const Duration(minutes: 5));
        expect(browser.closed, isFalse);
        expect(caughtError, isNull);
        expect(manager, isNull);

        socketCompleter.complete(channel);
        time.flushMicrotasks();
        expect(manager, isNotNull);
        unawaited(manager!.close());
      });
    });

    test(
      'BrowserManager.diagnoseHang branches on WebSocket activity when CDP is unavailable',
      () async {
        final browser = _CloseTrackingBrowser();
        final controller = StreamChannelController<Object?>();
        final channel = _FakeWebSocketChannel(controller);
        final clock = SystemClock.fixed(DateTime(2026, 12, 8, 12));
        final manager = BrowserManager.test(
          browser,
          Runtime.firefox,
          channel,
          BufferLogger.test(),
          clock,
        );

        final String inactiveReport = await manager.diagnoseHang();
        expect(
          inactiveReport,
          contains('[Browser Process Unresponsive / Crash (CDP Unavailable)]'),
        );

        // Deliver a ping frame so WebSocket traffic becomes active.
        controller.local.sink.add(
          jsonEncode(<Object>[
            0,
            <String, Object>{'command': 'ping'},
          ]),
        );
        await pumpEventQueue();

        final String activeReport = await manager.diagnoseHang();
        expect(activeReport, contains('WebSocket Traffic: Active'));
        expect(activeReport, contains('[Iframe Execution Stalled (CDP Unavailable)]'));
        expect(activeReport, isNot(contains('[Browser Process Freeze / Crash]')));

        await manager.close();
        await controller.local.sink.close();
      },
    );
  });
}
