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
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/template.dart';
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
        context: runner_helpers.TestResidentRunnerContext(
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
          toolContext: FakeToolContext(fs: fileSystem),
          analytics: _FakeAnalytics(),
        ),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
      );

      await runner.run();
      await runner.cleanupAfterSignal();
      expect(flutterDevice.wasExited, true);
      expect((flutterDevice.device.dds as FakeDartDevelopmentService).wasShutdown, true);
    });

    test('kill with a detach keeps the test device running', () async {
      final runner = HotRunner(
        <FlutterDevice>[flutterDevice],
        context: runner_helpers.TestResidentRunnerContext(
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
          toolContext: FakeToolContext(fs: fileSystem),
          analytics: _FakeAnalytics(),
        ),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
      );

      await runner.run();
      await runner.detach();
      await runner.cleanupAfterSignal();
      expect(flutterDevice.wasExited, false);
    });

    test('kill on an attached device keeps the test device running', () async {
      final runner = HotRunner(
        <FlutterDevice>[flutterDevice],
        context: runner_helpers.TestResidentRunnerContext(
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
          toolContext: FakeToolContext(fs: fileSystem),
          analytics: _FakeAnalytics(),
        ),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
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
        context: runner_helpers.TestResidentRunnerContext(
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
          toolContext: FakeToolContext(fs: fileSystem),
          analytics: _FakeAnalytics(),
        ),
        target: 'main.dart',
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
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
}

class _FakeAnalytics extends Fake implements Analytics {
  @override
  void send(Event event) {}
}

class _FakeHotRunner extends Fake implements HotRunner {}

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
