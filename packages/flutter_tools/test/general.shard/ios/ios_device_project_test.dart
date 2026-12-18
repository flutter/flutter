// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/ios/core_devices.dart';
import 'package:flutter_tools/src/ios/devices.dart';
import 'package:flutter_tools/src/ios/ios_deploy.dart';
import 'package:flutter_tools/src/ios/iproxy.dart';
import 'package:flutter_tools/src/ios/mac.dart';
import 'package:flutter_tools/src/ios/xcode_debug.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_ios_contexts.dart';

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
    cache: Cache.test(fileSystem: fileSystem, processManager: processManager),
    fs: fileSystem,
    logger: logger,
    platform: platform,
    processManager: processManager,
  );
  return IOSDevice(
    'test',
    context: TestIOSDeviceContext(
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
    iosDeploy: IOSDeploy(toolContext: toolContext),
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

class FakeXcodeDebug extends Fake implements XcodeDebug {}

class FakeIOSCoreDeviceControl extends Fake implements IOSCoreDeviceControl {}

class FakeIOSCoreDeviceLauncher extends Fake implements IOSCoreDeviceLauncher {}

class FakeAnalytics extends Fake implements Analytics {}
