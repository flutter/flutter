// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dtd/dtd.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/dart/analysis.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/isolated/web_asset_server.dart';
import 'package:flutter_tools/src/isolated/widget_preview_live_server.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/web/memory_fs.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/widget_preview/dtd_services.dart';
import 'package:flutter_tools/src/widget_preview/dtd_types.dart';
import 'package:flutter_tools/src/widget_preview/lsp_preview_detector.dart';
import 'package:flutter_tools/src/widget_preview/preview_daemon.dart';
import 'package:flutter_tools/src/widget_preview/preview_git_exclude.dart';
import 'package:flutter_tools/src/widget_preview/utils.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:test/fake.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart' show FakeProcessManager;
import '../../../src/fakes.dart' hide FakeProcess;
import '../../../src/package_config.dart';
import '../../../src/test_build_system.dart';
import '../../../src/test_flutter_command_runner.dart';
import '../../../src/throwing_pub.dart';
import 'utils/fake_cli_dtd.dart';

const _kMainDartPath = '/project/lib/main.dart';

typedef _StartCommandTestEnv = ({
  BufferLogger bufferLogger,
  WidgetPreviewStartCommand command,
  Directory projectDir,
  TestFlutterCommandRunner runner,
  Directory scaffoldDir,
});

WidgetPreviewCommand _createWidgetPreviewCommand({
  required ToolContext toolContext,
  DeviceManager? deviceManager,
  Future<DartToolingDaemon> Function(Uri dtdWsUri)? dtdConnectorOverride,
  WidgetPreviewDtdServices? dtdServicesOverride,
  LspPreviewDetector? lspPreviewDetectorOverride,
  ResidentRunnerFactory? residentRunnerFactoryOverride,
  bool verboseHelp = false,
}) {
  final ToolContext(:Cache cache, :FileSystem fs, :Logger logger, :Platform platform) = toolContext;
  final AssetBundleFactory assetBundleFactory = AssetBundleFactory.defaultInstance(
    fileSystem: fs,
    flutterRoot: cache.flutterRoot,
    logger: logger,
    platform: platform,
  );
  final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true));
  const buildTargets = BuildTargetsImpl();
  final DeviceManager resolvedDeviceManager = deviceManager ?? FakeDeviceManager();
  final templatePathProvider = TemplatePathProvider(flutterRoot: cache.flutterRoot);

  return WidgetPreviewCommand(
    assetBundleFactory: assetBundleFactory,
    buildSystem: buildSystem,
    buildTargets: buildTargets,
    deviceManager: resolvedDeviceManager,
    dtdConnectorOverride: dtdConnectorOverride,
    dtdServicesOverride: dtdServicesOverride,
    lspPreviewDetectorOverride: lspPreviewDetectorOverride,
    pub: const ThrowingPub(),
    residentRunnerFactoryOverride: residentRunnerFactoryOverride,
    templatePathProvider: templatePathProvider,
    toolContext: toolContext,
    verboseHelp: verboseHelp,
  );
}

class _FakeWidgetPreviewDtdServices extends Fake implements WidgetPreviewDtdServices {
  @override
  Uri? dtdUri = Uri.parse('ws://127.0.0.1:54322/secret');

  @override
  String get widgetPreviewService => 'widget-preview-uuid';

  @override
  String get widgetPreviewScaffoldService => 'PreviewScaffold-uuid';

  @override
  String get widgetPreviewScaffoldStream => 'WidgetPreviewScaffold-uuid';

  final postedReloadedEvents = <bool>[];

  @override
  bool get scaffoldConnected => _scaffoldConnected;
  var _scaffoldConnected = true;

  @override
  void markScaffoldDisconnected() {
    _scaffoldConnected = false;
  }

  @override
  void markScaffoldConnected() {
    _scaffoldConnected = true;
  }

  @override
  Future<void> waitForScaffoldConnected({Duration? timeout}) async {
    _scaffoldConnected = true;
  }

  @override
  Future<void> postPreviewReloaded({required bool fullRestart}) async {
    postedReloadedEvents.add(fullRestart);
  }

  @override
  Future<void> connect({required Uri dtdWsUri}) async {}

  @override
  Future<void> launchAndConnect({required AnalysisServer analysisServer}) async {}

  @override
  Future<FlutterWidgetPreviews> getFlutterWidgetPreviews() async => const FlutterWidgetPreviews(
    namespaces: <String, String>{},
    previews: <FlutterWidgetPreviewDetails>[],
    scriptUris: <Uri>[],
  );

  @override
  void setDevToolsServerAddress({
    required Uri devToolsServerAddress,
    required Uri applicationUri,
  }) {}

  @override
  Future<void> dispose() async {}
}

void main() {
  group('Headless widget preview CLI options, git exclude, and start lifecycle', () {
    _StartCommandTestEnv setUpStartCommand({
      required FileSystem fs,
      List<Device>? attachedDevices,
      Cache? cacheOverride,
      Directory? cwdDir,
      bool createGitDir = false,
      Future<DartToolingDaemon> Function(Uri dtdWsUri)? dtdConnectorOverride,
      WidgetPreviewDtdServices? dtdServices,
      FlutterDevice? flutterDeviceOverride,
      LspPreviewDetector? lspPreviewDetectorOverride,
      String projectPath = '/project',
      ResidentRunner? residentRunnerOverride,
      ResidentRunnerFactory? residentRunnerFactoryOverride,
      ShutdownHooks? shutdownHooksOverride,
    }) {
      final Directory projectDir = fs.directory(projectPath)..createSync(recursive: true);
      if (createGitDir) {
        projectDir.childDirectory('.git').createSync();
        projectDir.childFile('.gitignore').writeAsStringSync('build/\n');
      }
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: test_app\n');
      projectDir.childFile('lib/main.dart').createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').createSync(recursive: true);
      final Directory scaffoldDir = projectDir.childDirectory('.widget_preview')
        ..childDirectory('lib/src/dtd').createSync(recursive: true);
      writePackageConfigFiles(directory: scaffoldDir, mainLibName: 'widget_preview_scaffold');
      scaffoldDir.childFile('pubspec.yaml').writeAsStringSync('name: widget_preview_scaffold\n');
      final bufferLogger = BufferLogger.test();
      final String pubspecHash = FlutterProject.fromDirectoryTest(projectDir)
          .computeManifestMD5Hash(logger: bufferLogger, fs: fs);
      scaffoldDir
          .childFile('preview_manifest.json')
          .writeAsStringSync(
            jsonEncode(<String, Object?>{
              'version': '0.0.2',
              'sdk-version': '0.0.0',
              'pubspec-hashes': <String, String>{
                projectDir.childFile('pubspec.yaml').absolute.path: pubspecHash,
              },
            }),
          );
      fs.currentDirectory = cwdDir ?? projectDir;

      final ShutdownHooks shutdownHooks = shutdownHooksOverride ?? ShutdownHooks();
      final machineLogger = WidgetPreviewMachineAwareLogger(
        bufferLogger,
        machine: false,
        stdio: FakeStdio(),
        verbose: false,
      );
      if (shutdownHooksOverride == null) {
        addTearDown(() => shutdownHooks.runShutdownHooks(machineLogger));
      }
      final commandToolContext = FakeToolContext(
        artifacts: Artifacts.test(),
        cache: cacheOverride ?? _FakeCacheWithSdkVersion(fileSystem: fs, flutterRoot: '/flutter'),
        fs: fs,
        logger: machineLogger,
        platform: FakePlatform(),
        processManager: FakeProcessManager.empty(),
        shutdownHooks: shutdownHooks,
        signals: FakeSignals(),
      );
      final deviceManager = FakeDeviceManager()
        ..attachedDevices =
            attachedDevices ??
            <Device>[_FakeWebPreviewDevice(flutterDeviceOverride: flutterDeviceOverride)];
      final WidgetPreviewCommand parent = _createWidgetPreviewCommand(
        deviceManager: deviceManager,
        dtdConnectorOverride: dtdConnectorOverride,
        dtdServicesOverride: dtdServices,
        lspPreviewDetectorOverride: lspPreviewDetectorOverride ?? _FakeLspPreviewDetector(),
        residentRunnerFactoryOverride:
            residentRunnerFactoryOverride ??
            (residentRunnerOverride == null
                ? null
                : (
                    FlutterDevice device, {
                    required DebuggingOptions debuggingOptions,
                    required FlutterProject flutterProject,
                    required String projectRootPath,
                    required String target,
                    WidgetPreviewLiveConfig? widgetPreviewLiveConfig,
                  }) => residentRunnerOverride),
        toolContext: commandToolContext,
      );
      final start =
          parent.subcommands[WidgetPreviewStartCommand.kStart]! as WidgetPreviewStartCommand;
      final runner = TestFlutterCommandRunner(
        deviceManager: deviceManager,
        featureFlags: TestFeatureFlags(isWebEnabled: true),
        toolContext: commandToolContext,
      )..addCommand(parent);
      return (
        bufferLogger: bufferLogger,
        command: start,
        projectDir: projectDir,
        runner: runner,
        scaffoldDir: scaffoldDir,
      );
    }

    test('default help exposes --headless, --machine, --dtd-url, and snapshot usage', () {
      final WidgetPreviewCommand command = _createWidgetPreviewCommand(
        toolContext: FakeToolContext(fs: MemoryFileSystem.test(), signals: FakeSignals()),
      );
      createTestCommandRunner(command);

      expect(command.subcommands[WidgetPreviewListCommand.kList], isA<WidgetPreviewListCommand>());
      expect(
        command.subcommands[WidgetPreviewSnapshotCommand.kSnapshot],
        isA<WidgetPreviewSnapshotCommand>(),
      );
      expect(command.subcommands[WidgetPreviewStopCommand.kStop], isA<WidgetPreviewStopCommand>());

      final String startUsage = command.subcommands[WidgetPreviewStartCommand.kStart]!.usage;
      expect(startUsage, contains('--[no-]${WidgetPreviewStartCommand.kHeadless}'));
      expect(startUsage, contains('--${CommonOptions.machine.name}'));
      expect(startUsage, contains('--${WidgetPreviewStartCommand.kDtdUrl}'));
      expect(startUsage, isNot(contains('--${WidgetPreviewStartCommand.kIdleTimeout}')));
      expect(startUsage, isNot(contains('--${WidgetPreviewStartCommand.kWebAllowOrigin}')));

      final WidgetPreviewCommand verboseCommand = _createWidgetPreviewCommand(
        toolContext: FakeToolContext(fs: MemoryFileSystem.test(), signals: FakeSignals()),
        verboseHelp: true,
      );
      createTestCommandRunner(verboseCommand);
      final String verboseStartUsage =
          verboseCommand.subcommands[WidgetPreviewStartCommand.kStart]!.usage;
      expect(verboseStartUsage, contains('--${WidgetPreviewStartCommand.kIdleTimeout}'));
      expect(verboseStartUsage, contains('--${WidgetPreviewStartCommand.kWebAllowOrigin}'));

      final String listUsage = command.subcommands[WidgetPreviewListCommand.kList]!.usage;
      expect(listUsage, contains('--${CommonOptions.machine.name}'));
      expect(listUsage, contains('--${WidgetPreviewOptions.kDtdUrl}'));

      final String snapshotUsage =
          command.subcommands[WidgetPreviewSnapshotCommand.kSnapshot]!.usage;
      expect(snapshotUsage, contains('--${CommonOptions.machine.name}'));
      expect(snapshotUsage, contains('--${WidgetPreviewOptions.kDtdUrl}'));
      expect(snapshotUsage, contains('--[no-]daemon'));
      expect(snapshotUsage, isNot(contains('--idle-timeout')));
      expect(snapshotUsage, contains('<preview-id-or-name>'));
      expect(snapshotUsage, contains('warm per-project headless daemon'));
      expect(snapshotUsage, contains('flutter widget-preview stop'));

      final String stopUsage = command.subcommands[WidgetPreviewStopCommand.kStop]!.usage;
      expect(stopUsage, contains('--${CommonOptions.machine.name}'));
      expect(stopUsage, contains('--${WidgetPreviewOptions.kDtdUrl}'));
    });

    test('ensureWidgetPreviewGitExclude updates .git/info/exclude idempotently', () {
      final FileSystem fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory repoRoot = fs.directory('/repo')..createSync();
      repoRoot.childDirectory('.git').createSync();
      final Directory packageDir = repoRoot.childDirectory('packages/app')
        ..createSync(recursive: true);

      ensureWidgetPreviewGitExclude(projectDirectory: packageDir, logger: logger);
      final File excludeFile = repoRoot.childDirectory('.git/info').childFile('exclude');
      expect(excludeFile, exists);
      expect(excludeFile.readAsStringSync(), '.widget_preview/\n');

      for (final existingContent in const <String>[
        '.widget_preview/\n',
        '/.widget_preview/\n',
        '.widget_preview\n',
      ]) {
        excludeFile.writeAsStringSync(existingContent);
        ensureWidgetPreviewGitExclude(projectDirectory: packageDir, logger: logger);
        expect(excludeFile.readAsStringSync(), existingContent);
      }
    });

    test('ensureWidgetPreviewGitExclude resolves linked git worktree commondir', () {
      final FileSystem fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory mainGitDir = fs.directory('/main/.git')..createSync(recursive: true);
      final Directory worktreeGitDir = mainGitDir.childDirectory('worktrees/wt1')
        ..createSync(recursive: true);
      worktreeGitDir.childFile('commondir').writeAsStringSync('../..\n');

      final Directory worktreeRoot = fs.directory('/wt1')..createSync();
      worktreeRoot.childFile('.git').writeAsStringSync('gitdir: ${worktreeGitDir.path}\n');
      final Directory packageDir = worktreeRoot.childDirectory('app')..createSync();

      ensureWidgetPreviewGitExclude(projectDirectory: packageDir, logger: logger);
      final File excludeFile = mainGitDir.childDirectory('info').childFile('exclude');
      expect(excludeFile, exists);
      expect(excludeFile.readAsStringSync(), '.widget_preview/\n');
    });

    test('WidgetPreviewStartCommand --headless skips .gitignore and throws headless browser error when no devices found', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final _StartCommandTestEnv env = setUpStartCommand(
        attachedDevices: const <Device>[],
        createGitDir: true,
        dtdServices: _FakeWidgetPreviewDtdServices(),
        fs: fs,
      );

      await expectLater(
        env.runner.run(const <String>['widget-preview', 'start', '--headless']),
        throwsToolExit(message: WidgetPreviewStartCommand.kHeadlessBrowserNotFoundErrorMessage),
      );

      expect(env.projectDir.childFile('.gitignore').readAsStringSync(), 'build/\n');
      expect(
        env.projectDir.childDirectory('.git/info').childFile('exclude').readAsStringSync(),
        '.widget_preview/\n',
      );
    });

    test('WidgetPreviewStartCommand plumbs --no-build-hooks, --web-browser-flag, and --web-allow-origin', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final fakeDtdServices = _FakeWidgetPreviewDtdServices();
      DebuggingOptions? capturedOptions;
      WidgetPreviewLiveConfig? capturedLiveConfig;
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdServices: fakeDtdServices,
        fs: fs,
        residentRunnerFactoryOverride:
            (
              FlutterDevice device, {
              required DebuggingOptions debuggingOptions,
              required FlutterProject flutterProject,
              required String projectRootPath,
              required String target,
              WidgetPreviewLiveConfig? widgetPreviewLiveConfig,
            }) {
              capturedOptions = debuggingOptions;
              capturedLiveConfig = widgetPreviewLiveConfig;
              throw StateError('captured');
            },
      );

      await expectLater(
        env.runner.run(const <String>[
          'widget-preview',
          'start',
          '--headless',
          '--no-build-hooks',
          '--web-browser-flag=--disable-gpu',
          '--web-browser-flag=--no-sandbox',
          '--web-allow-origin=https://ide.example:8443',
          '--web-allow-origin=http://localhost:3000',
        ]),
        throwsA(isA<StateError>()),
      );

      expect(capturedOptions, isNotNull);
      expect(capturedOptions!.buildInfo.buildNativeAssets, isFalse);
      expect(capturedOptions!.webConfig.runHeadless, isTrue);
      expect(
        capturedOptions!.webConfig.browserFlags,
        equals(<String>['--disable-gpu', '--no-sandbox']),
      );
      expect(capturedLiveConfig, isNotNull);
      expect(capturedLiveConfig!.dtdServices, same(fakeDtdServices));
      expect(
        capturedLiveConfig!.allowedOrigins,
        equals(<String>['https://ide.example:8443', 'http://localhost:3000']),
      );
    });

    test('WidgetPreviewStartCommand writes session.json atomically on startup and deletes it on matching-PID shutdown', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final shutdownHooks = ShutdownHooks();
      final fakeRunner = _FakeLifecycleResidentRunner();
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdServices: _FakeWidgetPreviewDtdServices(),
        flutterDeviceOverride: _FakeFlutterDevice(
          devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9123')),
        ),
        fs: fs,
        residentRunnerOverride: fakeRunner,
        shutdownHooksOverride: shutdownHooks,
      );

      final Future<void> runFuture = env.runner.run(const <String>[
        'widget-preview',
        'start',
        '--headless',
      ]);
      await fakeRunner.started.future;

      final File sessionFile = env.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName);
      expect(sessionFile, exists);
      final WidgetPreviewSessionInfo? info = tryReadWidgetPreviewSessionFile(sessionFile);
      expect(info, isNotNull);
      expect(info!.dtdUri, 'ws://127.0.0.1:54322/secret');
      expect(info.pid, io.pid);
      expect(info.projectRoot, env.projectDir.path);
      expect(info.previewService, 'widget-preview-uuid');
      expect(info.scaffoldService, 'PreviewScaffold-uuid');
      expect(info.webPreviewUri, 'http://127.0.0.1:9123');

      await shutdownHooks.runShutdownHooks(BufferLogger.test());
      await runFuture;
      expect(sessionFile, isNot(exists));
    });

    test(
      'WidgetPreviewStartCommand preserves session.json on exit when owned by a newer PID',
      () async {
        final FileSystem fs = MemoryFileSystem.test();
        final fakeRunner = _FakeLifecycleResidentRunner();
        final _StartCommandTestEnv env = setUpStartCommand(
          dtdServices: _FakeWidgetPreviewDtdServices(),
          flutterDeviceOverride: _FakeFlutterDevice(
            devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9123')),
          ),
          fs: fs,
          residentRunnerOverride: fakeRunner,
        );

        final Future<void> runFuture = env.runner.run(const <String>[
          'widget-preview',
          'start',
          '--headless',
        ]);
        await fakeRunner.started.future;

        final File sessionFile = env.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName);
        writeWidgetPreviewSessionFile(
          sessionFile,
          WidgetPreviewSessionInfo(
            dtdUri: 'ws://127.0.0.1:54322/secret',
            pid: io.pid + 9999,
            previewService: 'widget-preview-uuid',
            projectRoot: env.projectDir.path,
            scaffoldService: 'PreviewScaffold-uuid',
          ),
        );
        await fakeRunner.exitApp();
        await runFuture;
        expect(sessionFile, exists);
        expect(tryReadWidgetPreviewSessionFile(sessionFile)?.pid, io.pid + 9999);
      },
    );

    test('WidgetPreviewStartCommand rejects non-positive --idle-timeout', () async {
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdServices: _FakeWidgetPreviewDtdServices(),
        fs: MemoryFileSystem.test(),
      );

      await expectLater(
        env.runner.run(const <String>['widget-preview', 'start', '--idle-timeout=0']),
        throwsToolExit(message: 'Invalid value for "--idle-timeout"'),
      );
    });

    test(
      'WidgetPreviewStartCommand --idle-timeout exits after inactivity and resets on reload',
      () {
        FakeAsync().run((FakeAsync fakeAsync) {
          final FileSystem fs = MemoryFileSystem.test();
          final fakeRunner = _FakeLifecycleResidentRunner();
          final _StartCommandTestEnv env = setUpStartCommand(
            dtdServices: _FakeWidgetPreviewDtdServices(),
            flutterDeviceOverride: _FakeFlutterDevice(
              devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9125')),
            ),
            fs: fs,
            residentRunnerOverride: fakeRunner,
          );

          var runCompleted = false;
          unawaited(
            env.runner
                .run(const <String>['widget-preview', 'start', '--headless', '--idle-timeout=1'])
                .then((_) {
                  runCompleted = true;
                }),
          );
          fakeAsync.flushMicrotasks();
          expect(fakeRunner.started.isCompleted, isTrue);
          expect(env.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName), exists);

          // Elapse 600ms, trigger reload to reset the 1s timer, then elapse 600ms more.
          fakeAsync.elapse(const Duration(milliseconds: 600));
          expect(fakeRunner.exitAppCount, 0);
          env.command.onChangeDetected(
            FlutterWidgetPreviews(
              namespaces: const <String, String>{},
              previews: const <FlutterWidgetPreviewDetails>[],
              scriptUris: <Uri>[fs.file(_kMainDartPath).uri],
            ),
          );
          fakeAsync.flushMicrotasks();
          fakeAsync.elapse(const Duration(milliseconds: 600));
          expect(fakeRunner.exitAppCount, 0);

          // Elapsing the remaining 400ms triggers graceful idle shutdown.
          fakeAsync.elapse(const Duration(milliseconds: 400));
          fakeAsync.flushMicrotasks();
          expect(fakeRunner.exitAppCount, 1);
          expect(runCompleted, isTrue);
          expect(env.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName), isNot(exists));
        });
      },
    );

    test('WidgetPreviewStartCommand deduplicates shutdown RPC and awaits memoized exitApp in shutdownHooks', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final shutdownHooks = ShutdownHooks();
      final fakeDtd = FakeCliDartToolingDaemon(
        includeRequiredLspMethods: true,
        serviceInfos: const <String, PreviewServiceInfo>{},
        serviceNames: const <String>[],
      );
      addTearDown(fakeDtd.close);
      final exitGate = Completer<void>();
      final wiredRunner = _FakeLifecycleResidentRunner(exitGate: exitGate);
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdConnectorOverride: (_) async => fakeDtd,
        flutterDeviceOverride: _FakeFlutterDevice(
          devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9126')),
        ),
        fs: fs,
        residentRunnerOverride: wiredRunner,
        shutdownHooksOverride: shutdownHooks,
      );

      final Future<void> runFuture = env.runner.run(const <String>[
        'widget-preview',
        'start',
        '--headless',
        '--dtd-url=ws://127.0.0.1:54322/secret',
      ]);
      await wiredRunner.started.future;

      final DTDServiceCallback shutdownCb =
          fakeDtd.registeredMethods.values.single[WidgetPreviewDtdServices.kShutdown]!;
      await shutdownCb(Parameters('shutdown', <String, Object?>{}));
      await shutdownCb(Parameters('shutdown', <String, Object?>{}));
      expect(wiredRunner.exitAppCount, 1);

      // ShutdownHooks arriving mid-teardown must await the in-flight exitApp()
      // rather than returning early or invoking exitApp() a second time.
      var hooksDone = false;
      final Future<void> hooksFuture = shutdownHooks
          .runShutdownHooks(BufferLogger.test())
          .then((_) => hooksDone = true);
      await pumpEventQueue();
      expect(hooksDone, isFalse);
      expect(wiredRunner.exitAppCount, 1);

      exitGate.complete();
      await hooksFuture;
      await runFuture;
      expect(hooksDone, isTrue);
      expect(wiredRunner.exitAppCount, 1);
    });

    test(
      'WidgetPreviewStartCommand exits early when shutdown RPC arrives before or during launch',
      () async {
        // Case 1: shutdown arrives before _widgetPreviewApp is created.
        final earlyDtd = FakeCliDartToolingDaemon(
          includeRequiredLspMethods: true,
          serviceInfos: const <String, PreviewServiceInfo>{},
          serviceNames: const <String>[],
        );
        addTearDown(earlyDtd.close);
        final earlyRunner = _FakeLifecycleResidentRunner();
        final _StartCommandTestEnv earlyEnv = setUpStartCommand(
          dtdConnectorOverride: (_) async => earlyDtd,
          flutterDeviceOverride: _FakeFlutterDevice(
            devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9127')),
          ),
          fs: MemoryFileSystem.test(),
          lspPreviewDetectorOverride: _FakeLspPreviewDetector(
            onWaitForAnalysis: () async {
              final DTDServiceCallback earlyShutdownCb =
                  earlyDtd.registeredMethods.values.single[WidgetPreviewDtdServices.kShutdown]!;
              await earlyShutdownCb(Parameters('shutdown', <String, Object?>{}));
            },
          ),
          residentRunnerOverride: earlyRunner,
        );
        await earlyEnv.runner.run(const <String>[
          'widget-preview',
          'start',
          '--headless',
          '--dtd-url=ws://127.0.0.1:54322/secret',
        ]);
        expect(earlyRunner.started.isCompleted, isFalse);
        expect(earlyRunner.exitAppCount, 0);
        expect(earlyEnv.bufferLogger.statusText, isNot(contains('Done loading previews.')));
        expect(earlyEnv.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName), isNot(exists));

        // Case 2: shutdown arrives while _widgetPreviewApp is starting up.
        final midLaunchDtd = FakeCliDartToolingDaemon(
          includeRequiredLspMethods: true,
          serviceInfos: const <String, PreviewServiceInfo>{},
          serviceNames: const <String>[],
        );
        addTearDown(midLaunchDtd.close);
        final midLaunchRunner = _FakeLifecycleResidentRunner(
          onBeforeConnectionInfo: () async {
            final DTDServiceCallback midShutdownCb =
                midLaunchDtd.registeredMethods.values.single[WidgetPreviewDtdServices.kShutdown]!;
            await midShutdownCb(Parameters('shutdown', <String, Object?>{}));
          },
        );
        final _StartCommandTestEnv midLaunchEnv = setUpStartCommand(
          dtdConnectorOverride: (_) async => midLaunchDtd,
          flutterDeviceOverride: _FakeFlutterDevice(
            devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9128')),
          ),
          fs: MemoryFileSystem.test(),
          residentRunnerOverride: midLaunchRunner,
        );
        await midLaunchEnv.runner.run(const <String>[
          'widget-preview',
          'start',
          '--headless',
          '--dtd-url=ws://127.0.0.1:54322/secret',
        ]);
        expect(midLaunchRunner.exitAppCount, 1);
        expect(midLaunchEnv.bufferLogger.statusText, isNot(contains('Done loading previews.')));
        expect(
          midLaunchEnv.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName),
          isNot(exists),
        );
      },
    );

    test('WidgetPreviewStartCommand --headless --machine without --idle-timeout does not write session.json', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final fakeRunner = _FakeLifecycleResidentRunner();
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdServices: _FakeWidgetPreviewDtdServices(),
        flutterDeviceOverride: _FakeFlutterDevice(
          devFS: _FakeDevFS(baseUri: Uri.parse('http://127.0.0.1:9129')),
        ),
        fs: fs,
        residentRunnerOverride: fakeRunner,
      );

      final Future<void> runFuture = env.runner.run(const <String>[
        'widget-preview',
        'start',
        '--headless',
        '--machine',
      ]);
      await fakeRunner.started.future;
      expect(env.scaffoldDir.childFile(WidgetPreviewSessionInfo.kFileName), isNot(exists));

      await fakeRunner.exitApp();
      await runFuture;
    });

    test(
      'WidgetPreviewStartCommand writes daemon_error.txt when headless startup fails with ToolExit',
      () async {
        final FileSystem fs = MemoryFileSystem.test();
        final _StartCommandTestEnv env = setUpStartCommand(
          attachedDevices: const <Device>[],
          dtdServices: _FakeWidgetPreviewDtdServices(),
          fs: fs,
        );

        await expectLater(
          env.runner.run(const <String>[
            'widget-preview',
            'start',
            '--headless',
            '--idle-timeout=900',
          ]),
          throwsToolExit(message: WidgetPreviewStartCommand.kHeadlessBrowserNotFoundErrorMessage),
        );

        final File errorFile = env.scaffoldDir.childFile(kDaemonErrorFileName);
        expect(errorFile, exists);
        expect(
          errorFile.readAsStringSync(),
          WidgetPreviewStartCommand.kHeadlessBrowserNotFoundErrorMessage,
        );

        // Failures during verifyThenRunCommand (for example Cache.updateAll)
        // also write daemon_error.txt when .widget_preview already exists.
        final FileSystem cacheFailFs = MemoryFileSystem.test();
        final _StartCommandTestEnv cacheFailEnv = setUpStartCommand(
          cacheOverride: _FailingUpdateCache(fileSystem: cacheFailFs, flutterRoot: '/flutter'),
          dtdServices: _FakeWidgetPreviewDtdServices(),
          fs: cacheFailFs,
        );
        await expectLater(
          cacheFailEnv.runner.run(const <String>[
            'widget-preview',
            'start',
            '--headless',
            '--idle-timeout=900',
          ]),
          throwsToolExit(message: 'Failed to download web SDK'),
        );
        expect(
          cacheFailEnv.scaffoldDir.childFile(kDaemonErrorFileName).readAsStringSync(),
          'Failed to download web SDK',
        );

        // Ephemeral --headless --machine failures (without --idle-timeout) must
        // not write or clobber daemon_error.txt.
        final FileSystem ephemeralFailFs = MemoryFileSystem.test();
        final _StartCommandTestEnv ephemeralFailEnv = setUpStartCommand(
          attachedDevices: const <Device>[],
          dtdServices: _FakeWidgetPreviewDtdServices(),
          fs: ephemeralFailFs,
        );
        final File existingDaemonError = ephemeralFailEnv.scaffoldDir.childFile(
          kDaemonErrorFileName,
        )..writeAsStringSync('Prior warm daemon error');
        await expectLater(
          ephemeralFailEnv.runner.run(const <String>[
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ]),
          throwsToolExit(message: WidgetPreviewStartCommand.kHeadlessBrowserNotFoundErrorMessage),
        );
        expect(existingDaemonError.readAsStringSync(), 'Prior warm daemon error');
      },
    );

    test('skips postPreviewReloaded on no-op syncPreviews and onChangeDetected when WebMemoryFS revision is unchanged', () async {
      final FileSystem fs = MemoryFileSystem.test();
      final webMemoryFS = WebMemoryFS()
        ..writeFileBytes('packages/my_app/main.dart.lib.js', Uint8List.fromList(<int>[1, 2, 3]));
      final fakeLiveServer = _FakeCommitLiveServer();
      final fakeDevice = _FakeFlutterDevice(
        devFS: _FakeWebDevFS(
          baseUri: Uri.parse('http://localhost:1234'),
          webAssetServer: _FakeWebAssetServer(liveServer: fakeLiveServer, webMemoryFS: webMemoryFS),
        ),
      );
      var advanceRevisionOnRestart = false;
      var rejectHotReload = false;
      final fakeDtdServices = _FakeWidgetPreviewDtdServices();
      final fakeRunner = _FakeLifecycleResidentRunner(
        flutterDevices: <FlutterDevice>[fakeDevice],
        onRestart: (bool fullRestart) {
          if (!fullRestart && rejectHotReload) {
            return OperationResult(
              1,
              'Hot reload rejected',
              updateFSReport: UpdateFSReport(hotReloadRejected: true),
            );
          }
          if (advanceRevisionOnRestart) {
            webMemoryFS.incrementRevision();
          }
          return OperationResult.ok;
        },
      );
      const emptyPreviews = FlutterWidgetPreviews(
        namespaces: <String, String>{},
        previews: <FlutterWidgetPreviewDetails>[],
        scriptUris: <Uri>[],
      );
      final _StartCommandTestEnv env = setUpStartCommand(
        dtdServices: fakeDtdServices,
        flutterDeviceOverride: fakeDevice,
        fs: fs,
        lspPreviewDetectorOverride: _FakeLspPreviewDetector(
          onSyncPreviews: () async => emptyPreviews,
        ),
        residentRunnerOverride: fakeRunner,
      );

      final Future<void> runFuture = env.runner.run(const <String>['widget-preview', 'start']);
      await fakeRunner.started.future;
      expect(fakeLiveServer.committedFullRestarts, <bool>[false]);

      final SyncPreviewsResponse noopSync = await env.command.syncPreviews();
      expect(noopSync.compileSuccess, isTrue);
      expect(noopSync.reloaded, isFalse);
      expect(fakeDtdServices.postedReloadedEvents, isEmpty);
      expect(fakeLiveServer.committedFullRestarts, <bool>[false, false]);

      env.command.onChangeDetected(emptyPreviews);
      await pumpEventQueue();
      expect(fakeDtdServices.postedReloadedEvents, isEmpty);
      expect(fakeLiveServer.committedFullRestarts, <bool>[false, false, false]);

      advanceRevisionOnRestart = true;
      final SyncPreviewsResponse changedSync = await env.command.syncPreviews();
      expect(changedSync.compileSuccess, isTrue);
      expect(changedSync.reloaded, isTrue);
      expect(changedSync.fullRestart, isFalse);
      expect(fakeDtdServices.postedReloadedEvents, <bool>[false]);
      expect(fakeLiveServer.committedFullRestarts, <bool>[false, false, false, false]);

      rejectHotReload = true;
      final SyncPreviewsResponse restartSync = await env.command.syncPreviews();
      expect(restartSync.compileSuccess, isTrue);
      expect(restartSync.reloaded, isTrue);
      expect(restartSync.fullRestart, isTrue);
      expect(fakeDtdServices.postedReloadedEvents, <bool>[false, true]);
      expect(fakeLiveServer.committedFullRestarts, <bool>[false, false, false, false, true]);

      await fakeRunner.exitApp();
      await runFuture;
    });
  });
}

class _FakeWebPreviewDevice extends Fake implements Device {
  _FakeWebPreviewDevice({this.flutterDeviceOverride});

  final FlutterDevice? flutterDeviceOverride;

  @override
  String get id => 'chrome';

  @override
  String get name => 'Chrome';

  @override
  String get displayName => 'Chrome';

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.web_javascript;

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Future<FlutterDevice> createFlutterDevice({
    required BuildInfo buildInfo,
    required FlutterProject flutterProject,
    required ToolContext toolContext,
    DebuggingOptions? debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    ResidentCompilerFactory residentCompilerFactory = const ResidentCompilerFactory(),
    TargetModel? targetModelOverride,
    UrlTunneller? urlTunneller,
    String? userIdentifier,
  }) async => flutterDeviceOverride ?? _FakeFlutterDevice();

  @override
  DevFSWriter createDevFSWriter(ApplicationPackage? app, String? userIdentifier) =>
      throw UnimplementedError();
}

class _FakeCacheWithSdkVersion extends FakeCache {
  _FakeCacheWithSdkVersion({required super.fileSystem, required super.flutterRoot});

  @override
  String get dartSdkVersion => '0.0.0';
}

class _FailingUpdateCache extends _FakeCacheWithSdkVersion {
  _FailingUpdateCache({required super.fileSystem, required super.flutterRoot});

  @override
  Future<void> updateAll(Set<DevelopmentArtifact> requiredArtifacts, {bool offline = false}) async {
    if (requiredArtifacts.contains(DevelopmentArtifact.web)) {
      throwToolExit('Failed to download web SDK');
    }
  }
}

class _FakeLspPreviewDetector extends Fake implements LspPreviewDetector {
  _FakeLspPreviewDetector({this.onSyncPreviews, this.onWaitForAnalysis});

  final Future<FlutterWidgetPreviews?> Function()? onSyncPreviews;
  final Future<void> Function()? onWaitForAnalysis;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> waitForAnalysis() async {
    await onWaitForAnalysis?.call();
  }

  @override
  Future<FlutterWidgetPreviews?> syncPreviews() async => onSyncPreviews?.call();

  @override
  Future<void> dispose() async {}
}

class _FakeFlutterDevice extends Fake implements FlutterDevice {
  _FakeFlutterDevice({this.devFS});

  @override
  DevFS? devFS;
}

class _FakeCommitLiveServer extends Fake implements WidgetPreviewLiveServer {
  final committedFullRestarts = <bool>[];

  @override
  void recordReloadCommitted({required bool fullRestart}) {
    committedFullRestarts.add(fullRestart);
  }
}

class _FakeWebAssetServer extends Fake implements WebAssetServer {
  _FakeWebAssetServer({required this.liveServer, required this.webMemoryFS});

  @override
  final WidgetPreviewLiveServer? liveServer;

  @override
  final WebMemoryFS webMemoryFS;
}

class _FakeWebDevFS extends Fake implements WebDevFS {
  _FakeWebDevFS({required this.baseUri, required this.webAssetServer});

  @override
  final Uri baseUri;

  @override
  late WebAssetServer webAssetServer;
}

class _FakeDevFS extends Fake implements DevFS {
  _FakeDevFS({required this.baseUri});

  @override
  final Uri baseUri;
}

class _FakeLifecycleResidentRunner extends Fake implements ResidentRunner {
  _FakeLifecycleResidentRunner({
    this.exitGate,
    this.flutterDevices = const <FlutterDevice>[],
    this.onBeforeConnectionInfo,
    this.onRestart,
  });

  final Completer<void>? exitGate;
  @override
  final List<FlutterDevice> flutterDevices;
  final Future<void> Function()? onBeforeConnectionInfo;
  final OperationResult Function(bool fullRestart)? onRestart;
  final started = Completer<void>();
  final _finished = Completer<int>();
  int exitAppCount = 0;

  @override
  Future<int> run({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    String? route,
  }) async {
    appStartedCompleter?.complete();
    await onBeforeConnectionInfo?.call();
    connectionInfoCompleter?.complete(
      DebugConnectionInfo(
        devToolsUri: Uri.parse('http://127.0.0.1:9100'),
        wsUri: Uri.parse('ws://127.0.0.1:9101/ws'),
      ),
    );
    if (!started.isCompleted) {
      started.complete();
    }
    return 0;
  }

  @override
  Future<OperationResult> restart({
    bool fullRestart = false,
    bool? pause = false,
    String? reason,
    bool benchmarkMode = false,
  }) async => onRestart?.call(fullRestart) ?? OperationResult.ok;

  @override
  Future<int> waitForAppToFinish() => _finished.future;

  @override
  Future<void> exitApp() async {
    exitAppCount++;
    if (exitGate != null) {
      await exitGate!.future;
    }
    if (!_finished.isCompleted) {
      _finished.complete(0);
    }
  }
}
