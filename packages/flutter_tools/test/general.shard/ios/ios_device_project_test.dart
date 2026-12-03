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
import 'package:flutter_tools/src/macos/xcode.dart';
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
  final context = _TestIOSDeviceContext(
    analytics: FakeAnalytics(),
    artifacts: Artifacts.test(),
    cache: Cache.test(processManager: processManager),
    cocoaPods: FakeCocoaPods(),
    featureFlags: TestFeatureFlags(isLLDBDebuggingEnabled: true),
    fs: fileSystem,
    logger: logger,
    mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
      analytics: const NoOpAnalytics(),
      logger: logger,
      platform: platform,
    ),
    platform: platform,
    plistParser: FakePlistParser(),
    processManager: processManager,
    templateRenderer: FakeTemplateRenderer(),
    xcode: FakeXcode(),
    xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
  );
  return IOSDevice(
    'test',
    context: context,
    iosDeploy: IOSDeploy(context: context),
    iMobileDevice: IMobileDevice.test(processManager: processManager),
    coreDeviceControl: FakeIOSCoreDeviceControl(),
    coreDeviceLauncher: FakeIOSCoreDeviceLauncher(),
    xcodeDebug: FakeXcodeDebug(),
    name: 'iPhone 1',
    sdkVersion: '13.3',
    cpuArch: .arm64,
    iProxy: IProxy.test(logger: logger, processManager: processManager),
    connectionInterface: DeviceConnectionInterface.attached,
    isConnected: true,
    isPaired: true,
    devModeEnabled: true,
    isCoreDevice: false,
  );
}

class _TestIOSDeviceContext implements IOSDeviceContext, IOSDeployContext {
  _TestIOSDeviceContext({
    required this.analytics,
    required this.artifacts,
    required this.cache,
    required this.cocoaPods,
    required this.featureFlags,
    required this.fs,
    required this.logger,
    required this.mdnsVmServiceDiscovery,
    required this.platform,
    required this.plistParser,
    required this.processManager,
    required this.templateRenderer,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  final ProcessManager processManager;

  @override
  final Analytics analytics;
  @override
  final Artifacts artifacts;
  @override
  final BotDetector botDetector = const FakeBotDetector(false);
  @override
  final Cache cache;
  @override
  final CocoaPods cocoaPods;
  @override
  final Config config = FakeConfig();
  @override
  final FeatureFlags featureFlags;
  @override
  late final FileSystemUtils fileSystemUtils = FileSystemUtils(fileSystem: fs, platform: platform);
  @override
  final FlutterVersion flutterVersion = FakeFlutterVersion();
  @override
  final FileSystem fs;
  @override
  final Logger logger;
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;
  @override
  final OperatingSystemUtils os = FakeOperatingSystemUtils();
  @override
  final Platform platform;
  @override
  final PlistParser plistParser;
  @override
  late final ProcessUtils processUtils = ProcessUtils(
    processManager: processManager,
    logger: logger,
  );
  @override
  late final FlutterProjectFactory projectFactory = FlutterProjectFactory(
    config: config,
    featureFlags: featureFlags,
    fileSystem: fs,
    logger: logger,
    plistParser: plistParser,
    xcode: xcode,
    xcodeProjectInterpreter: xcodeProjectInterpreter,
  );
  @override
  final ShutdownHooks shutdownHooks = ShutdownHooks();
  @override
  final SystemClock systemClock = const SystemClock();
  @override
  final TemplateRenderer templateRenderer;
  @override
  late final AnsiTerminal terminal = AnsiTerminal(platform: platform, stdio: FakeStdio());
  @override
  final UserMessages userMessages = UserMessages();
  @override
  final Xcode xcode;
  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}

class FakeXcodeDebug extends Fake implements XcodeDebug {}

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}
