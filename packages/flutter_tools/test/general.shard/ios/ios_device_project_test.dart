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
import 'package:flutter_tools/src/context/tool_context.dart';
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
  final toolContext = FakeToolContext(
    artifacts: Artifacts.test(),
    cache: Cache.test(processManager: processManager),
    fs: fileSystem,
    logger: logger,
    platform: platform,
    processManager: processManager,
  );
  return IOSDevice(
    'test',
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
    iosDeploy: IOSDeploy(context: _TestIOSDeployContext(toolContext)),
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

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}
