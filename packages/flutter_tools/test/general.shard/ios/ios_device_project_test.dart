// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/core_devices.dart';
import 'package:flutter_tools/src/ios/devices.dart';
import 'package:flutter_tools/src/ios/ios_deploy.dart';
import 'package:flutter_tools/src/ios/iproxy.dart';
import 'package:flutter_tools/src/ios/mac.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcode_debug.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  test('IOSDevice.isSupportedForProject is true on module project', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml')
      ..createSync()
      ..writeAsStringSync(r'''
name: example
flutter:
  module: {}
  ''');
    final FlutterProject flutterProject = FlutterProject.fromDirectory(
      fileSystem.currentDirectory,
      logger: BufferLogger.test(),
    );
    final IOSDevice device = setUpIOSDevice(fileSystem);

    expect(device.isSupportedForProject(flutterProject), true);
  });

  test('IOSDevice.isSupportedForProject is true with editable host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    fileSystem.directory('ios').createSync();
    final FlutterProject flutterProject = FlutterProject.fromDirectory(
      fileSystem.currentDirectory,
      logger: BufferLogger.test(),
    );
    final IOSDevice device = setUpIOSDevice(fileSystem);

    expect(device.isSupportedForProject(flutterProject), true);
  });

  test('IOSDevice.isSupportedForProject is false with no host app and no module', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    final FlutterProject flutterProject = FlutterProject.fromDirectory(
      fileSystem.currentDirectory,
      logger: BufferLogger.test(),
    );
    final IOSDevice device = setUpIOSDevice(fileSystem);

    expect(device.isSupportedForProject(flutterProject), false);
  });
}

IOSDevice setUpIOSDevice(FileSystem fileSystem) {
  final Platform platform = FakePlatform(operatingSystem: 'macos');
  final Logger logger = BufferLogger.test();
  final ProcessManager processManager = FakeProcessManager.any();
  final artifacts = Artifacts.test();
  final cache = Cache.test(processManager: FakeProcessManager.any());
  final config = Config.test();
  final processUtils = ProcessUtils(logger: logger, processManager: processManager);
  final context = _TestIOSDeviceContext(
    analytics: FakeAnalytics(),
    artifacts: artifacts,
    botDetector: const FakeBotDetector(false),
    cache: cache,
    cocoaPods: FakeCocoaPods(),
    config: config,
    featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
    fileSystemUtils: FileSystemUtils(fileSystem: fileSystem, platform: platform),
    flutterVersion: FakeFlutterVersion(),
    fs: fileSystem,
    logger: logger,
    os: FakeOperatingSystemUtils(),
    platform: platform,
    plistParser: FakePlistParser(),
    processUtils: processUtils,
    projectFactory: FlutterProjectFactory(config: config, fileSystem: fileSystem, logger: logger),
    shutdownHooks: ShutdownHooks(),
    systemClock: const SystemClock(),
    templateRenderer: FakeTemplateRenderer(),
    terminal: AnsiTerminal(stdio: FakeStdio(), platform: platform),
    userMessages: UserMessages(),
    xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
  );
  return IOSDevice(
    'test',
    featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
    context: context,
    xcode: FakeXcode(),
    iosDeploy: IOSDeploy(context: context),
    analytics: FakeAnalytics(),
    cocoaPods: FakeCocoaPods(),
    iMobileDevice: IMobileDevice.test(processManager: processManager),
    coreDeviceControl: FakeIOSCoreDeviceControl(),
    coreDeviceLauncher: FakeIOSCoreDeviceLauncher(),
    xcodeDebug: FakeXcodeDebug(),
    xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
    name: 'iPhone 1',
    sdkVersion: '13.3',
    cpuArch: .arm64,
    iProxy: IProxy.test(logger: logger, processManager: processManager),
    connectionInterface: DeviceConnectionInterface.attached,
    isConnected: true,
    isPaired: true,
    devModeEnabled: true,
    isCoreDevice: false,
    mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
      analytics: const NoOpAnalytics(),
      logger: logger,
      platform: platform,
    ),
    templateRenderer: FakeTemplateRenderer(),
  );
}

class FakeXcodeDebug extends Fake implements XcodeDebug {}

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}

/// Concrete test implementation of [IOSDeviceContext] and [IOSDeployContext].
class _TestIOSDeviceContext({
  @override required final Analytics analytics,
  @override required final Artifacts artifacts,
  @override required final BotDetector botDetector,
  @override required final Cache cache,
  @override required final CocoaPods cocoaPods,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystemUtils fileSystemUtils,
  @override required final FlutterVersion flutterVersion,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final PlistParser plistParser,
  @override required final ProcessUtils processUtils,
  @override required final FlutterProjectFactory projectFactory,
  @override required final ShutdownHooks shutdownHooks,
  @override required final SystemClock systemClock,
  @override required final TemplateRenderer templateRenderer,
  @override required final AnsiTerminal terminal,
  @override required final UserMessages userMessages,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) implements IOSDeviceContext, IOSDeployContext;
