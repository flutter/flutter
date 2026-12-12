// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/desktop_device.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/macos/macos_ipad_device.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  group('MacOSDesignedForIPadDevices', () {
    tearDown(() {
      MacOSDesignedForIPadDevices.allowDiscovery = false;
    });

    test('does not support non-macOS platforms', () async {
      MacOSDesignedForIPadDevices.allowDiscovery = true;
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: FakeIOSWorkflow(canListDevices: true),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          platform: FakePlatform(operatingSystem: 'windows'),
          processManager: FakeProcessManager.any(),
        ),
      );

      expect(discoverer.supportsPlatform, isFalse);
    });

    test('discovery not allowed', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: FakeIOSWorkflow(canListDevices: true),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('discovery not allowed does not query iosWorkflow.canListDevices', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: _UnusedIOSWorkflow(),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: FakeProcessManager.any(),
        ),
      );

      expect(discoverer.canListAnything, isFalse);
      expect(await discoverer.devices(), isEmpty);
    });

    test('no device on x86', () async {
      MacOSDesignedForIPadDevices.allowDiscovery = true;
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: FakeIOSWorkflow(canListDevices: true),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_x64),
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('no device on when iOS development off', () async {
      MacOSDesignedForIPadDevices.allowDiscovery = true;
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: FakeIOSWorkflow(canListDevices: false),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('device discovery on arm', () async {
      MacOSDesignedForIPadDevices.allowDiscovery = true;
      final discoverer = MacOSDesignedForIPadDevices(
        iosWorkflow: FakeIOSWorkflow(canListDevices: true),
        mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
          analytics: const NoOpAnalytics(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      List<Device> devices = await discoverer.devices();
      expect(devices, hasLength(1));

      final Device device = devices.single;
      expect(device, isA<MacOSDesignedForIPadDevice>());
      expect(device.id, 'mac-designed-for-ipad');

      // Timeout ignored.
      devices = await discoverer.discoverDevices(timeout: const Duration(seconds: 10));
      expect(devices, hasLength(1));
    });
  });

  test('MacOSDesignedForIPadDevice properties', () async {
    final device = MacOSDesignedForIPadDevice(
      mdnsVmServiceDiscovery: MDnsVmServiceDiscovery(
        analytics: const NoOpAnalytics(),
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystem: 'macos'),
      ),
      toolContext: FakeToolContext(
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
        processManager: FakeProcessManager.any(),
      ),
    );
    expect(device.id, 'mac-designed-for-ipad');
    expect(await device.isLocalEmulator, isFalse);
    expect(device.name, 'Mac Designed for iPad');
    expect(device.portForwarder, isNot(isNull));
    expect(await device.targetPlatform, TargetPlatform.darwin);

    expect(await device.installApp(FakeApplicationPackage()), isTrue);
    expect(await device.isAppInstalled(FakeApplicationPackage()), isTrue);
    expect(await device.isLatestBuildInstalled(FakeApplicationPackage()), isTrue);
    expect(await device.uninstallApp(FakeApplicationPackage()), isTrue);

    expect(await device.isSupported(), isTrue);
    expect(device.getLogReader(), isA<DesktopLogReader>());

    expect(await device.stopApp(FakeIOSApp()), isFalse);

    await expectLater(
      () => device.startApp(
        FakeIOSApp(),
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.debug),
      ),
      throwsA(isA<UnimplementedError>()),
    );
    await expectLater(
      () => device.buildForDevice(buildInfo: BuildInfo.debug),
      throwsA(isA<UnimplementedError>()),
    );
    expect(device.executablePathForDevice(FakeIOSApp(), BuildInfo.debug), null);
  });
}

class FakeIOSWorkflow extends Fake implements IOSWorkflow {
  FakeIOSWorkflow({required this.canListDevices});

  @override
  final bool canListDevices;
}

class _UnusedIOSWorkflow extends Fake implements IOSWorkflow {}

class FakeApplicationPackage extends Fake implements ApplicationPackage {}

class FakeIOSApp extends Fake implements IOSApp {}
