// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/common.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart';
import '../src/test_build_system.dart';
import 'hot_shared.dart';
import 'resident_runner_helpers.dart' as runner_helpers;

void main() {
  test('defaultReloadSourcesHelper() handles empty DeviceReloadReports)', () {
    defaultReloadSourcesHelper(
      _FakeHotRunner(),
      <FlutterDevice?>[_FakeFlutterDevice()],
      false,
      const <String, dynamic>{},
      'android',
      'flutter-sdk',
      false,
      'test-reason',
      const NoOpAnalytics(),
    );
  });

  group('DevFS session ownership', () {
    late FakeToolContext toolContext;
    late Set<String> activeDevFileSystems;
    late String runDevFS;

    _DevFSTrackingFlutterDevice createDevice({FakeVmServiceRequest? postSyncListViews}) {
      final vmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          runner_helpers.listViews,
          postSyncListViews ?? runner_helpers.listViews,
        ],
      );
      addTearDown(vmServiceHost.vmService.dispose);
      return _DevFSTrackingFlutterDevice(activeDevFileSystems)
        ..device = FakeDevice()
        ..testUri = runner_helpers.testUri
        ..vmServiceHost = (() => vmServiceHost);
    }

    HotRunner createRunner(List<FlutterDevice> devices) {
      return runner_helpers.createHotRunner(
        devices,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        target: 'main.dart',
        toolContext: toolContext,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        projectFileInvalidator: runner_helpers.FakeProjectFileInvalidator(),
      );
    }

    setUp(() async {
      final fileSystem = MemoryFileSystem.test();
      fileSystem.currentDirectory = fileSystem.directory('/app')..createSync();
      fileSystem.file('main.dart').createSync();
      toolContext = FakeToolContext(fs: fileSystem, platform: FakePlatform());
      activeDevFileSystems = <String>{};

      final HotRunner run = createRunner(<FlutterDevice>[createDevice()]);
      final runStarted = Completer<void>();
      final Future<int> runResult = run.run(appStartedCompleter: runStarted);
      addTearDown(() async {
        await run.detach();
        expect(await runResult, 0);
      });
      await runStarted.future;
      runDevFS = activeDevFileSystems.single;
    });

    test('Overlapping attaches clean up only their own DevFS', () async {
      final HotRunner firstAttach = createRunner(<FlutterDevice>[createDevice()]);
      final HotRunner secondAttach = createRunner(<FlutterDevice>[createDevice()]);
      final firstStarted = Completer<void>();
      final secondStarted = Completer<void>();
      final Future<int> firstResult = firstAttach.attach(appStartedCompleter: firstStarted);
      final Future<int> secondResult = secondAttach.attach(appStartedCompleter: secondStarted);
      await Future.wait(<Future<void>>[firstStarted.future, secondStarted.future]);
      expect(activeDevFileSystems, hasLength(3));

      await secondAttach.detach();
      expect(await secondResult, 0);
      expect(activeDevFileSystems, hasLength(2));

      await firstAttach.detach();
      expect(await firstResult, 0);
      expect(activeDevFileSystems, <String>{runDevFS});
    });

    test('An attach that fails to sync cleans up its own DevFS', () async {
      final _DevFSTrackingFlutterDevice device = createDevice()..report = UpdateFSReport();
      final HotRunner attach = createRunner(<FlutterDevice>[device]);

      expect(await attach.attach(), 3);
      expect(activeDevFileSystems, <String>{runDevFS});
    });

    test('An attach that throws during sync cleans up its own DevFS', () async {
      final error = Exception('DevFS sync failed');
      final _DevFSTrackingFlutterDevice device = createDevice()..reportError = error;
      final HotRunner attach = createRunner(<FlutterDevice>[device]);

      await expectLater(attach.attach(), throwsA(same(error)));
      expect(activeDevFileSystems, <String>{runDevFS});
    });

    test(
      'An attach that fails to initialize DevFS on a second device cleans up the first',
      () async {
        final HotRunner attach = createRunner(<FlutterDevice>[
          createDevice(),
          createDevice()..devFSSetupError = DevFSException('DevFS setup failed'),
        ]);

        expect(await attach.attach(), 3);
        expect(activeDevFileSystems, <String>{runDevFS});
      },
    );

    test('An unexpected setup exception on a second device cleans up the first', () async {
      final error = Exception('Unexpected DevFS setup error');
      final HotRunner attach = createRunner(<FlutterDevice>[
        createDevice(),
        createDevice()..devFSSetupError = error,
      ]);

      await expectLater(attach.attach(), throwsA(same(error)));
      expect(activeDevFileSystems, <String>{runDevFS});
    });

    test('An attach that fails to list Flutter views after sync cleans up DevFS', () async {
      const errorMessage = 'Failed to list Flutter views';
      final _DevFSTrackingFlutterDevice device = createDevice(
        postSyncListViews: FakeVmServiceRequest(
          method: runner_helpers.listViews.method,
          error: FakeRPCError(
            code: vm_service.RPCErrorKind.kInternalError.code,
            error: errorMessage,
          ),
        ),
      );
      final HotRunner attach = createRunner(<FlutterDevice>[device]);

      await expectLater(
        attach.attach(),
        throwsA(
          isA<vm_service.RPCError>().having((error) => error.message, 'message', errorMessage),
        ),
      );
      expect(activeDevFileSystems, <String>{runDevFS});
    });
  });

  group('signal handling', () {
    late _FakeHotCompatibleFlutterDevice flutterDevice;
    late MemoryFileSystem fileSystem;

    setUp(() {
      flutterDevice = _FakeHotCompatibleFlutterDevice(FakeDevice());
      fileSystem = MemoryFileSystem.test();
    });

    test('kills the test device', () async {
      final runner = HotRunner(
        <FlutterDevice>[flutterDevice],
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          toolContext: FakeToolContext(fs: fileSystem),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: getFlutterRoot(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
        ),
        buildTargets: const BuildTargetsImpl(),
        featureFlags: TestFeatureFlags(),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
        toolContext: FakeToolContext(fs: fileSystem),
        xcode: null,
        analytics: _FakeAnalytics(),
      );

      await runner.run();
      await runner.cleanupAfterSignal();
      expect(flutterDevice.wasExited, true);
      expect((flutterDevice.device.dds as FakeDartDevelopmentService).wasShutdown, true);
    });

    test('kill with a detach keeps the test device running', () async {
      final runner = HotRunner(
        <FlutterDevice>[flutterDevice],
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          toolContext: FakeToolContext(fs: fileSystem),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: getFlutterRoot(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
        ),
        buildTargets: const BuildTargetsImpl(),
        featureFlags: TestFeatureFlags(),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
        toolContext: FakeToolContext(fs: fileSystem),
        xcode: null,
        analytics: _FakeAnalytics(),
      );

      await runner.run();
      await runner.detach();
      await runner.cleanupAfterSignal();
      expect(flutterDevice.wasExited, false);
    });

    test('kill on an attached device keeps the test device running', () async {
      final runner = HotRunner(
        <FlutterDevice>[flutterDevice],
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          toolContext: FakeToolContext(fs: fileSystem),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: getFlutterRoot(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
        ),
        buildTargets: const BuildTargetsImpl(),
        featureFlags: TestFeatureFlags(),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
        toolContext: FakeToolContext(fs: fileSystem),
        xcode: null,
        analytics: _FakeAnalytics(),
      );

      await runner.attach();
      await runner.cleanupAfterSignal();
      expect(flutterDevice.wasExited, false);
    });
  });

  group('multiple target devices', () {
    late List<_FakeHotCompatibleFlutterDevice> flutterDevices;
    late MemoryFileSystem fileSystem;

    setUp(() {
      flutterDevices = [
        _FakeHotCompatibleFlutterDevice(FakeDevice()),
        _FakeHotCompatibleFlutterDevice(FakeDevice()),
      ];
      fileSystem = MemoryFileSystem.test();
    });

    test('regression test for https://github.com/flutter/flutter/issues/179857', () async {
      final runner = HotRunner(
        flutterDevices,
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          toolContext: FakeToolContext(fs: fileSystem),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: getFlutterRoot(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
        ),
        buildTargets: const BuildTargetsImpl(),
        featureFlags: TestFeatureFlags(),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
        toolContext: FakeToolContext(fs: fileSystem),
        xcode: null,
        analytics: _FakeAnalytics(),
      );

      await runner.run();
      await runner.cleanupAfterSignal();

      // Providing multiple Flutter devices should result in the target platform being set to
      // 'multiple', which we use to report analytics.
      expect(runner.targetPlatformName, 'multiple');
      for (final flutterDevice in flutterDevices) {
        expect(flutterDevice.wasExited, true);
        expect((flutterDevice.device.dds as FakeDartDevelopmentService).wasShutdown, true);
      }
    });
  });

  group('concurrent DevFS teardown', () {
    late FakeToolContext toolContext;

    setUp(() {
      final fileSystem = MemoryFileSystem.test();
      fileSystem.currentDirectory = fileSystem.directory('/app')..createSync();
      fileSystem.file('main.dart').createSync();
      toolContext = FakeToolContext(fs: fileSystem, platform: FakePlatform());
    });

    _RealLifecycleFlutterDevice createDevice({
      required List<VmServiceExpectation> requests,
      Future<void> Function()? onUpdate,
      Future<bool?> Function()? onPerformRestart,
      Future<List<Future<vm_service.ReloadReport>>?> Function()? onReloadDeviceSources,
    }) {
      final vmServiceHost = FakeVmServiceHost(requests: requests);
      addTearDown(vmServiceHost.vmService.dispose);
      return _RealLifecycleFlutterDevice(
        vmServiceHost: vmServiceHost,
        toolContext: toolContext,
        initialDevFS: _CallbackDevFS(onUpdate: onUpdate)..baseUri = Uri.parse('file:///devfs/'),
        onPerformRestart: onPerformRestart,
        onReloadDeviceSources: onReloadDeviceSources,
      );
    }

    Future<({HotRunner runner, Future<int> attachResult})> attachRunner(
      List<FlutterDevice> devices, {
      HotRunnerConfig? hotRunnerConfig,
      ProjectFileInvalidator? projectFileInvalidator,
    }) async {
      final HotRunner runner = runner_helpers.createHotRunner(
        devices,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        target: 'main.dart',
        toolContext: toolContext,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        hotRunnerConfig: hotRunnerConfig,
        projectFileInvalidator:
            projectFileInvalidator ?? runner_helpers.FakeProjectFileInvalidator(),
      );
      final started = Completer<void>();
      final Future<int> attachResult = runner.attach(appStartedCompleter: started);
      await started.future;
      return (runner: runner, attachResult: attachResult);
    }

    test('restart fails cleanly when disconnect clears devFS before _updateDevFS', () async {
      late Future<int> attachResult;
      final _RealLifecycleFlutterDevice device = createDevice(
        requests: <VmServiceExpectation>[
          runner_helpers.listViews,
          runner_helpers.listViews,
          runner_helpers.listViews,
        ],
      );
      final ({HotRunner runner, Future<int> attachResult}) session = await attachRunner(
        <FlutterDevice>[device],
        hotRunnerConfig: _CallbackHotRunnerConfig(
          onSetupHotReload: () async {
            await device.vmService!.dispose();
            await attachResult;
            return true;
          },
        ),
      );
      attachResult = session.attachResult;

      final OperationResult result = await session.runner.restart();
      expect(result.code, 1);
      expect(result.fatal, false);
      expect(result.message, 'DevFS synchronization failed');
      expect(device.devFS, isNull);
    });

    test('restart fails cleanly when detach clears devFS during findInvalidated', () async {
      late HotRunner runner;
      final _RealLifecycleFlutterDevice device = createDevice(
        requests: <VmServiceExpectation>[
          runner_helpers.listViews,
          runner_helpers.listViews,
          runner_helpers.listViews,
        ],
      );
      var invalidationCalls = 0;
      final ({HotRunner runner, Future<int> attachResult}) session = await attachRunner(
        <FlutterDevice>[device],
        projectFileInvalidator: _CallbackProjectFileInvalidator(
          onFindInvalidated: () async {
            invalidationCalls += 1;
            if (invalidationCalls == 2) {
              await runner.detach();
            }
          },
        ),
      );
      runner = session.runner;

      final OperationResult result = await runner.restart();
      expect(await session.attachResult, 0);
      expect(result.code, 1);
      expect(result.fatal, false);
      expect(result.message, 'DevFS synchronization failed');
    });

    test('full restart fails cleanly when detach clears devFS before _launchFromDevFS', () async {
      late HotRunner runner;
      final listViewsWithoutIsolate = FakeVmServiceRequest(
        method: kListViewsMethod,
        jsonResponse: <String, Object>{
          'views': <Object>[FlutterView(id: 'a', uiIsolate: null).toJson()],
        },
      );
      final _RealLifecycleFlutterDevice device = createDevice(
        requests: <VmServiceExpectation>[
          runner_helpers.listViews,
          runner_helpers.listViews,
          listViewsWithoutIsolate,
          runner_helpers.getVm(),
        ],
        onPerformRestart: () async {
          await runner.detach();
          return null;
        },
      );
      final ({HotRunner runner, Future<int> attachResult}) session = await attachRunner(
        <FlutterDevice>[device],
      );
      runner = session.runner;

      final OperationResult result = await runner.restart(fullRestart: true);
      expect(await session.attachResult, 0);
      expect(result.code, 1);
      expect(result.fatal, false);
      expect(result.message, 'DevFS is no longer available.');
    });

    test('restart fails cleanly when detach clears devFS during updateDevFS', () async {
      late HotRunner runner;
      var updateCalls = 0;
      final _RealLifecycleFlutterDevice device = createDevice(
        requests: <VmServiceExpectation>[
          runner_helpers.listViews,
          runner_helpers.listViews,
          runner_helpers.listViews,
        ],
        onUpdate: () async {
          updateCalls += 1;
          if (updateCalls == 2) {
            await runner.detach();
          }
        },
      );
      final ({HotRunner runner, Future<int> attachResult}) session = await attachRunner(
        <FlutterDevice>[device],
      );
      runner = session.runner;

      final OperationResult result = await runner.restart();
      expect(await session.attachResult, 0);
      expect(result.code, 1);
      expect(result.fatal, false);
      expect(result.message, 'DevFS synchronization failed');
    });

    test('defaultReloadSourcesHelper fails cleanly when devFS clears between devices', () async {
      late _RealLifecycleFlutterDevice secondDevice;
      final _RealLifecycleFlutterDevice firstDevice = createDevice(
        requests: const <VmServiceExpectation>[],
        onReloadDeviceSources: () async {
          await secondDevice.destroyDevFS();
          return <Future<vm_service.ReloadReport>>[
            Future<vm_service.ReloadReport>.error(
              vm_service.RPCError('reloadSources', 100, 'disconnected'),
            ),
          ];
        },
      )..devFS = runner_helpers.FakeDevFS();
      secondDevice = createDevice(requests: const <VmServiceExpectation>[])
        ..devFS = runner_helpers.FakeDevFS();

      final OperationResult result = await defaultReloadSourcesHelper(
        _FakeHotRunner(),
        <FlutterDevice>[firstDevice, secondDevice],
        false,
        <String, Object?>{},
        'android',
        'flutter-sdk',
        false,
        'test-reason',
        const NoOpAnalytics(),
      );
      expect(result.code, 1);
      expect(result.message, 'DevFS is no longer available.');
    });

    test('defaultReloadSourcesHelper ignores null devFS when resetting compile time', () async {
      late _RealLifecycleFlutterDevice device;
      device = createDevice(
        requests: const <VmServiceExpectation>[],
        onReloadDeviceSources: () async {
          await device.destroyDevFS();
          return <Future<vm_service.ReloadReport>>[];
        },
      )..devFS = runner_helpers.FakeDevFS();

      final OperationResult result = await defaultReloadSourcesHelper(
        _FakeHotRunner(),
        <FlutterDevice>[device],
        false,
        <String, Object?>{},
        'android',
        'flutter-sdk',
        false,
        'test-reason',
        const NoOpAnalytics(),
      );
      expect(result.code, 1);
      expect(result.message, 'No Dart isolates found');
    });
  });
}

class _FakeAnalytics extends Fake implements Analytics {
  @override
  void send(Event event) {}
}

class _FakeHotRunner extends Fake implements HotRunner {
  @override
  final Logger logger = BufferLogger.test();
}

class _FakeDevFS extends Fake implements DevFS {
  @override
  final Uri? baseUri = Uri();

  @override
  Future<void> destroy() async {}

  @override
  void resetLastCompiled() {}
}

class _DevFSTrackingFlutterDevice extends runner_helpers.FakeFlutterDevice {
  _DevFSTrackingFlutterDevice(this.activeDevFileSystems);

  final Set<String> activeDevFileSystems;
  Exception? devFSSetupError;

  @override
  DevFS? devFS;

  @override
  Future<Uri> setupDevFS(String fsName, Directory rootDirectory) async {
    if (devFSSetupError case final Exception error) {
      throw error;
    }
    activeDevFileSystems.add(fsName);
    devFS = _TrackedDevFS(fsName, activeDevFileSystems);
    return Uri(path: '/$fsName/');
  }

  @override
  Future<void> destroyDevFS() async {
    final DevFS? currentDevFS = devFS;
    devFS = null;
    await currentDevFS?.destroy();
  }
}

class _TrackedDevFS extends FakeDevFs {
  _TrackedDevFS(this._name, this.activeDevFileSystems);

  final String _name;
  final Set<String> activeDevFileSystems;

  @override
  Future<void> destroy() async {
    activeDevFileSystems.remove(_name);
  }
}

class _FakeFlutterDevice extends Fake implements FlutterDevice {
  @override
  final DevFS? devFS = _FakeDevFS();

  @override
  Future<List<Future<vm_service.ReloadReport>>?> reloadDeviceSources(
    String entryPath, {
    bool? pause = false,
  }) async => <Future<vm_service.ReloadReport>>[];
}

class _FakeHotCompatibleFlutterDevice extends Fake implements FlutterDevice {
  _FakeHotCompatibleFlutterDevice(this.device);

  @override
  final Device device;

  @override
  DevFS? devFS = _FakeDevFS();

  @override
  ResidentCompiler? get generator => null;

  @override
  bool get defersServiceProtocolConnection => false;

  @override
  bool get usesSharedDartPluginRegistry => true;

  @override
  Future<void> destroyDevFS() async {
    await devFS?.destroy();
    devFS = null;
  }

  @override
  Future<void> dispose() async {}

  @override
  Future<int> runHot({required HotRunner hotRunner, String? route}) async {
    return 0;
  }

  @override
  Future<void> stopEchoingDeviceLog() async {}

  @override
  Future<void> exitApps({Duration timeoutDelay = const Duration(seconds: 10)}) async {
    wasExited = true;
  }

  bool wasExited = false;
}

class _CallbackHotRunnerConfig extends HotRunnerConfig {
  _CallbackHotRunnerConfig({required this._onSetupHotReload});

  final Future<bool> Function() _onSetupHotReload;

  @override
  Future<bool?> setupHotReload() => _onSetupHotReload();
}

class _CallbackProjectFileInvalidator extends runner_helpers.FakeProjectFileInvalidator {
  _CallbackProjectFileInvalidator({required this._onFindInvalidated});

  final Future<void> Function() _onFindInvalidated;

  @override
  Future<InvalidationResult> findInvalidated({
    required DateTime? lastCompiled,
    required List<Uri> urisToMonitor,
    required String packagesPath,
    required PackageConfig packageConfig,
    bool asyncScanning = false,
  }) async {
    await _onFindInvalidated();
    return super.findInvalidated(
      lastCompiled: lastCompiled,
      urisToMonitor: urisToMonitor,
      packagesPath: packagesPath,
      packageConfig: packageConfig,
      asyncScanning: asyncScanning,
    );
  }
}

class _CallbackDevFS extends runner_helpers.FakeDevFS {
  _CallbackDevFS({this.onUpdate});

  final Future<void> Function()? onUpdate;

  @override
  Future<UpdateFSReport> update({
    required Uri mainUri,
    required ResidentCompiler generator,
    required bool trackWidgetCreation,
    required String pathToReload,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
    required String dillOutputPath,
    required DevelopmentShaderCompiler shaderCompiler,
    DevFSWriter? devFSWriter,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool fullRestart = false,
    bool resetCompiler = false,
    String? projectRootPath,
    File? dartPluginRegistrant,
  }) async {
    await onUpdate?.call();
    return UpdateFSReport(success: true, invalidatedSourcesCount: 1);
  }
}

class _RejectingResidentCompiler extends runner_helpers.FakeResidentCompiler {
  @override
  Future<CompilerOutput?> reject() async => null;
}

class _RealLifecycleFlutterDevice extends FlutterDevice {
  _RealLifecycleFlutterDevice({
    required FakeVmServiceHost vmServiceHost,
    required super.toolContext,
    required this._initialDevFS,
    this.onPerformRestart,
    this.onReloadDeviceSources,
  }) : super(
         runner_helpers.FakeDevice(),
         buildInfo: BuildInfo.debug,
         developmentShaderCompiler: const runner_helpers.FakeShaderCompiler(),
         generator: _RejectingResidentCompiler(),
         targetPlatform: .tester,
       ) {
    vmService = vmServiceHost.vmService;
    vmServiceUri = Future<Uri>.value(runner_helpers.testUri);
  }

  final DevFS _initialDevFS;
  final Future<bool?> Function()? onPerformRestart;
  final Future<List<Future<vm_service.ReloadReport>>?> Function()? onReloadDeviceSources;

  @override
  Future<void> connect({
    required Uri vmServiceUri,
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    required DebuggingOptions debuggingOptions,
  }) async {}

  @override
  Future<Uri?> setupDevFS(String fsName, Directory rootDirectory) async {
    devFS = _initialDevFS;
    return _initialDevFS.baseUri;
  }

  @override
  Future<bool?> performRestart({required ResidentRunner runner}) {
    if (onPerformRestart case final callback?) {
      return callback();
    }
    return super.performRestart(runner: runner);
  }

  @override
  Future<List<Future<vm_service.ReloadReport>>?> reloadDeviceSources(
    String entryPath, {
    bool? pause = false,
  }) {
    if (onReloadDeviceSources case final callback?) {
      return callback();
    }
    return super.reloadDeviceSources(entryPath, pause: pause);
  }
}
