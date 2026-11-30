// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/linux/application_package.dart';
import 'package:flutter_tools/src/linux/linux_device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';

final linux = FakePlatform();
final windows = FakePlatform(operatingSystem: 'windows');

void main() {
  test('LinuxDevice defaults', () async {
    final device = LinuxDevice(
      analytics: const NoOpAnalytics(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      toolContext: FakeToolContext(
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(),
        processManager: FakeProcessManager.any(),
      ),
    );

    final linuxApp = PrebuiltLinuxApp(executable: 'foo');
    expect(await device.targetPlatform, TargetPlatform.linux_x64);
    expect(device.name, 'Linux');
    expect(await device.installApp(linuxApp), true);
    expect(await device.uninstallApp(linuxApp), true);
    expect(await device.isLatestBuildInstalled(linuxApp), true);
    expect(await device.isAppInstalled(linuxApp), true);
    expect(await device.stopApp(linuxApp), true);
    expect(device.category, Category.desktop);

    expect(device.supportsRuntimeMode(BuildMode.debug), true);
    expect(device.supportsRuntimeMode(BuildMode.profile), true);
    expect(device.supportsRuntimeMode(BuildMode.release), true);
    expect(device.supportsRuntimeMode(BuildMode.jitRelease), false);
  });

  test('LinuxDevice on arm64 hosts is arm64', () async {
    final deviceArm64Host = LinuxDevice(
      analytics: const NoOpAnalytics(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      toolContext: FakeToolContext(
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.linux_arm64),
        processManager: FakeProcessManager.any(),
      ),
    );
    expect(await deviceArm64Host.targetPlatform, TargetPlatform.linux_arm64);
  });

  test('LinuxDevice: no devices listed if platform unsupported', () async {
    expect(
      await LinuxDevices(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          platform: windows,
          processManager: FakeProcessManager.any(),
        ),
      ).devices(),
      <Device>[],
    );
  });

  test('LinuxDevice: no devices listed if Linux feature flag disabled', () async {
    expect(
      await LinuxDevices(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          platform: linux,
          processManager: FakeProcessManager.any(),
        ),
      ).devices(),
      <Device>[],
    );
  });

  test('LinuxDevice: devices', () async {
    expect(
      await LinuxDevices(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          platform: linux,
          processManager: FakeProcessManager.any(),
        ),
      ).devices(),
      hasLength(2),
    );
  });

  test('LinuxDevice has well known ids "linux" and "linux-next"', () async {
    expect(
      LinuxDevices(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          platform: linux,
          processManager: FakeProcessManager.any(),
        ),
      ).wellKnownIds,
      <String>['linux', 'linux-next'],
    );
  });

  test('LinuxDevice: discoverDevices', () async {
    // Timeout ignored.
    final List<Device> devices = await LinuxDevices(
      analytics: const NoOpAnalytics(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      toolContext: FakeToolContext(
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(),
        platform: linux,
        processManager: FakeProcessManager.any(),
      ),
    ).discoverDevices(timeout: const Duration(seconds: 10));
    expect(devices, hasLength(2));
  });

  test('LinuxDevice.isSupportedForProject is true with editable host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    fileSystem.directory('linux').createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);

    expect(
      LinuxDevice(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          processManager: FakeProcessManager.any(),
        ),
      ).isSupportedForProject(flutterProject),
      true,
    );
  });

  test('LinuxDevice.isSupportedForProject is false with no host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);

    expect(
      LinuxDevice(
        analytics: const NoOpAnalytics(),
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          processManager: FakeProcessManager.any(),
        ),
      ).isSupportedForProject(flutterProject),
      false,
    );
  });

  test('Linux Next device is only supported with a linux_next host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    fileSystem.directory('linux').createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);
    final device = LinuxDevice(
      analytics: const NoOpAnalytics(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(),
        processManager: FakeProcessManager.any(),
      ),
      linuxNext: true,
    );

    expect(device.id, 'linux-next');
    expect(device.isSupportedForProject(flutterProject), false);

    fileSystem.directory('linux_next').createSync();
    expect(device.isSupportedForProject(flutterProject), true);
  });

  test('LinuxDevice.executablePathForDevice uses the correct package executable', () async {
    final mockApp = FakeLinuxApp();
    final device = LinuxDevice(
      analytics: const NoOpAnalytics(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      toolContext: FakeToolContext(
        fs: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        os: FakeOperatingSystemUtils(),
        processManager: FakeProcessManager.any(),
      ),
    );

    expect(device.executablePathForDevice(mockApp, BuildInfo.debug), 'debug/executable');
    expect(device.executablePathForDevice(mockApp, BuildInfo.profile), 'profile/executable');
    expect(device.executablePathForDevice(mockApp, BuildInfo.release), 'release/executable');
  });

  group('LinuxDevice.buildForDevice', () {
    late MemoryFileSystem fileSystem;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
    });

    test('sends timing events to analytics', () async {
      fileSystem.file('pubspec.yaml').createSync();
      writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
      fileSystem.file(fileSystem.path.join('linux', 'CMakeLists.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('set(BINARY_NAME "test_app")');
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'cmake',
            '-G',
            'Ninja',
            '-DCMAKE_BUILD_TYPE=Debug',
            '-DFLUTTER_TARGET_PLATFORM=linux-x64',
            '/linux',
          ],
          workingDirectory: '/build/linux/x64/debug',
        ),
        const FakeCommand(command: <String>['ninja', '-C', '/build/linux/x64/debug', 'install']),
      ]);
      final device = LinuxDevice(
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: FakeToolContext(
          cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: '/flutter'),
          fs: fileSystem,
          logger: BufferLogger.test(),
          os: FakeOperatingSystemUtils(),
          processManager: processManager,
        ),
      );

      await device.buildForDevice(buildInfo: BuildInfo.debug);

      expect(processManager.hasRemainingExpectations, isFalse);
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'cmake-linux',
        ),
        true,
      );
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'linux-ninja',
        ),
        true,
      );
    });
  });
}

FlutterProject setUpFlutterProject(Directory directory) {
  final flutterProjectFactory = FlutterProjectFactory(
    fileSystem: directory.fileSystem,
    logger: BufferLogger.test(),
    config: FakeConfig(),
  );
  return flutterProjectFactory.fromDirectory(directory);
}

class FakeLinuxApp extends Fake implements LinuxApp {
  @override
  String executable(BuildMode buildMode, [String? flavor]) => switch (buildMode) {
    BuildMode.debug => 'debug/executable',
    BuildMode.profile => 'profile/executable',
    BuildMode.release => 'release/executable',
    _ => throw StateError('Invalid mode: $buildMode'),
  };
}

class FakeOperatingSystemUtils extends Fake implements OperatingSystemUtils {
  FakeOperatingSystemUtils({this._hostPlatform = HostPlatform.linux_x64});

  final HostPlatform _hostPlatform;

  @override
  String get name => 'Linux';

  @override
  HostPlatform get hostPlatform => _hostPlatform;
}
