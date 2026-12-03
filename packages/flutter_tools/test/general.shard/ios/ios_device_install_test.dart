// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/ios/core_devices.dart';
import 'package:flutter_tools/src/ios/devices.dart';
import 'package:flutter_tools/src/ios/ios_deploy.dart';
import 'package:flutter_tools/src/ios/iproxy.dart';
import 'package:flutter_tools/src/ios/mac.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcode_debug.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;
import '../../src/fakes.dart';

const kDyLdLibEntry = <String, String>{'DYLD_LIBRARY_PATH': '/path/to/libraries'};

void main() {
  late Artifacts artifacts;
  late String iosDeployPath;
  late FileSystem fileSystem;
  late Directory bundleDirectory;

  setUp(() {
    artifacts = Artifacts.test();
    fileSystem = MemoryFileSystem.test();
    bundleDirectory = fileSystem.directory('bundle');
    iosDeployPath = artifacts.getHostArtifact(HostArtifact.iosDeploy).path;
  });

  test('IOSDevice.installApp calls ios-deploy correctly with USB', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: fileSystem.currentDirectory,
      applicationPackage: bundleDirectory,
    );
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[iosDeployPath, '--id', '1234', '--bundle', '/', '--no-wifi'],
        environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
      ),
    ]);
    final IOSDevice device = setUpIOSDevice(
      processManager: processManager,
      fileSystem: fileSystem,
      interfaceType: DeviceConnectionInterface.attached,
      artifacts: artifacts,
    );
    final bool wasInstalled = await device.installApp(iosApp);

    expect(wasInstalled, true);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IOSDevice.installApp calls ios-deploy correctly with network', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: fileSystem.currentDirectory,
      applicationPackage: bundleDirectory,
    );
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[iosDeployPath, '--id', '1234', '--bundle', '/'],
        environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
      ),
    ]);
    final IOSDevice device = setUpIOSDevice(
      processManager: processManager,
      fileSystem: fileSystem,
      interfaceType: DeviceConnectionInterface.wireless,
      artifacts: artifacts,
    );
    final bool wasInstalled = await device.installApp(iosApp);

    expect(wasInstalled, true);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IOSDevice.installApp uses devicectl for CoreDevices', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: fileSystem.currentDirectory,
      applicationPackage: bundleDirectory,
    );

    final processManager = FakeProcessManager.empty();

    final IOSDevice device = setUpIOSDevice(
      processManager: processManager,
      fileSystem: fileSystem,
      interfaceType: DeviceConnectionInterface.attached,
      artifacts: artifacts,
      isCoreDevice: true,
    );
    final bool wasInstalled = await device.installApp(iosApp);

    expect(wasInstalled, true);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IOSDevice.uninstallApp calls ios-deploy correctly', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: bundleDirectory,
      applicationPackage: bundleDirectory,
    );
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[iosDeployPath, '--id', '1234', '--uninstall_only', '--bundle_id', 'app'],
        environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
      ),
    ]);
    final IOSDevice device = setUpIOSDevice(processManager: processManager, artifacts: artifacts);
    final bool wasUninstalled = await device.uninstallApp(iosApp);

    expect(wasUninstalled, true);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IOSDevice.uninstallApp uses devicectl for CoreDevices', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: fileSystem.currentDirectory,
      applicationPackage: bundleDirectory,
    );

    final processManager = FakeProcessManager.empty();

    final IOSDevice device = setUpIOSDevice(
      processManager: processManager,
      fileSystem: fileSystem,
      interfaceType: DeviceConnectionInterface.attached,
      artifacts: artifacts,
      isCoreDevice: true,
    );
    final bool wasUninstalled = await device.uninstallApp(iosApp);

    expect(wasUninstalled, true);
    expect(processManager, hasNoRemainingExpectations);
  });

  group('isAppInstalled', () {
    test('catches ProcessException from ios-deploy', () async {
      final IOSApp iosApp = PrebuiltIOSApp(
        projectBundleId: 'app',
        uncompressedBundle: bundleDirectory,
        applicationPackage: bundleDirectory,
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            iosDeployPath,
            '--id',
            '1234',
            '--exists',
            '--timeout',
            '10',
            '--bundle_id',
            'app',
          ],
          environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
          exception: const ProcessException('ios-deploy', <String>[]),
        ),
      ]);
      final IOSDevice device = setUpIOSDevice(processManager: processManager, artifacts: artifacts);
      final bool isAppInstalled = await device.isAppInstalled(iosApp);

      expect(isAppInstalled, false);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('returns true when app is installed', () async {
      final IOSApp iosApp = PrebuiltIOSApp(
        projectBundleId: 'app',
        uncompressedBundle: bundleDirectory,
        applicationPackage: bundleDirectory,
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            iosDeployPath,
            '--id',
            '1234',
            '--exists',
            '--timeout',
            '10',
            '--bundle_id',
            'app',
          ],
          environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
        ),
      ]);
      final IOSDevice device = setUpIOSDevice(processManager: processManager, artifacts: artifacts);
      final bool isAppInstalled = await device.isAppInstalled(iosApp);

      expect(isAppInstalled, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('returns false when app is not installed', () async {
      final IOSApp iosApp = PrebuiltIOSApp(
        projectBundleId: 'app',
        uncompressedBundle: bundleDirectory,
        applicationPackage: bundleDirectory,
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            iosDeployPath,
            '--id',
            '1234',
            '--exists',
            '--timeout',
            '10',
            '--bundle_id',
            'app',
          ],
          environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
          exitCode: 255,
        ),
      ]);
      final logger = BufferLogger.test();
      final IOSDevice device = setUpIOSDevice(
        processManager: processManager,
        logger: logger,
        artifacts: artifacts,
      );
      final bool isAppInstalled = await device.isAppInstalled(iosApp);

      expect(isAppInstalled, isFalse);
      expect(processManager, hasNoRemainingExpectations);
      expect(logger.traceText, contains('${iosApp.id} not installed on ${device.id}'));
    });

    test('returns false on command timeout or other error', () async {
      final IOSApp iosApp = PrebuiltIOSApp(
        projectBundleId: 'app',
        uncompressedBundle: bundleDirectory,
        applicationPackage: bundleDirectory,
      );
      const stderr =
          '2020-03-26 17:48:43.484 ios-deploy[21518:5501783] [ !! ] Timed out waiting for device';
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: <String>[
            iosDeployPath,
            '--id',
            '1234',
            '--exists',
            '--timeout',
            '10',
            '--bundle_id',
            'app',
          ],
          environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
          stderr: stderr,
          exitCode: 253,
        ),
      ]);
      final logger = BufferLogger.test();
      final IOSDevice device = setUpIOSDevice(
        processManager: processManager,
        logger: logger,
        artifacts: artifacts,
      );
      final bool isAppInstalled = await device.isAppInstalled(iosApp);

      expect(isAppInstalled, isFalse);
      expect(processManager, hasNoRemainingExpectations);
      expect(logger.traceText, contains(stderr));
    });

    test('uses devicectl for CoreDevices', () async {
      final IOSApp iosApp = PrebuiltIOSApp(
        projectBundleId: 'app',
        uncompressedBundle: fileSystem.currentDirectory,
        applicationPackage: bundleDirectory,
      );

      final processManager = FakeProcessManager.empty();

      final IOSDevice device = setUpIOSDevice(
        processManager: processManager,
        fileSystem: fileSystem,
        interfaceType: DeviceConnectionInterface.attached,
        artifacts: artifacts,
        isCoreDevice: true,
      );
      final bool wasInstalled = await device.isAppInstalled(iosApp);

      expect(wasInstalled, true);
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  test('IOSDevice.installApp catches ProcessException from ios-deploy', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: fileSystem.currentDirectory,
      applicationPackage: bundleDirectory,
    );
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[iosDeployPath, '--id', '1234', '--bundle', '/', '--no-wifi'],
        environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
        exception: const ProcessException('ios-deploy', <String>[]),
      ),
    ]);
    final IOSDevice device = setUpIOSDevice(processManager: processManager, artifacts: artifacts);
    final bool wasAppInstalled = await device.installApp(iosApp);

    expect(wasAppInstalled, false);
  });

  test('IOSDevice.uninstallApp catches ProcessException from ios-deploy', () async {
    final IOSApp iosApp = PrebuiltIOSApp(
      projectBundleId: 'app',
      uncompressedBundle: bundleDirectory,
      applicationPackage: bundleDirectory,
    );
    final processManager = FakeProcessManager.list(<FakeCommand>[
      FakeCommand(
        command: <String>[iosDeployPath, '--id', '1234', '--uninstall_only', '--bundle_id', 'app'],
        environment: const <String, String>{'PATH': '/usr/bin:null', ...kDyLdLibEntry},
        exception: const ProcessException('ios-deploy', <String>[]),
      ),
    ]);
    final IOSDevice device = setUpIOSDevice(processManager: processManager, artifacts: artifacts);
    final bool wasAppUninstalled = await device.uninstallApp(iosApp);

    expect(wasAppUninstalled, false);
  });
}

IOSDevice setUpIOSDevice({
  required ProcessManager processManager,
  FileSystem? fileSystem,
  Logger? logger,
  DeviceConnectionInterface? interfaceType,
  Artifacts? artifacts,
  bool isCoreDevice = false,
}) {
  logger ??= BufferLogger.test();
  final platform = FakePlatform(operatingSystem: 'macos', environment: <String, String>{});
  artifacts ??= Artifacts.test();
  final cache = Cache.test(
    platform: platform,
    artifacts: <ArtifactSet>[FakeDyldEnvironmentArtifact()],
    processManager: FakeProcessManager.any(),
  );
  final FileSystem testFileSystem = fileSystem ?? MemoryFileSystem.test();
  final toolContext = FakeToolContext(
    artifacts: artifacts,
    cache: cache,
    fs: testFileSystem,
    logger: logger,
    platform: platform,
    processManager: processManager,
  );
  return IOSDevice(
    '1234',
    name: 'iPhone 1',
    context: _TestIOSDeviceContext(
      analytics: FakeAnalytics(),
      cocoaPods: FakeCocoaPods(),
      featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
      mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
        analytics: const NoOpAnalytics(),
        logger: logger,
        platform: platform,
      ),
      plistParser: FakePlistParser(),
      templateRenderer: FakeTemplateRenderer(),
      toolContext: toolContext,
      xcode: FakeXcode(),
      xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
    ),
    sdkVersion: '13.3',
    cpuArch: .arm64,
    iMobileDevice: IMobileDevice(
      logger: logger,
      processManager: processManager,
      artifacts: artifacts,
      cache: cache,
    ),
    iosDeploy: IOSDeploy(context: _TestIOSDeployContext(toolContext)),
    coreDeviceControl: FakeIOSCoreDeviceControl(),
    coreDeviceLauncher: FakeIOSCoreDeviceLauncher(),
    xcodeDebug: FakeXcodeDebug(),
    iProxy: IProxy.test(logger: logger, processManager: processManager),
    connectionInterface: interfaceType ?? DeviceConnectionInterface.attached,
    isConnected: true,
    isPaired: true,
    devModeEnabled: true,
    isCoreDevice: isCoreDevice,
  );
}

class _TestIOSDeviceContext implements IOSDeviceContext {
  _TestIOSDeviceContext({
    required this.analytics,
    required this.cocoaPods,
    required this.featureFlags,
    required this.mdnsVmServiceDiscovery,
    required this.plistParser,
    required this.templateRenderer,
    required this.toolContext,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  @override
  final Analytics analytics;
  @override
  Artifacts get artifacts => toolContext.artifacts;
  @override
  BotDetector get botDetector => toolContext.botDetector;
  @override
  Cache get cache => toolContext.cache;
  @override
  final CocoaPods cocoaPods;
  @override
  Config get config => toolContext.config;
  @override
  final FeatureFlags featureFlags;
  @override
  FileSystemUtils get fileSystemUtils => toolContext.fileSystemUtils;
  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;
  @override
  FileSystem get fs => toolContext.fs;
  @override
  Logger get logger => toolContext.logger;
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;
  @override
  OperatingSystemUtils get os => toolContext.os;
  @override
  Platform get platform => toolContext.platform;
  @override
  final PlistParser plistParser;
  @override
  ProcessUtils get processUtils => toolContext.processUtils;
  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;
  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;
  @override
  SystemClock get systemClock => toolContext.systemClock;
  @override
  final TemplateRenderer templateRenderer;
  @override
  AnsiTerminal get terminal => toolContext.terminal;
  final ToolContext toolContext;
  @override
  UserMessages get userMessages => toolContext.userMessages;
  @override
  final Xcode xcode;
  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}

class _TestIOSDeployContext implements IOSDeployContext {
  _TestIOSDeployContext(this._toolContext);

  final ToolContext _toolContext;

  @override
  Artifacts get artifacts => _toolContext.artifacts;
  @override
  Cache get cache => _toolContext.cache;
  @override
  Logger get logger => _toolContext.logger;
  @override
  Platform get platform => _toolContext.platform;
  @override
  ProcessUtils get processUtils => _toolContext.processUtils;
}

class FakeXcodeDebug extends Fake implements XcodeDebug {}

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {
  @override
  Future<(bool, IOSCoreDeviceInstallResult?)> installApp({
    required String deviceId,
    required String bundlePath,
  }) async {
    final result = IOSCoreDeviceInstallResult.fromJson(<String, Object?>{
      'info': <String, Object?>{'outcome': 'success'},
    });
    return (true, result);
  }

  @override
  Future<bool> uninstallApp({required String deviceId, required String bundleId}) async {
    return true;
  }

  @override
  Future<bool> isAppInstalled({required String deviceId, required String bundleId}) async {
    return true;
  }
}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}
