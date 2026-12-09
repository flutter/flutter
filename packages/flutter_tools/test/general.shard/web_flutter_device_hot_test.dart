// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:dds/dds.dart';
import 'package:dwds/dwds.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/bundle.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/isolated/web_flutter_device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_device.dart';
import 'package:package_config/package_config.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart' hide FakeProcess;
import '../src/package_config.dart';
import '../src/test_build_system.dart';
import 'resident_runner_helpers.dart' show fakeVM, listViews;
import 'web_flutter_device_test_helpers.dart';

const _kDefaultWsUri = 'ws://127.0.0.1/abcd/';
const _kDefaultDevToolsUri = 'http://127.0.0.1/abcd/';
const _kDefaultDtdUri = 'ws://127.0.0.1/efgh/';
const _kIsolateId = '1';
const _kViewId = 'a';

const _kAttachLogExpectations = <VmServiceExpectation>[
  FakeVmServiceRequest(method: 'streamListen', args: <String, Object>{'streamId': 'Stdout'}),
  FakeVmServiceRequest(method: 'streamListen', args: <String, Object>{'streamId': 'Stderr'}),
];

const _kAttachIsolateExpectations = <VmServiceExpectation>[
  FakeVmServiceRequest(method: 'streamListen', args: <String, Object>{'streamId': 'Service'}),
  FakeVmServiceRequest(method: 'streamListen', args: <String, Object>{'streamId': 'Isolate'}),
  FakeVmServiceRequest(
    method: 'registerService',
    args: <String, Object>{'service': kReloadSourcesServiceName, 'alias': kFlutterToolAlias},
  ),
  FakeVmServiceRequest(
    method: 'registerService',
    args: <String, Object>{'service': kFlutterVersionServiceName, 'alias': kFlutterToolAlias},
  ),
  FakeVmServiceRequest(
    method: 'registerService',
    args: <String, Object>{'service': kFlutterMemoryInfoServiceName, 'alias': kFlutterToolAlias},
  ),
  FakeVmServiceRequest(method: 'streamListen', args: <String, Object>{'streamId': 'Extension'}),
];

const _kAttachExpectations = <VmServiceExpectation>[
  ..._kAttachLogExpectations,
  ..._kAttachIsolateExpectations,
];

const _kStartPausedAttachExpectations = <VmServiceExpectation>[
  FakeVmServiceRequest(
    method: 'setFlag',
    args: <String, Object>{'name': 'pause_isolates_on_start', 'value': 'true'},
  ),
  // Direct WebFlutterDevice construction bypasses WebDevice.createFlutterDevice,
  // so WebServerDevice.getLogReader returns NoOpDeviceLogReader.
  ..._kAttachIsolateExpectations,
];

void main() {
  late FakeAppConnection appConnection;
  late Config config;
  late FakeDebugConnection debugConnection;
  late FakeAnalytics fakeAnalytics;
  late FakeVmServiceHost fakeVmServiceHost;
  late FakeWebDevFS fakeWebDevFS;
  late FakeWebDevice fakeWebDevice;
  late MemoryFileSystem fileSystem;
  late BufferLogger logger;
  late FakeResidentCompiler residentCompiler;

  setUp(() {
    config = Config.test();
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    appConnection = FakeAppConnection();
    debugConnection = FakeDebugConnection()
      ..fakeVmServiceHost = (() => fakeVmServiceHost)
      ..uri = _kDefaultWsUri
      ..devToolsUri = _kDefaultDevToolsUri
      ..dtdUri = _kDefaultDtdUri;
    fakeWebDevFS = FakeWebDevFS(
      defaultResultBuilder: () =>
          ConnectionResult(appConnection, debugConnection, debugConnection.vmService),
    );
    fakeWebDevice = FakeWebDevice();
    residentCompiler = FakeResidentCompiler();
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fileSystem,
      fakeFlutterVersion: FakeFlutterVersion(),
    );
    setUpWebProject(fileSystem);
  });

  (HotRunner, WebFlutterDevice) createWebHotRunner({
    AssetBundleFactory? assetBundleFactory,
    BuildSystem? buildSystem,
    DebuggingOptions? debuggingOptions,
    Device? device,
    FlutterProject? flutterProject,
    bool hotMode = true,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    bool prePopulateDevFS = true,
    String? projectRootPath,
    bool stayResident = true,
    String? target,
    WebDebugConfig? webConfig,
  }) {
    final DebuggingOptions options = debuggingOptions ?? DebuggingOptions.enabled(BuildInfo.debug);
    final toolContext = FakeToolContext(
      config: config,
      fs: fileSystem,
      logger: logger,
      processManager: FakeProcessManager.any(),
      systemClock: SystemClock.fixed(DateTime(2001)),
    );
    final FlutterProject project =
        flutterProject ?? toolContext.projectFactory.fromDirectory(fileSystem.currentDirectory);
    final webFlutterDevice = WebFlutterDevice(
      device ?? fakeWebDevice,
      buildInfo: options.buildInfo,
      developmentShaderCompiler: const FakeShaderCompiler(),
      flutterProject: project,
      generator: residentCompiler,
      platformArgs: platformArgs,
      targetPlatform: TargetPlatform.web_javascript,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: toolContext,
      webConfig: webConfig ?? options.webConfig,
    );
    if (prePopulateDevFS) {
      webFlutterDevice.devFS = fakeWebDevFS;
    }
    final runner = HotRunner(
      <FlutterDevice>[webFlutterDevice],
      analytics: fakeAnalytics,
      applicationPackageFactory: createTestApplicationPackageFactory(toolContext),
      assetBundleFactory:
          assetBundleFactory ??
          createTestAssetBundleFactory(fileSystem: fileSystem, logger: logger),
      buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      debuggingOptions: options,
      featureFlags: TestFeatureFlags(),
      hotMode: hotMode,
      projectRootPath: projectRootPath,
      stayResident: stayResident,
      stopwatchFactory: FakeStopwatchFactory(),
      target: target ?? fileSystem.path.join('lib', 'main.dart'),
      toolContext: toolContext,
      xcode: null,
    );
    return (runner, webFlutterDevice);
  }

  Future<Future<int>> startAndAttach(HotRunner runner) async {
    final connectionInfo = Completer<DebugConnectionInfo>();
    final Future<int> runFuture = runner.run(connectionInfoCompleter: connectionInfo);
    await connectionInfo.future;
    return runFuture;
  }

  group('startup and attach', () {
    test('marks WebDevFS ready before startApp, completes appStartedCompleter before '
        'connectionInfoCompleter, preserves WebDeviceLogReader whitespace, and wires DTD and '
        'vmserviceOutFile', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachLogExpectations,
          FakeVmServiceStreamResponse(
            streamId: 'Stdout',
            event: vm_service.Event(
              timestamp: 0,
              kind: vm_service.EventStreams.kStdout,
              bytes: base64.encode(utf8.encode('    leading and trailing spaces    ')),
            ),
          ),
          FakeVmServiceStreamResponse(
            streamId: 'Stderr',
            event: vm_service.Event(
              timestamp: 0,
              kind: vm_service.EventStreams.kStderr,
              bytes: base64.encode(utf8.encode('stderr line')),
            ),
          ),
          ..._kAttachIsolateExpectations,
          FakeVmServiceStreamResponse(
            streamId: 'Extension',
            event: vm_service.Event(
              timestamp: 0,
              extensionKind: 'Flutter.Error',
              extensionData: vm_service.ExtensionData.parse(<String, Object?>{
                'errorsSinceReload': 0,
                'renderedErrorText': 'structured error text',
              }),
              kind: vm_service.EventStreams.kExtension,
            ),
          ),
        ],
      );
      fakeWebDevFS.autoConnect = false;
      fakeWebDevice.onStartApp = () {
        expect(fakeWebDevFS.wasMarkedReady, isTrue);
        expect(fakeWebDevFS.connectCalled, isTrue);
      };

      final (HotRunner runner, _) = createWebHotRunner(
        debuggingOptions: DebuggingOptions.enabled(
          BuildInfo.debug,
          printDtd: true,
          vmserviceOutFile: 'out/vmservice.txt',
        ),
      );

      expect(runner.canHotReload, isTrue);
      expect(runner.supportsRestart, isTrue);
      expect(runner.reloadIsRestart, isFalse);

      final appStartedCompleter = Completer<void>();
      final connectionInfoCompleter = Completer<DebugConnectionInfo>();
      final Future<int> runFuture = runner.run(
        appStartedCompleter: appStartedCompleter,
        connectionInfoCompleter: connectionInfoCompleter,
      );

      await appStartedCompleter.future;
      expect(connectionInfoCompleter.isCompleted, isFalse);
      expect(fakeAnalytics.sentEvents, isEmpty);

      fakeWebDevFS.resultCompleter.complete(
        ConnectionResult(appConnection, debugConnection, debugConnection.vmService),
      );
      final DebugConnectionInfo info = await connectionInfoCompleter.future;
      await pumpEventQueue();

      expect(appConnection.ranMain, isTrue);
      expect(info.wsUri.toString(), _kDefaultWsUri);
      expect(info.devToolsUri.toString(), _kDefaultDevToolsUri);
      expect(info.dtdUri.toString(), _kDefaultDtdUri);
      expect(fileSystem.file('out/vmservice.txt').readAsStringSync(), _kDefaultWsUri);
      expect(logger.statusText, contains('Debug service listening on $_kDefaultWsUri'));
      expect(
        logger.statusText,
        contains('The Dart Tooling Daemon is available at: $_kDefaultDtdUri'),
      );
      expect(logger.statusText, contains('    leading and trailing spaces    '));
      expect(logger.statusText, contains('stderr line'));
      expect(logger.statusText, contains('structured error text'));
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });

    test('sets pause_isolates_on_start and gates runMain on kResume with --start-paused', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kStartPausedAttachExpectations,
          const FakeVmServiceRequest(
            method: 'streamListen',
            args: <String, Object>{'streamId': 'Debug'},
          ),
          FakeVmServiceStreamResponse(
            streamId: 'Debug',
            event: vm_service.Event(kind: vm_service.EventKind.kResume, timestamp: 0),
          ),
        ],
      );
      final webServerDevice = WebServerDevice(logger: logger);
      final (HotRunner runner, _) = createWebHotRunner(
        device: webServerDevice,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug, startPaused: true),
      );
      final Future<int> runFuture = await startAndAttach(runner);

      expect(fakeWebDevFS.lastUseDebugExtension, isTrue);
      expect(appConnection.ranMain, isFalse);

      await runner.flutterDevices.single.vmService!.service.streamListen(
        vm_service.EventStreams.kDebug,
      );
      await pumpEventQueue();

      expect(appConnection.ranMain, isTrue);
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });

    test('reloadSources RPC propagates RPCError when hot reload fails', () async {
      final JsonRpcLoopback loopback = createJsonRpcLoopback(
        uri: _kDefaultWsUri,
        devToolsUri: _kDefaultDevToolsUri,
      );
      fakeWebDevFS = FakeWebDevFS(
        defaultResultBuilder: () =>
            ConnectionResult(appConnection, loopback.debugConnection, loopback.vmService),
      );

      final (HotRunner runner, _) = createWebHotRunner();
      final Future<int> runFuture = await startAndAttach(runner);

      // Force the next reload to fail during DevFS update.
      fakeWebDevFS.report = UpdateFSReport();
      loopback.input.add(
        json.encode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 'reload-req-1',
          'method': kReloadSourcesServiceName,
          'params': <String, Object?>{'isolateId': _kIsolateId},
        }),
      );
      await pumpEventQueue();

      expect(loopback.responses, hasLength(1));
      final Map<String, Object?> response = loopback.responses.single;
      expect(response['id'], 'reload-req-1');
      expect(response['result'], isNull);
      expect(
        response['error'],
        isA<Map<String, Object?>>().having(
          (Map<String, Object?> error) => error['code'],
          'code',
          vm_service.RPCErrorKind.kInternalError.code,
        ),
      );

      await runner.exit();
      expect(await runFuture, 0);
      await loopback.close();
    });

    test('logs missing web/ hint, respects no-launch-chrome, skips dart_plugin_registrant.dart, '
        'and forwards projectRootPath manifestPath and flavor to assetBundle', () async {
      fileSystem.directory('web').deleteSync(recursive: true);
      fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
      final Directory projectDir = fileSystem.directory('/custom_project')..createSync();
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: custom_project\n');
      projectDir.childFile('lib/main.dart').createSync(recursive: true);
      writePackageConfigFiles(
        directory: projectDir,
        mainLibName: 'custom_project',
        packages: <String, String>{'path_provider_linux': '../../path_provider_linux'},
      );
      final File dartPluginRegistrant =
          projectDir
              .childDirectory('.dart_tool')
              .childDirectory('flutter_build')
              .childFile('dart_plugin_registrant.dart')
            ..createSync(recursive: true);

      final FlutterProject project = FlutterProject.fromDirectoryTest(projectDir);
      final chromeDevice = FakeChromeDevice();
      final assetBundleFactory = FakeAssetBundleFactory();

      final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner(
        assetBundleFactory: assetBundleFactory,
        device: chromeDevice,
        debuggingOptions: DebuggingOptions.enabled(
          BuildInfo(
            .debug,
            'staging',
            treeShakeIcons: false,
            packageConfigPath: projectDir
                .childDirectory('.dart_tool')
                .childFile('package_config.json')
                .path,
          ),
          platformOptions: const <PlatformDebuggingOptions>[
            WebDebugConfig(
              devServerConfig: WebDevServerConfig(
                https: HttpsConfig(certPath: 'cert.pem', certKeyPath: 'key.pem'),
              ),
            ),
          ],
        ),
        flutterProject: project,
        platformArgs: const <String, Object?>{'no-launch-chrome': true},
        projectRootPath: projectDir.path,
        stayResident: false,
        target: projectDir.childDirectory('lib').childFile('main.dart').path,
      );

      expect(webDevice.useDwdsWebSocketConnection, isTrue);
      expect(runner.generateDartPluginRegistry, isFalse);

      expect(await runner.run(), 0);

      expect(
        logger.statusText,
        contains('This application is not configured to build on the web.'),
      );
      expect(chromeDevice.lastPlatformArgs!['no-launch-chrome'], isTrue);
      expect(chromeDevice.lastPlatformArgs!['uri'], 'https://localhost:12345');
      expect(dartPluginRegistrant.existsSync(), isTrue);
      expect(assetBundleFactory.bundle.lastNeedsBuildManifestPath, project.pubspecFile.path);
      expect(assetBundleFactory.bundle.lastBuildManifestPath, project.pubspecFile.path);
      expect(assetBundleFactory.bundle.lastFlavor, 'staging');
    });

    test('throws ToolExit on invalid devServerConfig ports', () async {
      for (final invalidPort in <int>[65536, -1]) {
        final (HotRunner runner, _) = createWebHotRunner(
          debuggingOptions: DebuggingOptions.enabled(
            BuildInfo.debug,
            platformOptions: <PlatformDebuggingOptions>[
              WebDebugConfig(devServerConfig: WebDevServerConfig(port: invalidPort)),
            ],
          ),
          stayResident: false,
        );

        await expectToolExitLater(runner.run(), matches('Invalid port: $invalidPort.*'));
        expect(await runner.waitForAppToFinish(), 1);
      }
    });

    test(
      'caches initial app.dill using DDC front-end options and fails cleanly on compile error',
      () async {
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
        const buildInfo = BuildInfo(
          .debug,
          null,
          trackWidgetCreation: true,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
          deprecatedJsInterop: true,
        );
        final (HotRunner runner, _) = createWebHotRunner(
          debuggingOptions: DebuggingOptions.enabled(buildInfo),
          stayResident: false,
        );
        runner.artifactDirectory.childFile('app.dill').writeAsStringSync('KERNEL_BYTES');

        expect(await runner.run(), 0);

        final String expectedCachePath = getDefaultCachedKernelPath(
          trackWidgetCreation: true,
          dartDefines: const <String>[],
          config: config,
          fileSystem: fileSystem,
          targetModel: TargetModel.dartdevc,
          extraFrontEndOptions: ddcFrontEndOptions(buildInfo),
        );
        expect(fileSystem.file(expectedCachePath).readAsStringSync(), 'KERNEL_BYTES');
        expect(ddcFrontEndOptions(buildInfo), containsAll(kDdcLibraryBundleFlags));

        final compiler = const ResidentCompilerFactory().create(
          targetPlatform: TargetPlatform.web_javascript,
          buildInfo: buildInfo,
          logger: BufferLogger.test(),
          processManager: FakeProcessManager.any(),
          artifacts: Artifacts.test(),
          platform: FakePlatform(),
          fileSystem: fileSystem,
          shutdownHooks: FakeShutdownHooks(),
          config: config,
        ) as DefaultResidentCompiler;
        expect(fileSystem.file(compiler.initializeFromDill).readAsStringSync(), 'KERNEL_BYTES');

        fakeWebDevFS.report = UpdateFSReport();
        final (HotRunner failingRunner, _) = createWebHotRunner();
        expect(await failingRunner.run(), 1);
        expect(await failingRunner.waitForAppToFinish(), 1);
        expect(logger.errorText, contains('Failed to compile application.'));
      },
    );

    test('updateDevFS sends DDC compile analytics only on initial compile across deprecatedJsInterop values', () async {
      final Uri mainUri = fileSystem.file(fileSystem.path.join('lib', 'main.dart')).uri;
      for (final deprecatedJsInterop in <bool?>[true, false, null]) {
        for (final succeeded in <bool>[true, false]) {
          fakeAnalytics.sentEvents.clear();
          fakeWebDevFS = FakeWebDevFS()..report = UpdateFSReport(success: succeeded);
          final buildInfo = BuildInfo(
            .debug,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
            deprecatedJsInterop: deprecatedJsInterop,
          );
          final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner(
            debuggingOptions: DebuggingOptions.enabled(buildInfo),
          );
          await webDevice.prepareHotLaunch(hotRunner: runner);

          for (var i = 0; i < 2; i += 1) {
            await webDevice.updateDevFS(
              dillOutputPath: 'app.dill',
              invalidatedFiles: const <Uri>[],
              mainUri: mainUri,
              packageConfig: PackageConfig.empty,
              pathToReload: 'app.dill',
            );
          }

          expect(fakeWebDevFS.resetCompilerHistory, <bool>[true, false]);
          if (deprecatedJsInterop == null) {
            expect(fakeAnalytics.sentEvents, isEmpty);
          } else {
            expect(fakeAnalytics.sentEvents, <Event>[
              Event.flutterBuildInfo(
                label: 'web-compile',
                buildType: 'web',
                command: 'run',
                settings: 'deprecatedJsInterop: $deprecatedJsInterop; web-compiler: ddc;',
                error: succeeded ? null : 'ddc-compile-failure',
              ),
            ]);
          }
          await webDevice.dispose();
        }
      }
    });

    test(
      'sends app.webLaunchUrl events and sets useDwdsWebSocketConnection for Chrome vs WebServer',
      () async {
        fakeWebDevFS.baseUri = Uri.parse('http://localhost:8765/app/');
        final GoogleChromeDevice chromeDevice = createChromeDevice(
          chromeTab: FakeChromeTab('index.html'),
          fileSystem: fileSystem,
          logger: logger,
        );

        // Direct WebFlutterDevice construction bypasses WebDevice.createFlutterDevice,
        // so GoogleChromeDevice.getLogReader returns NoOpDeviceLogReader.
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachIsolateExpectations.toList());
        final (HotRunner chromeRunner, WebFlutterDevice chromeWebDevice) = createWebHotRunner(
          device: chromeDevice,
          stayResident: false,
        );
        expect(chromeWebDevice.useDwdsWebSocketConnection, isFalse);
        expect(chromeRunner.debuggingEnabled, isTrue);

        expect(await chromeRunner.run(), 0);
        expect(
          logger.eventText,
          contains(
            json.encode(<String, Object>{
              'name': 'app.webLaunchUrl',
              'args': <String, Object>{'url': 'http://localhost:8765/app/', 'launched': true},
            }),
          ),
        );

        logger.clear();
        fakeWebDevFS = FakeWebDevFS(
          defaultResultBuilder: () =>
              ConnectionResult(appConnection, debugConnection, debugConnection.vmService),
        )..baseUri = Uri.parse('http://localhost:8765/app/');
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachIsolateExpectations.toList());
        final webServerDevice = WebServerDevice(logger: logger);
        final (HotRunner serverRunner, WebFlutterDevice serverWebDevice) = createWebHotRunner(
          device: webServerDevice,
          stayResident: false,
        );
        expect(serverWebDevice.useDwdsWebSocketConnection, isTrue);
        expect(serverRunner.debuggingEnabled, isTrue);
        expect(serverRunner.uri, fakeWebDevFS.baseUri);

        expect(await serverRunner.run(), 0);
        expect(
          logger.eventText,
          contains(
            json.encode(<String, Object>{
              'name': 'app.webLaunchUrl',
              'args': <String, Object>{'url': 'http://localhost:8765/app/', 'launched': false},
            }),
          ),
        );
      },
    );

    test(
      'respects hotMode: false (--debug --no-hot) in printHelp and service registration',
      () async {
        final (HotRunner defaultRunner, _) = createWebHotRunner();
        defaultRunner.printHelp(details: false);
        expect(logger.statusText, contains('Hot reload'));
        expect(logger.statusText, contains('Hot restart'));

        logger.clear();
        fakeVmServiceHost = FakeVmServiceHost(
          requests: <VmServiceExpectation>[
            ..._kAttachLogExpectations,
            const FakeVmServiceRequest(
              method: 'streamListen',
              args: <String, Object>{'streamId': 'Service'},
            ),
            const FakeVmServiceRequest(
              method: 'streamListen',
              args: <String, Object>{'streamId': 'Isolate'},
            ),
            const FakeVmServiceRequest(
              method: 'registerService',
              args: <String, Object>{
                'service': kFlutterVersionServiceName,
                'alias': kFlutterToolAlias,
              },
            ),
            const FakeVmServiceRequest(
              method: 'registerService',
              args: <String, Object>{
                'service': kFlutterMemoryInfoServiceName,
                'alias': kFlutterToolAlias,
              },
            ),
            const FakeVmServiceRequest(
              method: 'streamListen',
              args: <String, Object>{'streamId': 'Extension'},
            ),
          ],
        );

        final (HotRunner noHotRunner, _) = createWebHotRunner(hotMode: false);
        expect(noHotRunner.canHotReload, isFalse);
        expect(noHotRunner.supportsRestart, isFalse);

        noHotRunner.printHelp(details: false);
        expect(logger.statusText, isNot(contains('Hot reload')));
        expect(logger.statusText, isNot(contains('Hot restart')));

        final Future<int> runFuture = await startAndAttach(noHotRunner);
        expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

        await noHotRunner.exit();
        expect(await runFuture, 0);
      },
    );
  });

  group('deferred connection exception mapping', () {
    test('handleConnectionException maps web transport exceptions and rethrows unknown ones', () {
      final (_, WebFlutterDevice webDevice) = createWebHotRunner();
      final mappedCases = <(Exception, String, String?)>[
        (const WebSocketException('ws failed'), kExitMessage, 'WebSocketException'),
        (ChromeDebugException(<String, Object?>{'text': 'cdp failed'}), kExitMessage, 'cdp failed'),
        (AppConnectionException('app failed'), kExitMessage, 'AppConnectionException'),
        (const SocketException('socket failed'), kExitMessage, 'SocketException'),
        (const HttpException('http failed'), kExitMessage, 'HttpException'),
        (
          TimeoutException('timed out'),
          'Failed to connect to the web debug service.',
          'Failed to establish connection with the web debug service: TimeoutException: timed out',
        ),
        (DartDevelopmentServiceException.failedToStart(), kExitMessage, null),
        (
          DartDevelopmentServiceException.connectionIssue('upgrade failed'),
          kExitMessage,
          'upgrade failed',
        ),
      ];

      for (final (Exception error, String expectedExit, String? expectedLog) in mappedCases) {
        logger.clear();
        expect(
          () => webDevice.handleConnectionException(error, StackTrace.empty),
          throwsToolExit(message: expectedExit),
        );
        if (expectedLog == null) {
          expect(logger.errorText, isEmpty);
        } else {
          expect(logger.errorText, contains(expectedLog));
        }
      }

      final unknown = Exception('unexpected dwds exception');
      expect(
        () => webDevice.handleConnectionException(unknown, StackTrace.empty),
        throwsA(unknown),
      );
    });

    test('routes WebDevFS.connect exceptions through handleConnectionException and calls appFailedToStart', () async {
      fakeWebDevFS.exception = const WebSocketException('ws failed');
      final (HotRunner runner, _) = createWebHotRunner();

      await expectLater(runner.run(), throwsToolExit(message: kExitMessage));
      expect(await runner.waitForAppToFinish(), 1);
      expect(logger.errorText, contains('WebSocketException'));

      fakeWebDevFS = FakeWebDevFS()..error = StateError('unexpected state error');
      final (HotRunner errorRunner, _) = createWebHotRunner();
      await expectLater(errorRunner.run(), throwsStateError);
    });
  });

  group('hot reload', () {
    test('reloads sources, evicts dirty assets without setAssetDirectory, shaders, or '
        'getIsolatePauseEvent, reassembles isolate, and reports timing analytics', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachExpectations,
          FakeVmServiceRequest(method: 'getVM', jsonResponse: fakeVM.toJson()),
          const FakeVmServiceRequest(
            method: kReloadSourcesServiceName,
            args: <String, Object>{'isolateId': _kIsolateId},
            jsonResponse: <String, Object>{'type': 'ReloadReport', 'success': true},
          ),
          listViews,
          const FakeVmServiceRequest(
            method: '_flutter.reloadAssetFonts',
            args: <String, Object>{'isolateId': _kIsolateId, 'viewId': _kViewId},
            jsonResponse: <String, Object>{'type': 'Success'},
          ),
          const FakeVmServiceRequest(
            method: 'ext.flutter.evict',
            args: <String, Object>{'isolateId': _kIsolateId, 'value': 'assets/logo.png'},
            jsonResponse: <String, Object>{'type': 'Success'},
          ),
          listViews,
          const FakeVmServiceRequest(
            method: 'ext.flutter.reassemble',
            args: <String, Object>{'isolateId': _kIsolateId},
            jsonResponse: <String, Object>{'type': 'Success'},
          ),
        ],
      );

      fakeWebDevFS.assetPathsToEvict.add('assets/logo.png');
      fakeWebDevFS.shaderPathsToEvict.add('shaders/ink.frag');
      fakeWebDevFS.didUpdateFontManifest = true;

      final (HotRunner runner, _) = createWebHotRunner();
      final Future<int> runFuture = await startAndAttach(runner);

      expect(fakeWebDevFS.resetCompilerHistory, <bool>[true]);

      final OperationResult reloadOk = await runner.restart();
      expect(reloadOk.isOk, isTrue);
      expect(fakeWebDevFS.resetCompilerHistory, <bool>[true, false]);
      expect(fakeWebDevFS.assetPathsToEvict, isEmpty);
      expect(fakeWebDevFS.shaderPathsToEvict, isEmpty);
      expect(fakeWebDevFS.didUpdateFontManifest, isFalse);
      expect(logger.statusText, matches(r'Reloaded application in \d+ms'));
      expect(
        fakeAnalytics.sentEvents,
        containsAll(<Event>[
          Event.timing(workflow: 'hot', variableName: 'reload', elapsedMilliseconds: 0),
          Event.hotRunnerInfo(
            label: 'reload',
            targetPlatform: 'web-javascript',
            sdkName: 'Flutter Tools',
            emulator: false,
            fullRestart: false,
            overallTimeInMs: 0,
            finalLibraryCount: 0,
            syncedLibraryCount: 0,
            syncedClassesCount: 0,
            syncedProceduresCount: 0,
            syncedBytes: 0,
            invalidatedSourcesCount: 0,
            transferTimeInMs: 0,
            compileTimeInMs: 0,
            findInvalidatedTimeInMs: 0,
            scannedSourcesCount: 0,
            reassembleTimeInMs: 0,
            reloadVMTimeInMs: 0,
          ),
        ]),
      );
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });

    test(
      'rejects compiler and sends reload-reject analytics on compile-time hot reload rejection',
      () async {
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
        final (HotRunner runner, _) = createWebHotRunner();
        final Future<int> runFuture = await startAndAttach(runner);

        fakeWebDevFS.report = UpdateFSReport(hotReloadRejected: true);
        final OperationResult compileRejected = await runner.restart();
        expect(compileRejected.code, 1);
        expect(residentCompiler.rejectCount, 1);
        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.hotRunnerInfo(
              label: 'reload-reject',
              targetPlatform: 'web-javascript',
              sdkName: 'Flutter Tools',
              emulator: false,
              fullRestart: false,
            ),
          ),
        );

        await runner.exit();
        expect(await runFuture, 0);
      },
    );

    test('surfaces runtime ReloadReport rejection notices', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachExpectations,
          FakeVmServiceRequest(method: 'getVM', jsonResponse: fakeVM.toJson()),
          const FakeVmServiceRequest(
            method: kReloadSourcesServiceName,
            args: <String, Object>{'isolateId': _kIsolateId},
            jsonResponse: <String, Object>{
              'type': 'ReloadReport',
              'success': false,
              'notices': <Object>[
                <String, Object>{'message': 'Const field changed'},
              ],
            },
          ),
        ],
      );

      final (HotRunner runner, _) = createWebHotRunner();
      final Future<int> runFuture = await startAndAttach(runner);

      final OperationResult runtimeRejected = await runner.restart();
      expect(runtimeRejected.code, 1);
      expect(runtimeRejected.message, contains('Const field changed'));
      expect(residentCompiler.rejectCount, 1);
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });

    test('returns non-zero OperationResult when flutterReassemble fails', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachExpectations,
          FakeVmServiceRequest(method: 'getVM', jsonResponse: fakeVM.toJson()),
          const FakeVmServiceRequest(
            method: kReloadSourcesServiceName,
            args: <String, Object>{'isolateId': _kIsolateId},
            jsonResponse: <String, Object>{'type': 'ReloadReport', 'success': true},
          ),
          listViews,
          FakeVmServiceRequest(
            method: 'ext.flutter.reassemble',
            args: const <String, Object>{'isolateId': _kIsolateId},
            error: FakeRPCError(code: vm_service.RPCErrorKind.kInternalError.code),
          ),
        ],
      );

      final (HotRunner runner, _) = createWebHotRunner();
      final Future<int> runFuture = await startAndAttach(runner);

      final OperationResult reassembleFailed = await runner.restart();
      expect(reassembleFailed.code, 1);
      expect(logger.errorText, contains('Reassembling test failed:'));
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });
  });

  group('hot restart', () {
    test('restarts without resetting compiler, honors registered service method, '
        'supports non-lib entrypoints, and cleans up generated entrypoint dir on exit', () async {
      fileSystem.file(fileSystem.path.join('web', 'custom_main.dart')).createSync(recursive: true);
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachLogExpectations,
          FakeVmServiceStreamResponse(
            streamId: 'Service',
            event: vm_service.Event(
              timestamp: 0,
              kind: vm_service.EventKind.kServiceRegistered,
              service: kHotRestartServiceName,
              method: 's0.hotRestart',
            ),
          ),
          ..._kAttachIsolateExpectations,
          const FakeVmServiceRequest(
            method: 's0.hotRestart',
            jsonResponse: <String, Object>{'type': 'Success'},
          ),
        ],
      );

      final (HotRunner runner, _) = createWebHotRunner(
        target: fileSystem.path.join('web', 'custom_main.dart'),
      );
      final Future<int> runFuture = await startAndAttach(runner);

      expect(
        residentCompiler.addedFileSystemRoots,
        containsAll(<String>[
          fileSystem.file(fileSystem.path.join('web', 'custom_main.dart')).absolute.parent.path,
          fileSystem.directory('test').absolute.path,
        ]),
      );
      final File generatedEntrypoint = fileSystem.file(fakeWebDevFS.mainUri);
      expect(generatedEntrypoint.existsSync(), isTrue);
      final String entrypointContents = generatedEntrypoint.readAsStringSync();
      expect(entrypointContents, contains('// Flutter web bootstrap script'));
      expect(entrypointContents, contains("import 'dart:ui_web' as ui_web;"));
      expect(entrypointContents, contains('await ui_web.bootstrapEngine('));
      expect(entrypointContents, contains("import 'org-dartlang-app:///custom_main.dart'"));

      final OperationResult restartOk = await runner.restart(fullRestart: true);
      expect(restartOk.isOk, isTrue);
      expect(fakeWebDevFS.resetCompilerHistory, <bool>[true, false]);
      expect(fakeWebDevFS.fullRestartHistory, <bool>[true, true]);
      expect(logger.statusText, matches(r'Restarted application in \d+ms\.'));
      expect(
        fakeAnalytics.sentEvents,
        containsAll(<Object>[
          isA<Event>()
              .having((Event e) => e.eventName.label, 'eventName', 'timing')
              .having((Event e) => e.eventData['workflow'], 'workflow', 'hot')
              .having(
                (Event e) => e.eventData['variableName'],
                'variableName',
                'web-incremental-restart',
              ),
          Event.hotRunnerInfo(
            label: 'restart',
            targetPlatform: 'web-javascript',
            sdkName: 'Flutter Tools',
            emulator: false,
            fullRestart: true,
            overallTimeInMs: 0,
            syncedBytes: 0,
            invalidatedSourcesCount: 0,
            transferTimeInMs: 0,
            compileTimeInMs: 0,
            findInvalidatedTimeInMs: 0,
            scannedSourcesCount: 0,
          ),
        ]),
      );
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
      expect(generatedEntrypoint.parent.existsSync(), isFalse);
    });

    test(
      'rejects compiler and sends restart-failed analytics when hot restart recompile fails',
      () async {
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
        final (HotRunner runner, _) = createWebHotRunner();
        final Future<int> runFuture = await startAndAttach(runner);

        fakeWebDevFS.report = UpdateFSReport();
        final OperationResult compileFailed = await runner.restart(fullRestart: true);
        expect(compileFailed.code, 1);
        expect(residentCompiler.rejectCount, 1);
        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.hotRunnerInfo(
              label: 'restart-failed',
              targetPlatform: 'web-javascript',
              sdkName: 'Flutter Tools',
              emulator: false,
              fullRestart: true,
            ),
          ),
        );

        await runner.exit();
        expect(await runFuture, 0);
      },
    );

    test('treats non-RPCError Failed hotRestart response as non-fatal and recovers after failed recompile', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachIsolateExpectations,
          const FakeVmServiceRequest(
            method: kHotRestartServiceName,
            jsonResponse: <String, Object>{'type': 'Failed'},
          ),
          const FakeVmServiceRequest(
            method: kHotRestartServiceName,
            jsonResponse: <String, Object>{'type': 'Success'},
          ),
        ],
      );
      final webServerDevice = WebServerDevice(logger: logger);
      final (HotRunner runner, _) = createWebHotRunner(device: webServerDevice);
      final Future<int> runFuture = await startAndAttach(runner);

      final OperationResult nonFatal = await runner.restart(fullRestart: true);
      expect(nonFatal.code, 0);
      expect(nonFatal.fatal, isFalse);

      // Failed recompile resets _isRestarting so subsequent restarts proceed.
      fakeWebDevFS.report = UpdateFSReport();
      final OperationResult failedCompile = await runner.restart(fullRestart: true);
      expect(failedCompile.code, 1);

      fakeWebDevFS.report = UpdateFSReport(success: true);
      final OperationResult recovered = await runner.restart(fullRestart: true);
      expect(recovered.code, 0);
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });

    test('marks internal RPCError during hot restart as fatal', () async {
      fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          ..._kAttachExpectations,
          FakeVmServiceRequest(
            method: kHotRestartServiceName,
            error: FakeRPCError(code: vm_service.RPCErrorKind.kInternalError.code),
          ),
        ],
      );

      final (HotRunner runner, _) = createWebHotRunner();
      final Future<int> runFuture = await startAndAttach(runner);

      final OperationResult fatalError = await runner.restart(fullRestart: true);
      expect(fatalError.code, 1);
      expect(fatalError.fatal, isTrue);
      expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });
  });

  group('zero connected clients and concurrency', () {
    test(
      'prints kNoClientConnectedMessage before any client attaches and guards concurrent restarts',
      () async {
        fakeWebDevFS.autoConnect = false;
        final (HotRunner runner, _) = createWebHotRunner();
        final appStarted = Completer<void>();
        final Future<int> runFuture = runner.run(appStartedCompleter: appStarted);
        await appStarted.future;

        final Future<OperationResult> firstRestart = runner.restart(fullRestart: true);
        final OperationResult concurrentRestart = await runner.restart();
        expect(concurrentRestart.code, 1);
        expect(concurrentRestart.message, 'A restart is already in progress.');

        final OperationResult firstResult = await firstRestart;
        expect(firstResult.isOk, isTrue);
        expect(logger.statusText, contains(kNoClientConnectedMessage));
        expect(fakeAnalytics.sentEvents, isEmpty);

        await runner.exit();
        expect(await runFuture, 0);
      },
    );

    test(
      'reloadDeviceSources and performRestart handle zero-client states and RPC errors',
      () async {
        final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner();

        expect(await webDevice.reloadDeviceSources('main.dart'), isNull);
        expect(await webDevice.performRestart(runner: runner), isFalse);

        final emptyIsolatesVM = vm_service.VM(
          isolates: <vm_service.IsolateRef>[],
          pid: 1,
          hostCPU: '',
          isolateGroups: <vm_service.IsolateGroupRef>[],
          targetCPU: '',
          startTime: 0,
          name: 'dart',
          architectureBits: 64,
          operatingSystem: '',
          version: '',
          systemIsolateGroups: <vm_service.IsolateGroupRef>[],
          systemIsolates: <vm_service.IsolateRef>[],
        );
        final vmHost = FakeVmServiceHost(
          requests: <VmServiceExpectation>[
            FakeVmServiceRequest(method: 'getVM', jsonResponse: emptyIsolatesVM.toJson()),
            FakeVmServiceRequest(method: 'getVM', jsonResponse: fakeVM.toJson()),
            FakeVmServiceRequest(
              method: kReloadSourcesServiceName,
              args: const <String, Object>{'isolateId': _kIsolateId},
              error: FakeRPCError(code: vm_service.RPCErrorKind.kIsolateCannotReload.code),
            ),
            FakeVmServiceRequest(
              method: kHotRestartServiceName,
              error: FakeRPCError(code: vm_service.RPCErrorKind.kIsolateCannotReload.code),
            ),
            FakeVmServiceRequest(
              method: kHotRestartServiceName,
              error: FakeRPCError(code: vm_service.RPCErrorKind.kServerError.code),
            ),
            FakeVmServiceRequest(
              method: kHotRestartServiceName,
              error: FakeRPCError(code: vm_service.RPCErrorKind.kInternalError.code),
            ),
          ],
        );
        webDevice.vmService = vmHost.vmService;

        expect(await webDevice.reloadDeviceSources('main.dart'), isNull);
        expect(await webDevice.reloadDeviceSources('main.dart'), isNull);
        expect(await webDevice.performRestart(runner: runner), isFalse);
        expect(await webDevice.performRestart(runner: runner), isFalse);
        await expectLater(
          webDevice.performRestart(runner: runner),
          throwsA(
            isA<vm_service.RPCError>().having(
              (vm_service.RPCError e) => e.code,
              'code',
              vm_service.RPCErrorKind.kInternalError.code,
            ),
          ),
        );
        expect(vmHost.hasRemainingExpectations, isFalse);
      },
    );

    test('guards performRestart and reloadDeviceSources on vmService == null mid-attach', () async {
      final pauseAttach = Completer<void>();
      final reachedServiceStream = Completer<void>();
      final JsonRpcLoopback loopback = createJsonRpcLoopback(
        uri: _kDefaultWsUri,
        onMethod: (String method, Map<String, Object?>? params) async {
          if (method == 'streamListen' && params?['streamId'] == 'Service') {
            reachedServiceStream.complete();
            await pauseAttach.future;
          }
        },
      );
      fakeWebDevFS = FakeWebDevFS(
        defaultResultBuilder: () =>
            ConnectionResult(appConnection, loopback.debugConnection, loopback.vmService),
      );

      final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner();
      final connectionInfoCompleter = Completer<DebugConnectionInfo>();
      final Future<int> runFuture = runner.run(connectionInfoCompleter: connectionInfoCompleter);

      // Wait until _connectDebug has resolved and attachDeferredConnection is mid-await
      // before vmService is assigned.
      await reachedServiceStream.future;
      expect(webDevice.vmService, isNull);

      final OperationResult midAttachReload = await runner.restart();
      expect(midAttachReload.isOk, isTrue);
      expect(midAttachReload.noClientsConnected, isTrue);

      final OperationResult midAttachRestart = await runner.restart(fullRestart: true);
      expect(midAttachRestart.isOk, isTrue);
      expect(midAttachRestart.noClientsConnected, isTrue);

      pauseAttach.complete();
      await connectionInfoCompleter.future;
      expect(webDevice.vmService, isNotNull);

      await runner.exit();
      expect(await runFuture, 0);
      await loopback.close();
    });

    test('aborts attach without setting vmService, leaking subscriptions, or re-entering device.dispose when disposed mid-attach', () async {
      final pauseAttach = Completer<void>();
      final reachedServiceStream = Completer<void>();
      final methodsAfterDispose = <String>[];
      var disposed = false;
      final JsonRpcLoopback loopback = createJsonRpcLoopback(
        uri: _kDefaultWsUri,
        onMethod: (String method, Map<String, Object?>? params) async {
          if (disposed) {
            methodsAfterDispose.add(method);
          }
          if (method == 'streamListen' && params?['streamId'] == 'Service') {
            reachedServiceStream.complete();
            await pauseAttach.future;
          }
        },
      );
      fakeWebDevFS = FakeWebDevFS(
        defaultResultBuilder: () =>
            ConnectionResult(appConnection, loopback.debugConnection, loopback.vmService),
      );

      final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner();
      final connectionInfoCompleter = Completer<DebugConnectionInfo>();
      final Future<int> runFuture = runner.run(connectionInfoCompleter: connectionInfoCompleter);

      await reachedServiceStream.future;
      disposed = true;
      await webDevice.dispose();

      pauseAttach.complete();
      await pumpEventQueue();

      expect(webDevice.vmService, isNull);
      expect(connectionInfoCompleter.isCompleted, isFalse);
      expect(appConnection.ranMain, isFalse);
      expect(methodsAfterDispose, isEmpty);
      expect(fakeWebDevice.disposeCount, 1);

      await runner.exit();
      expect(await runFuture, 0);
      await loopback.close();
    });

    test('returns cleanly without throwing when deferred connection completes with null', () async {
      fakeWebDevFS.autoConnect = false;
      final (HotRunner runner, WebFlutterDevice webDevice) = createWebHotRunner();
      final appStarted = Completer<void>();
      final connectionInfo = Completer<DebugConnectionInfo>();
      final Future<int> runFuture = runner.run(
        appStartedCompleter: appStarted,
        connectionInfoCompleter: connectionInfo,
      );
      await appStarted.future;

      fakeWebDevFS.resultCompleter.complete();
      await pumpEventQueue();

      expect(webDevice.vmService, isNull);
      expect(connectionInfo.isCompleted, isFalse);

      await runner.exit();
      expect(await runFuture, 0);
    });
  });

  group('shutdown, detach, and capabilities', () {
    test('triggers onServiceDisconnected and cleans up Chrome tab and DevFS when debugConnection.onDone completes', () async {
      final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
      final GoogleChromeDevice chromeDevice = createChromeDevice(
        chromeTab: chromeTab,
        fileSystem: fileSystem,
        logger: logger,
      );

      fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachIsolateExpectations.toList());
      final (HotRunner runner, _) = createWebHotRunner(device: chromeDevice);
      final Future<int> runFuture = await startAndAttach(runner);

      debugConnection.completer.complete();
      expect(await runFuture, 0);
      expect(logger.statusText, contains('Lost connection to device.'));
      expect(chromeTab.connection.wasClosed, isTrue);
      expect(fakeWebDevFS.wasDestroyed, isTrue);
    });

    test(
      'keeps exit() idempotent without closing debugConnection and rejects post-exit restarts',
      () async {
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
        final (HotRunner runner, _) = createWebHotRunner();
        final Future<int> runFuture = await startAndAttach(runner);

        await runner.exit();
        await runner.exit();
        expect(await runFuture, 0);
        expect(fakeWebDevice.stopCount, 1);
        expect(debugConnection.didClose, isFalse);

        final OperationResult afterExit = await runner.restart();
        expect(afterExit.code, 1);
        expect(afterExit.message, 'Application has exited.');
      },
    );

    test(
      'leaves application running when detach() is followed by debugConnection.onDone or exit()',
      () async {
        fakeVmServiceHost = FakeVmServiceHost(requests: _kAttachExpectations.toList());
        final (HotRunner runner, _) = createWebHotRunner();
        final Future<int> runFuture = await startAndAttach(runner);

        expect(fakeWebDevice.isRunning, isTrue);
        await runner.detach();
        expect(runner.stopAppDuringCleanup, isFalse);
        debugConnection.completer.complete();
        await runner.exit();
        await runner.cleanupAtFinish();

        expect(await runFuture, 0);
        expect(fakeWebDevice.isRunning, isTrue);
        expect(fakeWebDevice.stopCount, 0);
      },
    );

    test('reports web capabilities, runner selection, and confirmAssetDirectory no-op', () async {
      final (_, WebFlutterDevice debugJs) = createWebHotRunner();
      expect(debugJs.supportsPerformanceOverlay, isFalse);
      expect(debugJs.supportsVmServiceScreenshot, isTrue);
      expect(debugJs.supportsDebugRuntime, isTrue);
      expect(debugJs.supportsProfileServiceProtocol, isFalse);
      expect(debugJs.usesSharedDartPluginRegistry, isFalse);
      expect(debugJs.supportsShaderReload, isFalse);
      expect(debugJs.supportsIsolatePauseEventLookup, isFalse);
      expect(debugJs.usesHotRunner(hotMode: true), isTrue);
      expect(debugJs.usesHotRunner(hotMode: false), isTrue);
      expect(debugJs.launchDevToolsInBrowser(), isTrue);

      await debugJs.confirmAssetDirectory(<FlutterView>[]);
      expect(fakeWebDevFS.hasSetAssetDirectory, isFalse);

      final (_, WebFlutterDevice debugWasm) = createWebHotRunner(
        webConfig: const WebDebugConfig(useWasm: true),
      );
      expect(debugWasm.supportsDebugRuntime, isFalse);
      expect(debugWasm.usesHotRunner(hotMode: true), isFalse);
      expect(debugWasm.launchDevToolsInBrowser(), isFalse);

      final (_, WebFlutterDevice profileJs) = createWebHotRunner(
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.profile),
      );
      expect(profileJs.supportsDebugRuntime, isTrue);
      expect(profileJs.usesHotRunner(hotMode: true), isFalse);
      expect(profileJs.launchDevToolsInBrowser(), isFalse);
    });

    test(
      'invokeExtensionRpcOnFirstView dispatches directly without listViews or isolateId',
      () async {
        final vmHost = FakeVmServiceHost(
          requests: <VmServiceExpectation>[
            const FakeVmServiceRequest(
              method: 'ext.flutter.activeDevToolsServerAddress',
              args: <String, Object>{'value': 'http://127.0.0.1:9100'},
              jsonResponse: <String, Object>{'type': 'Success'},
            ),
          ],
        );
        final (_, WebFlutterDevice webDevice) = createWebHotRunner();
        webDevice.vmService = vmHost.vmService;

        await webDevice.invokeExtensionRpcOnFirstView(
          'ext.flutter.activeDevToolsServerAddress',
          params: const <String, Object?>{'value': 'http://127.0.0.1:9100'},
        );
        expect(vmHost.hasRemainingExpectations, isFalse);
      },
    );

    test(
      'takeVmServiceScreenshot decodes base64 PNG data and returns null on missing service or data',
      () async {
        final (_, WebFlutterDevice webDevice) = createWebHotRunner();

        expect(await webDevice.takeVmServiceScreenshot(), isNull);

        final expectedBytes = <int>[137, 80, 78, 71];
        final screenshotHost = FakeVmServiceHost(
          requests: <VmServiceExpectation>[
            FakeVmServiceRequest(
              method: 'ext.dwds.screenshot',
              jsonResponse: <String, Object>{
                'type': 'Success',
                'data': base64.encode(expectedBytes),
              },
            ),
            FakeVmServiceRequest(
              method: 'ext.dwds.screenshot',
              error: FakeRPCError(code: vm_service.RPCErrorKind.kServiceDisappeared.code),
            ),
            const FakeVmServiceRequest(
              method: 'ext.dwds.screenshot',
              jsonResponse: <String, Object>{'type': 'Success'},
            ),
            const FakeVmServiceRequest(
              method: 'ext.dwds.screenshot',
              jsonResponse: <String, Object>{'type': 'Success', 'data': 42},
            ),
          ],
        );
        webDevice.vmService = screenshotHost.vmService;

        expect(await webDevice.takeVmServiceScreenshot(), expectedBytes);
        expect(await webDevice.takeVmServiceScreenshot(), isNull);
        expect(await webDevice.takeVmServiceScreenshot(), isNull);
        expect(await webDevice.takeVmServiceScreenshot(), isNull);
        expect(screenshotHost.hasRemainingExpectations, isFalse);
      },
    );
  });
}
