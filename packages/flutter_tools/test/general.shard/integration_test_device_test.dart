// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dds/dds_launcher.dart';
import 'package:file/file.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/base/io.dart' as io;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/test/integration_test_device.dart';
import 'package:flutter_tools/src/test/test_device.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:process/process.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/common.dart';
import '../src/fake_devices.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart';

final isolate = vm_service.Isolate(
  id: '1',
  pauseEvent: vm_service.Event(kind: vm_service.EventKind.kResume, timestamp: 0),
  breakpoints: <vm_service.Breakpoint>[],
  libraries: <vm_service.LibraryRef>[
    vm_service.LibraryRef(id: '1', uri: 'file:///hello_world/main.dart', name: ''),
  ],
  livePorts: 0,
  name: 'test',
  number: '1',
  pauseOnExit: false,
  runnable: true,
  startTime: 0,
  isSystemIsolate: false,
  isolateFlags: <vm_service.IsolateFlag>[],
  extensionRPCs: <String>[kIntegrationTestMethod],
);

final fakeFlutterView = FlutterView(id: 'a', uiIsolate: isolate);

final listViewsRequest = FakeVmServiceRequest(
  method: kListViewsMethod,
  jsonResponse: <String, Object>{
    'views': <Object>[fakeFlutterView.toJson()],
  },
);

final Uri vmServiceUri = Uri.parse('http://localhost:1234');

void main() {
  late FakeVmServiceHost fakeVmServiceHost;
  late TestDevice testDevice;
  late DDSLauncherCallback originalDdsLauncher;

  Future<FlutterVmService> fakeVmServiceConnector(
    Uri httpUri, {
    ReloadSources? reloadSources,
    Restart? restart,
    CompileExpression? compileExpression,
    FlutterProject? flutterProject,
    FlutterVersion? flutterVersion,
    PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
    io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
    Device? device,
    required Logger logger,
  }) async => fakeVmServiceHost.vmService;

  setUp(() {
    testDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(vmServiceUri: vmServiceUri),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    fakeVmServiceHost = FakeVmServiceHost(
      requests: <VmServiceExpectation>[
        const FakeVmServiceRequest(
          method: 'streamListen',
          args: <String, Object>{'streamId': 'Isolate'},
        ),
        listViewsRequest,
        FakeVmServiceRequest(
          method: 'getIsolate',
          jsonResponse: isolate.toJson(),
          args: <String, Object>{'isolateId': '1'},
        ),
        const FakeVmServiceRequest(
          method: 'streamListen',
          args: <String, Object>{'streamId': 'Extension'},
        ),
      ],
    );

    originalDdsLauncher = ddsLauncherCallback;
    ddsLauncherCallback =
        ({
          required Uri remoteVmServiceUri,
          String? appName = 'Fake App',
          Uri? serviceUri,
          bool enableAuthCodes = true,
          bool serveDevTools = false,
          Uri? devToolsServerAddress,
          bool enableServicePortFallback = false,
          List<String> cachedUserTags = const <String>[],
          String? dartExecutable,
          String? google3WorkspaceRoot,
        }) async {
          expect(appName, contains('Kind: Flutter'));
          expect(appName, contains('Device: ephemeral'));
          expect(appName, contains('Package: Fake Integration Test Package'));
          return FakeDartDevelopmentServiceLauncher(uri: Uri.parse('http://localhost:1234'));
        };
  });

  tearDown(() {
    ddsLauncherCallback = originalDdsLauncher;
  });

  test('will not start when package missing', () async {
    final toolContext = FakeToolContext(artifacts: Artifacts.test());
    final missingPackageDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FlutterApplicationPackageFactory(
        context: _TestFlutterApplicationPackageFactoryContext(toolContext: toolContext),
      ),
      artifacts: toolContext.artifacts,
      flutterVersion: toolContext.flutterVersion,
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(vmServiceUri: vmServiceUri),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: toolContext.logger,
      userIdentifier: '',
      compileExpression: null,
    );
    await expectLater(
      missingPackageDevice.start('entrypointPath'),
      throwsA(
        isA<TestDeviceException>().having(
          (Exception e) => e.toString(),
          'description',
          contains('No application found for TargetPlatform.android_arm'),
        ),
      ),
    );
  });

  test('Can start the entrypoint', () async {
    await testDevice.start('entrypointPath');

    expect(await testDevice.vmServiceUri, vmServiceUri);
    expect(testDevice.finished, doesNotComplete);
  });

  test('Can kill the started device', () async {
    await testDevice.start('entrypointPath');
    await testDevice.kill();

    expect(testDevice.finished, completes);
  });

  test('kill() completes and logs warning when DDS shutdown times out', () async {
    final TestDevice localTestDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(vmServiceUri: vmServiceUri),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      ddsShutdownTimeout: const Duration(milliseconds: 10),
      vmServiceConnector: fakeVmServiceConnector,
    );

    ddsLauncherCallback =
        ({
          required Uri remoteVmServiceUri,
          String? appName = 'Fake App',
          Uri? serviceUri,
          bool enableAuthCodes = true,
          bool serveDevTools = false,
          Uri? devToolsServerAddress,
          bool enableServicePortFallback = false,
          List<String> cachedUserTags = const <String>[],
          String? dartExecutable,
          String? google3WorkspaceRoot,
        }) async {
          return HangingFakeDartDevelopmentServiceLauncher(uri: Uri.parse('http://localhost:1234'));
        };

    await localTestDevice.start('entrypointPath');
    await localTestDevice.kill();

    expect(localTestDevice.finished, completes);
  });

  test('when the device starts without providing an vmService URI', () async {
    final TestDevice testDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    expect(() => testDevice.start('entrypointPath'), throwsA(isA<TestDeviceException>()));
  });

  test('when the device fails to start', () async {
    final TestDevice testDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.failed(),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    expect(() => testDevice.start('entrypointPath'), throwsA(isA<TestDeviceException>()));
  });

  test('kill() calls uninstallApp when uninstallApp is true', () async {
    final trackingDevice = FakeDeviceTrackingUninstall();
    final testDeviceWithUninstall = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: trackingDevice,
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    await testDeviceWithUninstall.start('entrypointPath');
    await testDeviceWithUninstall.kill();

    expect(trackingDevice.uninstallAppCalled, isTrue);
    expect(testDeviceWithUninstall.finished, completes);
  });

  test('kill() does not call uninstallApp when uninstallApp is false', () async {
    final trackingDevice = FakeDeviceTrackingUninstall();
    final testDeviceWithoutUninstall = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: trackingDevice,
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug, uninstallApp: false),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    await testDeviceWithoutUninstall.start('entrypointPath');
    await testDeviceWithoutUninstall.kill();

    expect(trackingDevice.uninstallAppCalled, isFalse);
    expect(testDeviceWithoutUninstall.finished, completes);
  });

  test('Can handle closing of the VM service', () async {
    final StreamChannel<String> channel = await testDevice.start('entrypointPath');
    await fakeVmServiceHost.vmService.dispose();
    expect(await channel.stream.isEmpty, true);
  });

  // Regression test for https://github.com/flutter/flutter/issues/192470.
  test('waits for the UI isolate to reach PauseStart when startPaused is true', () async {
    final vm_service.Isolate unpausedIsolate = vm_service.Isolate.parse(
      isolate.toJson()
        ..['pauseEvent'] = vm_service.Event(
          kind: vm_service.EventKind.kNone,
          timestamp: 0,
        ).toJson(),
    )!;
    fakeVmServiceHost = FakeVmServiceHost(
      requests: <VmServiceExpectation>[
        const FakeVmServiceRequest(
          method: 'streamListen',
          args: <String, Object>{'streamId': 'Debug'},
        ),
        listViewsRequest,
        FakeVmServiceRequest(
          method: 'getIsolate',
          jsonResponse: unpausedIsolate.toJson(),
          args: <String, Object>{'isolateId': '1'},
        ),
        FakeVmServiceStreamResponse(
          streamId: 'Debug',
          event: vm_service.Event(
            kind: vm_service.EventKind.kPauseStart,
            isolate: isolate,
            timestamp: 1,
          ),
        ),
        const FakeVmServiceRequest(
          method: 'streamListen',
          args: <String, Object>{'streamId': 'Isolate'},
        ),
        listViewsRequest,
        FakeVmServiceRequest(
          method: 'getIsolate',
          jsonResponse: isolate.toJson(),
          args: <String, Object>{'isolateId': '1'},
        ),
        const FakeVmServiceRequest(
          method: 'streamListen',
          args: <String, Object>{'streamId': 'Extension'},
        ),
      ],
    );
    final TestDevice startPausedDevice = IntegrationTestTestDevice(
      applicationPackageFactory: FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      flutterVersion: FakeFlutterVersion(),
      id: 1,
      device: FakeDevice(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(vmServiceUri: vmServiceUri),
      ),
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug, startPaused: true),
      logger: BufferLogger.test(),
      userIdentifier: '',
      compileExpression: null,
      vmServiceConnector: fakeVmServiceConnector,
    );

    await startPausedDevice.start('entrypointPath');

    expect(await startPausedDevice.vmServiceUri, vmServiceUri);
    expect(fakeVmServiceHost.hasRemainingExpectations, isFalse);
  });
}

class FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {
  @override
  Future<ApplicationPackage> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async => FakeApplicationPackage();
}

class FakeApplicationPackage extends Fake implements ApplicationPackage {
  @override
  String get name => 'Fake Integration Test Package';
}

class FakeDeviceTrackingUninstall extends FakeDevice {
  FakeDeviceTrackingUninstall()
    : super(
        'ephemeral',
        'ephemeral',
        type: PlatformType.android,
        launchResult: LaunchResult.succeeded(vmServiceUri: vmServiceUri),
      );

  bool uninstallAppCalled = false;

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async {
    uninstallAppCalled = true;
    return true;
  }
}

class HangingFakeDartDevelopmentServiceLauncher extends Fake
    implements DartDevelopmentServiceLauncher {
  HangingFakeDartDevelopmentServiceLauncher({required this.uri});

  @override
  final Uri uri;

  @override
  Uri? get devToolsUri => null;

  @override
  Uri? get dtdUri => null;

  @override
  Future<void> get done => _completer.future;

  @override
  Future<void> shutdown() async {
    await _completer.future;
  }

  final _completer = Completer<void>();
}

class _TestFlutterApplicationPackageFactoryContext
    implements FlutterApplicationPackageFactoryContext {
  _TestFlutterApplicationPackageFactoryContext({required this.toolContext});

  @override
  AndroidSdk? get androidSdk => null;

  @override
  final PlistParser plistParser = FakePlistParser();

  @override
  final TemplatePathProvider templatePathProvider = const TemplatePathProvider(flutterRoot: '');

  final ToolContext toolContext;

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
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;
}
