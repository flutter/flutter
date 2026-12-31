// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/devices.dart';
import 'package:flutter_tools/src/commands/install.dart';
import 'package:flutter_tools/src/commands/logs.dart';
import 'package:flutter_tools/src/commands/screenshot.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_device_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/test/integration_test_device.dart';
import 'package:flutter_tools/src/test/test_device.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart'
    show
        ArtifactDependency,
        BuiltInArtifacts,
        BuiltInPlaceholders,
        ExtensionApplicationPackage,
        ExtensionApplicationResolutionContext,
        ExtensionArtifact,
        ExtensionBuildContext,
        ExtensionBuildResult,
        ExtensionDebuggingOptions,
        ExtensionFlutterProject,
        ExtensionShaderTarget,
        HostPlatform,
        TargetDevice,
        ToolExtensionException;
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fake_vm_services.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';
import '../../src/test_runner_contexts.dart';

final class _TestBuildTarget extends BuildTarget {
  const _TestBuildTarget({
    required super.description,
    required this.name,
    this.errorMessage,
    this.eventSendPort,
    super.outputDir = '${BuiltInPlaceholders.outputDir}/custom',
    super.shaderTargets,
    this.shouldSucceed = true,
    super.targetOs,
    super.targetPlatform = 'linux-x64',
  });

  @override
  final String name;

  final String? errorMessage;
  final SendPort? eventSendPort;
  final bool shouldSucceed;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    eventSendPort?.send(<String, Object?>{
      'event': 'build',
      'buildMode': context.buildMode.name,
      'mainPath': context.mainPath,
    });
    if (!shouldSucceed) {
      throw ToolExtensionException(errorMessage ?? 'Build failed.');
    }
    return ExtensionBuildResult(
      executableUri: Uri.parse('file:///tmp/fake_bundle/${context.buildMode.name}/app'),
    );
  }
}

final class _FakeTestBuildService extends BuildService {
  _FakeTestBuildService({this.eventSendPort});

  final SendPort? eventSendPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    _TestBuildTarget(
      description: 'Fake test build target',
      eventSendPort: eventSendPort,
      name: 'fake-test-build',
    ),
    _TestBuildTarget(
      description: 'Fake failing build target',
      errorMessage: 'Simulated build error',
      eventSendPort: eventSendPort,
      name: 'fake-failing-build',
      shouldSucceed: false,
    ),
    const _TestBuildTarget(
      description: 'Custom target with explicit shaderTargets',
      name: 'custom-explicit-shaders-build',
      shaderTargets: <ExtensionShaderTarget>{.sksl, .vulkan},
      targetOs: 'linux',
      targetPlatform: 'custom-embedder-arm64',
    ),
    const _TestBuildTarget(
      description: 'Custom target deriving shaderTargets from targetOs',
      name: 'custom-target-os-build',
      targetOs: 'linux',
      targetPlatform: 'custom-embedder-arm64',
    ),
    const _TestBuildTarget(
      description: 'Custom target with null targetOs and shaderTargets',
      name: 'custom-default-shaders-build',
    ),
  ];
}

const _fakePngBytes = <int>[0x89, 0x50, 0x4E, 0x47];

final class _FakeTestDeviceService extends DeviceService {
  _FakeTestDeviceService({this.eventSendPort});

  static const resolvedAppId = 'com.example.custom_test_app';

  final SendPort? eventSendPort;
  final _installedAppIds = <String>{};
  final _runningDevices = <String>{};

  @override
  Future<List<TargetDevice>> getDevices() async {
    return const <TargetDevice>[
      TargetDevice(
        category: Category.desktop,
        id: 'fake_test_device',
        name: 'Fake Test Extension Device',
        buildTarget: 'fake-test-build',
        ephemeral: false,
        sdkNameAndVersion: 'Fake OS 1.0',
        supportsInstall: true,
        supportsScreenshot: true,
        targetPlatform: 'custom-embedder-arm64',
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'no_target_device',
        name: 'No Target Device',
        ephemeral: false,
      ),
      TargetDevice(
        category: Category.other,
        id: 'custom_explicit_shaders_device',
        name: 'Custom Explicit Shaders Device',
        buildTarget: 'custom-explicit-shaders-build',
        ephemeral: false,
        targetPlatform: 'custom-embedder-arm64',
      ),
      TargetDevice(
        category: Category.other,
        id: 'custom_target_os_device',
        name: 'Custom Target OS Device',
        buildTarget: 'custom-target-os-build',
        ephemeral: false,
        targetPlatform: 'custom-embedder-arm64',
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'custom_default_shaders_device',
        name: 'Custom Default Shaders Device',
        buildTarget: 'custom-default-shaders-build',
        ephemeral: false,
        targetPlatform: 'linux-x64',
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'no_install_device',
        name: 'No Install Device',
        ephemeral: false,
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'failing_build_device',
        name: 'Failing Build Device',
        buildTarget: 'fake-failing-build',
        ephemeral: false,
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'failing_launch_device',
        name: 'Failing Launch Device',
        buildTarget: 'fake-test-build',
        ephemeral: false,
      ),
      TargetDevice(
        category: Category.desktop,
        id: 'missing_vm_service_device',
        name: 'Missing VM Service Device',
        buildTarget: 'fake-test-build',
        ephemeral: false,
      ),
    ];
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => deviceId == 'fake_test_device';

  @override
  Future<ExtensionApplicationPackage?> resolveApplication(
    ExtensionApplicationResolutionContext context,
  ) async {
    final flavorSegment = context.flavor != null ? '${context.flavor}/' : '';
    return ExtensionApplicationPackage(
      appId: resolvedAppId,
      bundleUri:
          context.applicationBinaryUri ??
          context.project.buildDirectory.resolve(
            'custom_os/$flavorSegment${context.buildMode.cliName}/app.pkg',
          ),
    );
  }

  @override
  Future<void> installApp({
    required Uri bundleUri,
    required String deviceId,
    bool prebuiltApplication = false,
  }) async {
    if (deviceId != 'fake_test_device') {
      throw ToolExtensionException('Simulated install error on $deviceId');
    }
    _installedAppIds.add(resolvedAppId);
    eventSendPort?.send(<String, Object?>{
      'event': 'install',
      'bundleUri': bundleUri.toString(),
      'prebuiltApplication': prebuiltApplication,
    });
  }

  @override
  Future<bool> isAppInstalled({required String appId, required String deviceId}) async {
    eventSendPort?.send(<String, Object?>{'event': 'isAppInstalled', 'appId': appId});
    return deviceId == 'fake_test_device' && _installedAppIds.contains(appId);
  }

  @override
  Future<void> uninstallApp({required String appId, required String deviceId}) async {
    eventSendPort?.send(<String, Object?>{'event': 'uninstall', 'appId': appId});
    if (deviceId != 'fake_test_device') {
      throw ToolExtensionException('Simulated uninstall error on $deviceId');
    }
    _installedAppIds.remove(appId);
  }

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {
    if (deviceId == 'fake_test_device') {
      final validUri = prebuiltApplication
          ? executableUri == Uri.parse('file:///tmp/prebuilt_bundle/app')
          : executableUri == Uri.parse('file:///tmp/fake_bundle/debug/app');
      final bool launched =
          appId.isNotEmpty &&
          validUri &&
          debuggingOptions.buildMode == .debug &&
          debuggingOptions.debuggingEnabled &&
          debuggingOptions.engineSwitches.contains('enable-dart-profiling=true');
      if (!launched) {
        throw const ToolExtensionException('Invalid launch configuration.');
      }
      _runningDevices.add(deviceId);
      return;
    }
    if (deviceId == 'missing_vm_service_device') {
      _runningDevices.add(deviceId);
      return;
    }
    throw const ToolExtensionException('Simulated launch failure.');
  }

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async {
    if (deviceId == 'fake_test_device' && _runningDevices.contains(deviceId)) {
      return Uri.parse('http://127.0.0.1:8181/abcd=/');
    }
    return null;
  }

  @override
  Future<void> stopApp({required String deviceId, String? appId}) async {
    eventSendPort?.send(<String, Object?>{'event': 'stopApp', 'deviceId': deviceId});
    _runningDevices.remove(deviceId);
  }

  @override
  Future<void> takeScreenshot({required String deviceId, required Uri outputFileUri}) async {
    await io.File.fromUri(outputFileUri).writeAsBytes(_fakePngBytes);
  }
}

const _customExtensionDeviceId = 'custom_ext_device';
const _customExtensionDeviceName = 'Custom Extension Device';

void _customLogStreamingExtensionEntryPoint(SendPort sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      _CustomLogStreamingDeviceService(),
    ]),
  );
}

final class _CustomLogStreamingDeviceService extends DeviceService {
  @override
  Future<List<TargetDevice>> getDevices() async {
    return const <TargetDevice>[
      TargetDevice(
        category: Category.desktop,
        id: _customExtensionDeviceId,
        name: _customExtensionDeviceName,
        targetPlatform: 'custom-os',
      ),
    ];
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {
    throw const ToolExtensionException('Launching is not supported.');
  }

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async => null;

  @override
  Future<void> stopApp({required String deviceId, String? appId}) async {}

  @override
  Future<void> startLogStream({required String deviceId, String? appId}) async {
    emitLogLine(deviceId: deviceId, line: 'Custom device log line 1');
    emitLogLine(deviceId: deviceId, line: 'Custom device log line 2');
  }
}

ExtensionEntryPoint _createFakeAppLaunchEntryPoint({SendPort? eventSendPort}) {
  return (SendPort sendPort) {
    unawaited(
      ToolExtensionEntryPoint.run(
        sendPort,
        <ToolExtensionService>[
          _FakeTestBuildService(eventSendPort: eventSendPort),
          _FakeTestDeviceService(eventSendPort: eventSendPort),
        ],
        extensionName: 'fake_test_ext',
        supportedPlatforms: const <String>{'linux'},
      ),
    );
  };
}

const _customArtifactName = 'custom_embedder_sdk';

final class _ArtifactAwareBuildTarget extends BuildTarget {
  const _ArtifactAwareBuildTarget(this._resolvedArtifactsPort)
    : super(
        description: 'Build target requiring custom ArtifactService artifact',
        outputDir: '${BuiltInPlaceholders.outputDir}/custom_embedder',
        targetPlatform: 'custom-embedder-arm64',
      );

  final SendPort _resolvedArtifactsPort;

  @override
  String get name => 'custom-embedder-build';

  @override
  Set<ExtensionArtifact> get artifacts => const <ExtensionArtifact>{
    BuiltInArtifacts.icuData,
    ExtensionArtifact(_customArtifactName),
  };

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    _resolvedArtifactsPort.send(context.resolvedArtifacts);
    return ExtensionBuildResult(
      executableUri: Uri.file('/tmp/custom_embedder/app', windows: false),
    );
  }
}

final class _ArtifactAwareBuildService extends BuildService {
  _ArtifactAwareBuildService(this._resolvedArtifactsPort);

  final SendPort _resolvedArtifactsPort;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    _ArtifactAwareBuildTarget(_resolvedArtifactsPort),
  ];
}

final class _ArtifactAwareArtifactService extends ArtifactService {
  _ArtifactAwareArtifactService(this._localSdkUri);

  final Uri _localSdkUri;

  @override
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
  }) async {
    return <ArtifactDependency>[
      ArtifactDependency.local(
        localUri: _localSdkUri,
        name: _customArtifactName,
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      ),
      ArtifactDependency.remote(
        name: 'unrequested-release-sdk',
        sha256: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        url: Uri.parse('https://127.0.0.1:1/unreachable.zip'),
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      ),
    ];
  }
}

final class _ArtifactAwareDeviceService extends DeviceService {
  @override
  Future<List<TargetDevice>> getDevices() async {
    return const <TargetDevice>[
      TargetDevice(
        buildTarget: 'custom-embedder-build',
        category: Category.mobile,
        id: 'custom_embedder_device',
        name: 'Custom Embedder Device',
        targetPlatform: 'custom-embedder-arm64',
      ),
    ];
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {
    if (executableUri != Uri.file('/tmp/custom_embedder/app', windows: false)) {
      throw ToolExtensionException('Unexpected executableUri: $executableUri');
    }
  }

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async =>
      Uri.parse('http://127.0.0.1:9191/ws=/');

  @override
  Future<void> stopApp({String? appId, required String deviceId}) async {}
}

ExtensionEntryPoint _createArtifactAwareDeviceEntryPoint({
  required Uri localSdkUri,
  required SendPort resolvedArtifactsPort,
}) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[
        _ArtifactAwareArtifactService(localSdkUri),
        _ArtifactAwareBuildService(resolvedArtifactsPort),
        _ArtifactAwareDeviceService(),
      ],
      extensionName: 'custom_embedder_ext',
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

ExtensionEntryPoint _createInstallTestEntryPoint(SendPort eventSendPort) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[
        _FakeTestBuildService(eventSendPort: eventSendPort),
        _FakeTestDeviceService(eventSendPort: eventSendPort),
      ],
      supportedPlatforms: const <String>{'linux'},
    );
  };
}

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('Tool Extensions Device Integration - Disabled', () {
    test('ExtensionDevices returns empty device list when feature flag disabled', () async {
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags();
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final discovery = ExtensionDevices(
        extensionArtifactManager: FakeExtensionArtifactManager(),
        extensionBuildManager: ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        ),
        extensionManager: manager,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
      );

      final List<Device> devices = await discovery.devices();
      expect(devices, isEmpty);

      await manager.dispose();
    });

    test(
      'DevicesCommand output does not include custom extension devices when feature flag disabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags();
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final testDeviceManager = TestDeviceManager(
          logger: logger,
          discoverers: <DeviceDiscovery>[
            ExtensionDevices(
              extensionArtifactManager: FakeExtensionArtifactManager(),
              extensionBuildManager: ExtensionBuildManager(
                extensionManager: manager,
                featureFlags: featureFlags,
                logger: logger,
              ),
              extensionManager: manager,
              fileSystem: MemoryFileSystem.test(),
              logger: logger,
            ),
          ],
        );
        final toolContext = FakeToolContext(logger: logger);
        final devicesCommand = DevicesCommand(
          context: TestDevicesCommandContext(
            deviceManager: testDeviceManager,
            doctor: FakeDoctor(),
            featureFlags: featureFlags,
            toolContext: toolContext,
          ),
        );
        final runner = TestFlutterCommandRunner(
          deviceManager: testDeviceManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        )..addCommand(devicesCommand);

        await runner.run(<String>['devices']);
        expect(logger.statusText, isNot(contains('Linux Custom Extension Prototype Device')));

        await manager.dispose();
      },
    );
  });

  group('Tool Extensions Device Integration - Enabled', () {
    ExtensionManager? logsExtensionManager;

    tearDown(() async {
      await logsExtensionManager?.dispose();
      logsExtensionManager = null;
    });

    test('FlutterProject.toExtensionProject extracts project and manifest metadata', () async {
      final fs = MemoryFileSystem.test();
      final Directory tempDir = fs.systemTempDirectory.createTempSync(
        'flutter_tool_extensions_project_test.',
      );
      tempDir.childFile('pubspec.yaml').writeAsStringSync('''
name: sample_app
version: 2.1.0+5
workspace:
  - packages/sub_pkg
dependencies:
  flutter:
    sdk: flutter
  path: ^1.9.0
flutter:
  module:
    androidX: true
''');

      final FlutterProject project = FlutterProject.fromDirectoryTest(tempDir, BufferLogger.test());
      final ExtensionFlutterProject extProject = project.toExtensionProject();

      expect(extProject.appName, 'sample_app');
      expect(extProject.appVersion, '2.1.0+5');
      expect(extProject.directory, project.directory.uri);
      expect(extProject.buildDirectory, project.buildDirectory.uri);
      expect(extProject.dependencies, <String>{'flutter', 'path'});
      expect(extProject.isEmpty, isFalse);
      expect(extProject.isModule, isTrue);
      expect(extProject.isPlugin, isFalse);
      expect(extProject.workspace, <String>['packages/sub_pkg']);
      expect(extProject.workspace.runtimeType, <String>[].runtimeType);
      expect(() => jsonEncode(extProject.toMap()), returnsNormally);
    });

    test('ExtensionDevices discovers custom device when feature flag enabled', () async {
      final logger = BufferLogger.test();
      final localFs = LocalFileSystem.test(signals: LocalSignals.instance);
      addTearDown(localFs.dispose);
      final Directory tempDir = localFs.systemTempDirectory.createTempSync(
        'flutter_tool_extensions_device_test.',
      );

      final projectFactory = FlutterProjectFactory(
        fileSystem: localFs,
        logger: logger,
        config: FakeConfig(),
      );
      final FlutterProject project = projectFactory.fromDirectory(tempDir);

      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final manager = ExtensionManager(
        toolContext: FakeToolContext(logger: logger),
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: featureFlags,
      );
      final discovery = ExtensionDevices(
        extensionArtifactManager: FakeExtensionArtifactManager(),
        extensionBuildManager: ExtensionBuildManager(
          extensionManager: manager,
          featureFlags: featureFlags,
          logger: logger,
        ),
        extensionManager: manager,
        fileSystem: MemoryFileSystem.test(),
        logger: logger,
      );

      final List<Device> devices = await discovery.devices();
      expect(devices, hasLength(1));
      expect(devices.first.id, equals('custom_linux_device'));
      expect(devices.first.name, equals('Linux Custom Extension Prototype Device'));
      expect(devices.first.category, equals(Category.desktop));
      expect(devices.first.platformType, equals(PlatformType.custom));
      expect(await devices.first.targetPlatform, equals(TargetPlatform.linux_x64));
      expect(await devices.first.targetPlatformDisplayName, equals('linux-x64'));
      expect(await devices.first.sdkNameAndVersion, equals('Custom Linux 1.0.0'));
      expect(await devices.first.isSupported(), isTrue);
      expect(await devices.first.isSupportedForProject(project), isFalse);

      tempDir.childDirectory('linux').createSync();
      expect(await devices.first.isSupportedForProject(project), isTrue);

      await manager.dispose();
    });

    test(
      'DevicesCommand output includes custom extension device when feature flag enabled',
      () async {
        final logger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
          featureFlags: featureFlags,
        );
        final testDeviceManager = TestDeviceManager(
          logger: logger,
          discoverers: <DeviceDiscovery>[
            ExtensionDevices(
              extensionArtifactManager: FakeExtensionArtifactManager(),
              extensionBuildManager: ExtensionBuildManager(
                extensionManager: manager,
                featureFlags: featureFlags,
                logger: logger,
              ),
              extensionManager: manager,
              fileSystem: MemoryFileSystem.test(),
              logger: logger,
            ),
          ],
        );
        final toolContext = FakeToolContext(logger: logger);
        final devicesCommand = DevicesCommand(
          context: TestDevicesCommandContext(
            deviceManager: testDeviceManager,
            doctor: FakeDoctor(),
            featureFlags: featureFlags,
            toolContext: toolContext,
          ),
        );
        final runner = TestFlutterCommandRunner(
          deviceManager: testDeviceManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        )..addCommand(devicesCommand);

        await runner.run(<String>['devices']);
        expect(logger.statusText, contains('Linux Custom Extension Prototype Device'));

        await manager.dispose();
      },
    );

    test(
      'LogsCommand streams log output from custom extension device when feature flag enabled',
      () async {
        final logger = _LogLineWaitingBufferLogger(targetLine: 'Custom device log line 2');
        final extensionLogger = BufferLogger.test();
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        logsExtensionManager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[_customLogStreamingExtensionEntryPoint],
          featureFlags: featureFlags,
          toolContext: FakeToolContext(logger: extensionLogger),
        );
        final deviceManager = TestDeviceManager(
          logger: extensionLogger,
          discoverers: <DeviceDiscovery>[
            ExtensionDevices(
              extensionArtifactManager: FakeExtensionArtifactManager(),
              extensionBuildManager: ExtensionBuildManager(
                extensionManager: logsExtensionManager!,
                featureFlags: featureFlags,
                logger: extensionLogger,
              ),
              extensionManager: logsExtensionManager!,
              fileSystem: MemoryFileSystem.test(),
              logger: extensionLogger,
            ),
          ],
        );
        final intSignal = _FakeProcessSignal();
        final termSignal = _FakeProcessSignal();
        final toolContext = FakeToolContext(logger: logger);
        final logsCommand = LogsCommand(
          context: TestLogsCommandContext(
            applicationPackageFactory: _FakeApplicationPackageFactory(),
            deviceManager: deviceManager,
            featureFlags: featureFlags,
            toolContext: toolContext,
          ),
          sigint: intSignal,
          sigterm: termSignal,
        );
        final runner = TestFlutterCommandRunner(
          deviceManager: deviceManager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        )..addCommand(logsCommand);

        final Future<void> commandFuture = runner.run(<String>[
          'logs',
          '-d',
          _customExtensionDeviceId,
        ]);

        await logger.receivedTargetLine.future;

        expect(logger.statusText, contains('Showing $_customExtensionDeviceName logs:'));
        expect(logger.statusText, contains('Custom device log line 1'));
        expect(logger.statusText, contains('Custom device log line 2'));

        intSignal.send(1);
        await commandFuture;
        await logsCommand.device?.dispose();
      },
    );

    group('ExtensionBackedDevice startApp and stopApp', () {
      Future<(ExtensionManager, BufferLogger, MemoryFileSystem, List<Device>)> setUpTestDevices({
        SendPort? eventSendPort,
      }) async {
        final logger = BufferLogger.test();
        final fileSystem = MemoryFileSystem.test();
        fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: test_app\n');
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final manager = ExtensionManager(
          toolContext: FakeToolContext(logger: logger),
          entryPoints: <ExtensionEntryPoint>[
            _createFakeAppLaunchEntryPoint(eventSendPort: eventSendPort),
          ],
          featureFlags: featureFlags,
        );
        addTearDown(manager.dispose);

        final discovery = ExtensionDevices(
          extensionArtifactManager: FakeExtensionArtifactManager(),
          extensionBuildManager: ExtensionBuildManager(
            extensionManager: manager,
            featureFlags: featureFlags,
            logger: logger,
          ),
          extensionManager: manager,
          fileSystem: fileSystem,
          logger: logger,
        );
        final List<Device> devices = await discovery.devices();
        return (manager, logger, fileSystem, devices);
      }

      test('delegates build, launch, VM service discovery, and stop via RPC', () async {
        final (_, _, _, List<Device> devices) = await setUpTestDevices();
        final Device device = devices.firstWhere((Device d) => d.id == 'fake_test_device');

        final appPackage = ExtensionBackedApplicationPackage(id: 'test_app');
        final LaunchResult launchResult = await device.startApp(
          appPackage,
          mainPath: 'lib/main.dart',
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(launchResult.started, isTrue);
        expect(launchResult.vmServiceUri, Uri.parse('http://127.0.0.1:8181/abcd=/'));
        expect(await device.stopApp(appPackage), isTrue);
      });

      test('supports prebuilt application launch when PrebuiltExtensionBackedApplicationPackage is provided and fails when binary is missing', () async {
        final (_, BufferLogger logger, MemoryFileSystem fileSystem, List<Device> devices) =
            await setUpTestDevices();
        final Device device = devices.firstWhere((Device d) => d.id == 'fake_test_device');

        final File nonexistentBinary = fileSystem.file('/tmp/prebuilt_bundle/missing');
        final LaunchResult nonexistentResult = await device.startApp(
          PrebuiltExtensionBackedApplicationPackage(
            applicationPackage: nonexistentBinary,
            bundleUri: nonexistentBinary.uri,
            id: 'test_app',
            name: nonexistentBinary.basename,
          ),
          prebuiltApplication: true,
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(nonexistentResult.started, isFalse);
        expect(
          logger.errorText,
          contains(
            'The path passed to "--use-application-binary" does not exist: '
            '/tmp/prebuilt_bundle/missing.',
          ),
        );

        final File prebuiltBinary = fileSystem.file('/tmp/prebuilt_bundle/app')
          ..createSync(recursive: true);
        final prebuiltPackage = PrebuiltExtensionBackedApplicationPackage(
          applicationPackage: prebuiltBinary,
          bundleUri: prebuiltBinary.uri,
          id: 'test_app',
          name: prebuiltBinary.basename,
        );
        final LaunchResult prebuiltLaunchResult = await device.startApp(
          prebuiltPackage,
          prebuiltApplication: true,
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(prebuiltLaunchResult.started, isTrue);
        expect(prebuiltLaunchResult.vmServiceUri, Uri.parse('http://127.0.0.1:8181/abcd=/'));
        expect(await device.stopApp(prebuiltPackage), isTrue);
      });

      test('fails when device does not specify a buildTarget', () async {
        final (_, BufferLogger logger, _, List<Device> devices) = await setUpTestDevices();
        final Device noTargetDevice = devices.firstWhere((Device d) => d.id == 'no_target_device');

        final LaunchResult noTargetResult = await noTargetDevice.startApp(
          ExtensionBackedApplicationPackage(id: 'test_app'),
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(noTargetResult.started, isFalse);
        expect(
          logger.errorText,
          contains('does not specify a buildTarget for launching applications.'),
        );
      });

      test('fails when extension build target returns failure', () async {
        final (_, BufferLogger logger, _, List<Device> devices) = await setUpTestDevices();
        final Device failingBuildDevice = devices.firstWhere(
          (Device d) => d.id == 'failing_build_device',
        );

        final LaunchResult failingBuildResult = await failingBuildDevice.startApp(
          ExtensionBackedApplicationPackage(id: 'test_app'),
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(failingBuildResult.started, isFalse);
        expect(logger.errorText, contains('Build failed: Simulated build error'));
      });

      test('fails when DeviceService.launchApp throws ToolExtensionException', () async {
        final (_, BufferLogger logger, _, List<Device> devices) = await setUpTestDevices();
        final Device failingLaunchDevice = devices.firstWhere(
          (Device d) => d.id == 'failing_launch_device',
        );

        final LaunchResult failingLaunchResult = await failingLaunchDevice.startApp(
          ExtensionBackedApplicationPackage(id: 'test_app'),
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        );
        expect(failingLaunchResult.started, isFalse);
        expect(
          logger.errorText,
          contains(
            'Failed to launch application on Failing Launch Device ("fake_test_ext"): '
            'Simulated launch failure.',
          ),
        );
      });

      test(
        'fails without stopping app when debugging is enabled and getVmServiceUri returns null',
        () async {
          final recordedEvents = <Map<String, Object?>>[];
          final eventPort = ReceivePort();
          addTearDown(eventPort.close);
          eventPort.listen((Object? message) {
            if (message case final Map<String, Object?> map) {
              recordedEvents.add(map);
            }
          });
          final (_, BufferLogger logger, _, List<Device> devices) = await setUpTestDevices(
            eventSendPort: eventPort.sendPort,
          );
          final Device missingVmServiceDevice = devices.firstWhere(
            (Device d) => d.id == 'missing_vm_service_device',
          );

          final appPackage = ExtensionBackedApplicationPackage(id: 'test_app');
          final LaunchResult result = await missingVmServiceDevice.startApp(
            appPackage,
            debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
          );
          await pumpEventQueue();
          expect(result.started, isFalse);
          expect(logger.errorText, contains('Error waiting for a debug connection.'));
          expect(
            recordedEvents.where((Map<String, Object?> e) => e['event'] == 'stopApp'),
            isEmpty,
          );
          logger.clear();
          expect(await missingVmServiceDevice.stopApp(appPackage), isTrue);
          expect(await missingVmServiceDevice.stopApp(appPackage), isTrue);
          expect(logger.errorText, isEmpty);
        },
      );

      test('FlutterDevice.createDefault wires BuildTarget shaderTargets and targetOs into DevelopmentShaderCompiler', () async {
        final (_, BufferLogger logger, MemoryFileSystem fileSystem, List<Device> devices) =
            await setUpTestDevices();
        final artifacts = Artifacts.test(fileSystem: fileSystem);
        final String impellerc = artifacts.getHostArtifact(HostArtifact.impellerc).path;
        const fragPath = '/shaders/my_shader.frag';
        fileSystem.file(impellerc).createSync(recursive: true);
        fileSystem.file(fragPath)
          ..createSync(recursive: true)
          ..writeAsBytesSync(const <int>[1, 2, 3, 4]);

        FakeCommand expectedImpellerc(List<String> targetFlags, List<int> compiledBytes) {
          return FakeCommand(
            command: <Pattern>[
              impellerc,
              ...targetFlags,
              '--iplr',
              RegExp(r'^--sl=.*\.temp$'),
              RegExp(r'^--spirv=.*\.temp\.spirv$'),
              '--input=$fragPath',
              '--input-type=frag',
              '--include=/shaders',
              '--include=/./shader_lib',
              RegExp(r'^--depfile=.*\.d$'),
            ],
            onRun: (List<String> command) {
              final String slPath = command
                  .firstWhere((String arg) => arg.startsWith('--sl='))
                  .substring('--sl='.length);
              fileSystem.file(slPath)
                ..createSync(recursive: true)
                ..writeAsBytesSync(compiledBytes);
            },
          );
        }

        final cases = <(String deviceId, List<String> expectedFlags, List<int> expectedBytes)>[
          (
            'custom_explicit_shaders_device',
            const <String>['--sksl', '--runtime-stage-vulkan'],
            const <int>[10, 20],
          ),
          (
            'custom_target_os_device',
            const <String>[
              '--sksl',
              '--runtime-stage-gles',
              '--runtime-stage-gles3',
              '--runtime-stage-vulkan',
            ],
            const <int>[30, 40],
          ),
          (
            'custom_default_shaders_device',
            const <String>[
              '--sksl',
              '--runtime-stage-gles',
              '--runtime-stage-gles3',
              '--runtime-stage-vulkan',
            ],
            const <int>[50, 60],
          ),
          ('no_target_device', const <String>['--sksl'], const <int>[70, 80]),
        ];

        final processManager = FakeProcessManager.list(<FakeCommand>[
          for (final (_, List<String> flags, List<int> bytes) in cases)
            expectedImpellerc(flags, bytes),
        ]);
        final toolContext = FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        );

        for (final (String deviceId, _, List<int> expectedBytes) in cases) {
          final Device device = devices.firstWhere((Device d) => d.id == deviceId);
          final FlutterDevice flutterDevice = await FlutterDevice.createDefault(
            device,
            buildInfo: BuildInfo.debug,
            toolContext: toolContext,
          );
          flutterDevice.developmentShaderCompiler.configureCompiler(flutterDevice.targetPlatform);
          final DevFSContent? content = await flutterDevice.developmentShaderCompiler
              .recompileShader(DevFSFileContent(fileSystem.file(fragPath)));
          expect(content, isNotNull);
          expect(await content!.contentsAsBytes(), equals(expectedBytes));
        }

        expect(processManager, hasNoRemainingExpectations);
      });

      test('resolves custom ArtifactService and built-in artifacts during startApp', () async {
        final logger = BufferLogger.test();
        final fileSystem = MemoryFileSystem.test();
        fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: test_app\n');
        final Directory localSdkDir = fileSystem.directory('/opt/custom_embedder/sdk')
          ..createSync(recursive: true);

        final resolvedArtifactsPort = ReceivePort();
        addTearDown(resolvedArtifactsPort.close);

        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final artifacts = Artifacts.test(fileSystem: fileSystem);
        final toolContext = FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          os: FakeOperatingSystemUtils(),
          platform: FakePlatform(),
        );
        final manager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[
            _createArtifactAwareDeviceEntryPoint(
              localSdkUri: localSdkDir.uri,
              resolvedArtifactsPort: resolvedArtifactsPort.sendPort,
            ),
          ],
          featureFlags: featureFlags,
          toolContext: toolContext,
        );
        addTearDown(manager.dispose);

        final artifactManager = ExtensionArtifactManager(
          cacheDir: fileSystem.directory('/cache'),
          extensionManager: manager,
          featureFlags: featureFlags,
          toolContext: toolContext,
        );
        final discovery = ExtensionDevices(
          artifacts: artifacts,
          extensionArtifactManager: artifactManager,
          extensionBuildManager: ExtensionBuildManager(
            extensionManager: manager,
            featureFlags: featureFlags,
            logger: logger,
          ),
          extensionManager: manager,
          fileSystem: fileSystem,
          logger: logger,
        );

        final List<Device> devices = await discovery.devices();
        expect(devices, hasLength(1));

        final LaunchResult launchResult = await devices.single.startApp(
          ExtensionBackedApplicationPackage(id: 'test_app'),
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.release),
          mainPath: 'lib/main.dart',
        );
        expect(launchResult.started, isTrue);
        expect(launchResult.vmServiceUri, Uri.parse('http://127.0.0.1:9191/ws=/'));

        final Object? forwardedArtifacts = await resolvedArtifactsPort.first;
        expect(forwardedArtifacts, <String, String>{
          _customArtifactName: '/opt/custom_embedder/sdk',
          'icuData': 'Artifact.icuData.release',
        });
      });
    });

    group('InstallCommand, Drive, and IntegrationTest on ExtensionBackedDevice', () {
      late MemoryFileSystem fileSystem;
      late BufferLogger logger;
      late ReceivePort eventPort;
      late List<Map<String, Object?>> recordedEvents;
      late ExtensionManager extensionManager;
      late FakeToolContext toolContext;
      late TestDeviceManager deviceManager;

      setUp(() {
        fileSystem = MemoryFileSystem.test();
        fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: test_app\n');
        logger = BufferLogger.test();
        recordedEvents = <Map<String, Object?>>[];
        eventPort = ReceivePort();
        eventPort.listen((Object? message) {
          if (message case final Map<String, Object?> map) {
            recordedEvents.add(map);
          }
        });

        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);
        final config = Config.test();
        toolContext = FakeToolContext(
          cache: cache,
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
          projectFactory: FlutterProjectFactory(
            config: config,
            fileSystem: fileSystem,
            logger: logger,
          ),
        );
        extensionManager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[_createInstallTestEntryPoint(eventPort.sendPort)],
          featureFlags: featureFlags,
          toolContext: FakeToolContext(logger: logger),
        );
        deviceManager = TestDeviceManager(
          discoverers: <DeviceDiscovery>[
            ExtensionDevices(
              cache: cache,
              config: config,
              extensionArtifactManager: FakeExtensionArtifactManager(),
              extensionBuildManager: ExtensionBuildManager(
                extensionManager: extensionManager,
                featureFlags: featureFlags,
                logger: logger,
              ),
              extensionManager: extensionManager,
              fileSystem: fileSystem,
              logger: logger,
            ),
          ],
          fileSystem: fileSystem,
          logger: logger,
        );
      });

      tearDown(() async {
        eventPort.close();
        await extensionManager.dispose();
      });

      TestFlutterCommandRunner createRunnerWith(FlutterCommand command) {
        return TestFlutterCommandRunner(
          deviceManager: deviceManager,
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: toolContext,
        )..addCommand(command);
      }

      test('InstallCommand installs prebuilt file and directory bundles and handles --uninstall-only', () async {
        final File prebuiltFile = fileSystem.file('prebuilt.bin')..createSync();
        final Directory prebuiltDir = fileSystem.directory('prebuilt_dir.app')..createSync();
        final TestFlutterCommandRunner runner = createRunnerWith(
          InstallCommand(
            context: TestInstallCommandContext(
              applicationPackageFactory: _FakeApplicationPackageFactory(),
              deviceManager: deviceManager,
              toolContext: toolContext,
            ),
            verboseHelp: false,
          ),
        );

        await runner.run(<String>[
          'install',
          '-d',
          'fake_test_device',
          '--use-application-binary=prebuilt.bin',
        ]);
        await pumpEventQueue();
        expect(
          logger.statusText,
          contains('Installing prebuilt.bin to Fake Test Extension Device...'),
        );
        expect(recordedEvents.where((Map<String, Object?> e) => e['event'] == 'build'), isEmpty);
        expect(
          recordedEvents,
          containsAll(<Object>[
            <String, Object?>{
              'event': 'isAppInstalled',
              'appId': _FakeTestDeviceService.resolvedAppId,
            },
            <String, Object?>{
              'event': 'install',
              'bundleUri': prebuiltFile.absolute.uri.toString(),
              'prebuiltApplication': true,
            },
          ]),
        );

        // Re-install detects installed app and uninstalls it first; --uninstall-only removes then skips.
        logger.clear();
        await runner.run(<String>[
          'install',
          '-d',
          'fake_test_device',
          '--use-application-binary=prebuilt_dir.app',
        ]);
        await pumpEventQueue();
        expect(logger.statusText, contains('Uninstalling old version...'));
        expect(
          recordedEvents,
          containsAll(<Object>[
            <String, Object?>{'event': 'uninstall', 'appId': _FakeTestDeviceService.resolvedAppId},
            <String, Object?>{
              'event': 'install',
              'bundleUri': prebuiltDir.absolute.uri.toString(),
              'prebuiltApplication': true,
            },
          ]),
        );

        logger.clear();
        await runner.run(<String>['install', '-d', 'fake_test_device', '--uninstall-only']);
        expect(
          logger.statusText,
          contains(
            'Uninstalling ${_FakeTestDeviceService.resolvedAppId} from Fake Test Extension Device...',
          ),
        );
        logger.clear();
        await runner.run(<String>['install', '-d', 'fake_test_device', '--uninstall-only']);
        expect(
          logger.statusText,
          contains(
            '${_FakeTestDeviceService.resolvedAppId} not found on Fake Test Extension Device, skipping uninstall',
          ),
        );
      });

      test('InstallCommand preserves installed app when built bundle is missing, then installs once built', () async {
        fileSystem.file('prebuilt.bin').createSync();
        final TestFlutterCommandRunner runner = createRunnerWith(
          InstallCommand(
            context: TestInstallCommandContext(
              applicationPackageFactory: _FakeApplicationPackageFactory(),
              deviceManager: deviceManager,
              toolContext: toolContext,
            ),
            verboseHelp: false,
          ),
        );

        await runner.run(<String>[
          'install',
          '-d',
          'fake_test_device',
          '--use-application-binary=prebuilt.bin',
        ]);
        await pumpEventQueue();
        recordedEvents.clear();
        logger.clear();

        await expectLater(
          runner.run(<String>['install', '-d', 'fake_test_device', '--flavor', 'prod']),
          throwsToolExit(message: 'Install failed'),
        );
        await pumpEventQueue();
        expect(
          logger.errorText,
          contains(
            'Run "flutter build fake-test-build" first, or pass "--use-application-binary".',
          ),
        );
        expect(
          recordedEvents.where(
            (Map<String, Object?> e) =>
                e['event'] == 'build' ||
                e['event'] == 'isAppInstalled' ||
                e['event'] == 'uninstall',
          ),
          isEmpty,
        );

        logger.clear();
        final File builtBundle =
            fileSystem.currentDirectory
                .childDirectory('build')
                .childDirectory('custom_os')
                .childDirectory('prod')
                .childDirectory('release')
                .childFile('app.pkg')
              ..createSync(recursive: true);
        await runner.run(<String>['install', '-d', 'fake_test_device', '--flavor', 'prod']);
        await pumpEventQueue();
        expect(logger.statusText, contains('Uninstalling old version...'));
        expect(
          recordedEvents,
          contains(
            equals(<String, Object?>{
              'event': 'install',
              'bundleUri': builtBundle.absolute.uri.toString(),
              'prebuiltApplication': false,
            }),
          ),
        );
      });

      test('InstallCommand throws ToolExit when supportsInstall is false', () async {
        final TestFlutterCommandRunner runner = createRunnerWith(
          InstallCommand(
            context: TestInstallCommandContext(
              applicationPackageFactory: _FakeApplicationPackageFactory(),
              deviceManager: deviceManager,
              toolContext: toolContext,
            ),
            verboseHelp: false,
          ),
        );
        await expectLater(
          runner.run(<String>['install', '-d', 'no_install_device']),
          throwsToolExit(message: 'flutter install is not supported on No Install Device'),
        );
      });

      test('installApp treats supportsInstall false ExtensionBackedDevice as no-op without missing-bundle error', () async {
        final List<Device> devices = await deviceManager.getDevices();
        final Device noInstallDevice = devices.firstWhere(
          (Device d) => d.id == 'no_install_device',
        );

        final bool installed = await installApp(
          noInstallDevice,
          ExtensionBackedApplicationPackage(id: 'test_app'),
          logger: logger,
        );
        expect(installed, isTrue);
        expect(logger.errorText, isEmpty);
        expect(recordedEvents, isEmpty);
      });

      test('FlutterDriverService resolves extension package and tears down cleanly', () async {
        final List<Device> devices = await deviceManager.getDevices();
        final Device device = devices.firstWhere((Device d) => d.id == 'fake_test_device');
        final fakeVmServiceHost = FakeVmServiceHost(requests: const <VmServiceExpectation>[]);
        final driver = FlutterDriverService(
          context: TestFlutterDriverServiceContext(
            applicationPackageFactory: _FakeApplicationPackageFactory(),
            devtoolsLauncher: FakeDevtoolsLauncher(),
            toolContext: toolContext,
          ),
          dartSdkPath: 'dart',
          vmServiceConnector: (
            Uri httpUri, {
            ReloadSources? reloadSources,
            Restart? restart,
            CompileExpression? compileExpression,
            FlutterProject? flutterProject,
            FlutterVersion? flutterVersion,
            PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
            CompressionOptions compression = CompressionOptions.compressionDefault,
            Device? device,
            required Logger logger,
          }) async => fakeVmServiceHost.vmService,
        );

        await driver.start(
          BuildInfo.debug,
          device,
          DebuggingOptions.enabled(BuildInfo.debug, enableDds: false),
          mainPath: 'test_driver/app.dart',
        );
        await driver.stop();
        await pumpEventQueue();
        expect(logger.errorText, isEmpty);
        expect(
          recordedEvents,
          containsAll(<Object>[
            <String, Object?>{'event': 'stopApp', 'deviceId': 'fake_test_device'},
            <String, Object?>{'event': 'uninstall', 'appId': _FakeTestDeviceService.resolvedAppId},
          ]),
        );
      });

      test('IntegrationTestTestDevice resolves extension package and tears down cleanly', () async {
        final List<Device> devices = await deviceManager.getDevices();
        final Device device = devices.firstWhere((Device d) => d.id == 'fake_test_device');
        expect(await device.targetPlatform, TargetPlatform.unsupported);

        final testDevice = IntegrationTestTestDevice(
          compileExpression: null,
          context: TestIntegrationTestDeviceContext(
            applicationPackageFactory: _FakeApplicationPackageFactory(),
            artifacts: toolContext.artifacts,
            flutterVersion: toolContext.flutterVersion,
            logger: toolContext.logger,
          ),
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug, enableDds: false),
          device: device,
          id: 1,
          userIdentifier: null,
          vmServiceConnector:
              (
                Uri httpUri, {
                ReloadSources? reloadSources,
                Restart? restart,
                CompileExpression? compileExpression,
                FlutterProject? flutterProject,
                FlutterVersion? flutterVersion,
                PrintStructuredErrorLogMethod? printStructuredErrorLogMethod,
                CompressionOptions compression = CompressionOptions.compressionDefault,
                Device? device,
                required Logger logger,
              }) async => throw TestDeviceException(
                'Simulated VM service connect stop',
                StackTrace.current,
              ),
        );

        await expectLater(
          testDevice.start('/tmp/flutter_test_listener.1234/listener.dart'),
          throwsA(
            isA<TestDeviceException>().having(
              (TestDeviceException e) => e.message,
              'message',
              'Simulated VM service connect stop',
            ),
          ),
        );
        await testDevice.kill();
        await pumpEventQueue();

        expect(
          recordedEvents,
          containsAll(<Object>[
            <String, Object?>{
              'event': 'build',
              'buildMode': 'debug',
              'mainPath': '/tmp/flutter_test_listener.1234/listener.dart',
            },
            <String, Object?>{'event': 'stopApp', 'deviceId': 'fake_test_device'},
            <String, Object?>{'event': 'uninstall', 'appId': _FakeTestDeviceService.resolvedAppId},
          ]),
        );
      });
    });

    group('ScreenshotCommand', () {
      (TestFlutterCommandRunner, BufferLogger, Directory) setUpScreenshotCommand() {
        final logger = BufferLogger.test();
        final localFs = LocalFileSystem.test(signals: LocalSignals.instance);
        addTearDown(localFs.dispose);
        final Directory tempDir = localFs.systemTempDirectory.createTempSync(
          'flutter_tool_extensions_screenshot_test.',
        );
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
        final toolContext = FakeToolContext(fs: localFs, logger: logger);
        final manager = ExtensionManager(
          entryPoints: <ExtensionEntryPoint>[_createFakeAppLaunchEntryPoint()],
          featureFlags: featureFlags,
          toolContext: toolContext,
        );
        addTearDown(manager.dispose);

        final deviceManager = TestDeviceManager(
          fileSystem: localFs,
          logger: logger,
          discoverers: <DeviceDiscovery>[
            ExtensionDevices(
              extensionArtifactManager: FakeExtensionArtifactManager(),
              extensionBuildManager: ExtensionBuildManager(
                extensionManager: manager,
                featureFlags: featureFlags,
                logger: logger,
              ),
              extensionManager: manager,
              fileSystem: localFs,
              logger: logger,
            ),
          ],
        );
        final runner =
            TestFlutterCommandRunner(
              deviceManager: deviceManager,
              featureFlags: featureFlags,
              toolContext: toolContext,
            )..addCommand(
              ScreenshotCommand(
                context: TestTargetDevicesCommandContext(
                  deviceManager: deviceManager,
                  toolContext: toolContext,
                ),
              ),
            );
        return (runner, logger, tempDir);
      }

      test('delegates to extension DeviceService.takeScreenshot when supported', () async {
        final (TestFlutterCommandRunner runner, BufferLogger logger, Directory tempDir) =
            setUpScreenshotCommand();
        final File outputFile = tempDir.childFile('capture.png');

        await runner.run(<String>['screenshot', '-d', 'fake_test_device', '-o', outputFile.path]);

        expect(outputFile.existsSync(), isTrue);
        expect(outputFile.readAsBytesSync(), _fakePngBytes);
        expect(logger.statusText, contains('Screenshot written to'));
      });

      test('throws ToolExit when extension device does not support screenshots', () async {
        final (TestFlutterCommandRunner runner, _, _) = setUpScreenshotCommand();

        await expectLater(
          () => runner.run(<String>['screenshot', '-d', 'no_target_device']),
          throwsToolExit(message: 'Screenshot not supported for No Target Device.'),
        );
      });
    });
  });
}

class _LogLineWaitingBufferLogger extends BufferLogger {
  _LogLineWaitingBufferLogger({required this.targetLine}) : super.test();

  final String targetLine;
  final receivedTargetLine = Completer<void>();

  @override
  void printStatus(
    String message, {
    bool? emphasis,
    TerminalColor? color,
    bool? newline,
    int? indent,
    int? hangingIndent,
    bool? wrap,
  }) {
    super.printStatus(
      message,
      emphasis: emphasis,
      color: color,
      newline: newline,
      indent: indent,
      hangingIndent: hangingIndent,
      wrap: wrap,
    );
    if (message == targetLine && !receivedTargetLine.isCompleted) {
      receivedTargetLine.complete();
    }
  }
}

class TestDeviceManager extends DeviceManager {
  TestDeviceManager({
    required super.logger,
    List<DeviceDiscovery>? discoverers,
    FileSystem? fileSystem,
  }) : deviceDiscoverers = discoverers ?? <DeviceDiscovery>[],
       super(fileSystem: fileSystem ?? MemoryFileSystem.test());

  @override
  final List<DeviceDiscovery> deviceDiscoverers;
}

class _FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {
  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async {
    throw UnsupportedError('Unexpected getPackageForPlatform($platform) on extension device');
  }
}

class _FakeProcessSignal extends Fake implements ProcessSignal {
  late final _controller = StreamController<ProcessSignal>();

  @override
  Stream<ProcessSignal> watch() => _controller.stream;

  @override
  bool send(int pid) {
    _controller.add(this);
    return true;
  }
}
