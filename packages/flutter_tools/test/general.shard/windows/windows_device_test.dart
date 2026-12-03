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
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/windows/application_package.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:flutter_tools/src/windows/windows_device.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';

void main() {
  test('WindowsDevice defaults', () async {
    final WindowsDevice windowsDevice = setUpWindowsDevice();
    final File dummyFile = MemoryFileSystem.test().file('dummy');
    final windowsApp = PrebuiltWindowsApp(executable: 'foo', applicationPackage: dummyFile);

    expect(await windowsDevice.targetPlatform, TargetPlatform.windows_x64);
    expect(windowsDevice.name, 'Windows');
    expect(await windowsDevice.installApp(windowsApp), true);
    expect(await windowsDevice.uninstallApp(windowsApp), true);
    expect(await windowsDevice.isLatestBuildInstalled(windowsApp), true);
    expect(await windowsDevice.isAppInstalled(windowsApp), true);
    expect(windowsDevice.category, Category.desktop);

    expect(windowsDevice.supportsRuntimeMode(BuildMode.debug), true);
    expect(windowsDevice.supportsRuntimeMode(BuildMode.profile), true);
    expect(windowsDevice.supportsRuntimeMode(BuildMode.release), true);
    expect(windowsDevice.supportsRuntimeMode(BuildMode.jitRelease), false);
  });

  test('WindowsDevices does not list devices if the workflow is unsupported', () async {
    expect(
      await WindowsDevices(
        context: _TestWindowsDevicesContext(
          featureFlags: TestFeatureFlags(),
          windowsWorkflow: WindowsWorkflow(
            featureFlags: TestFeatureFlags(),
            platform: FakePlatform(operatingSystem: 'windows'),
          ),
        ),
      ).devices(),
      <Device>[],
    );
  });

  test('WindowsDevices lists a devices if the workflow is supported', () async {
    expect(
      await WindowsDevices(
        context: _TestWindowsDevicesContext(
          featureFlags: TestFeatureFlags(isWindowsEnabled: true),
          windowsWorkflow: WindowsWorkflow(
            featureFlags: TestFeatureFlags(isWindowsEnabled: true),
            platform: FakePlatform(operatingSystem: 'windows'),
          ),
        ),
      ).devices(),
      hasLength(1),
    );
  });

  test('isSupportedForProject is true with editable host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final WindowsDevice windowsDevice = setUpWindowsDevice(fileSystem: fileSystem);
    fileSystem.file('pubspec.yaml').createSync();
    fileSystem.directory('windows').createSync();
    fileSystem.file(fileSystem.path.join('windows', 'CMakeLists.txt')).createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);

    expect(windowsDevice.isSupportedForProject(flutterProject), true);
  });

  test('isSupportedForProject is false with no host app', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final WindowsDevice windowsDevice = setUpWindowsDevice(fileSystem: fileSystem);
    fileSystem.file('pubspec.yaml').createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);

    expect(windowsDevice.isSupportedForProject(flutterProject), false);
  });

  test('isSupportedForProject is false with no build file', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final WindowsDevice windowsDevice = setUpWindowsDevice(fileSystem: fileSystem);
    fileSystem.file('pubspec.yaml').createSync();
    fileSystem.directory('windows').createSync();
    final FlutterProject flutterProject = setUpFlutterProject(fileSystem.currentDirectory);

    expect(windowsDevice.isSupportedForProject(flutterProject), false);
  });

  test('executablePathForDevice uses the correct package executable', () async {
    final WindowsDevice windowsDevice = setUpWindowsDevice();
    final fakeApp = FakeWindowsApp();

    expect(windowsDevice.executablePathForDevice(fakeApp, BuildInfo.debug), 'debug/executable');
    expect(windowsDevice.executablePathForDevice(fakeApp, BuildInfo.profile), 'profile/executable');
    expect(windowsDevice.executablePathForDevice(fakeApp, BuildInfo.release), 'release/executable');
  });

  group('WindowsDevice.buildForDevice', () {
    late MemoryFileSystem fileSystem;

    setUp(() {
      fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
    });

    test('sends timing events to analytics', () async {
      fileSystem.file('pubspec.yaml').createSync();
      writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
      fileSystem
          .file(fileSystem.path.join('windows', 'CMakeLists.txt'))
          .createSync(recursive: true);
      const vsPath = r'C:\Program Files (x86)\Microsoft Visual Studio\2019\Community';
      const cmakePath =
          '$vsPath'
          r'\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe';
      const vswherePath = r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final processManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: const <String>[
            vswherePath,
            '-format',
            'json',
            '-products',
            '*',
            '-utf8',
            '-latest',
            '-version',
            '16',
            '-requires',
            'Microsoft.VisualStudio.Workload.NativeDesktop',
            'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
            'Microsoft.VisualStudio.Component.VC.CMake.Project',
          ],
          stdout:
              '[{"installationPath": ${jsonEncode(vsPath)}, "installationVersion": "16.11.0.0", "displayName": "Visual Studio Community 2019", "catalog": {"productDisplayVersion": "16.11.0"}}]',
        ),
        const FakeCommand(
          command: <String>[
            cmakePath,
            '-S',
            r'C:\windows',
            '-B',
            r'C:\build\windows\x64',
            '-G',
            'Visual Studio 16 2019',
            '-A',
            'x64',
            '-DFLUTTER_TARGET_PLATFORM=windows-x64',
          ],
        ),
        const FakeCommand(
          command: <String>[
            cmakePath,
            '--build',
            r'C:\build\windows\x64',
            '--config',
            'Debug',
            '--target',
            'INSTALL',
          ],
        ),
      ]);
      final device = WindowsDevice(
        context: _TestWindowsDevicesContext(
          analytics: fakeAnalytics,
          cache: Cache.test(processManager: FakeProcessManager.any(), flutterRoot: r'C:\flutter'),
          fs: fileSystem,
          platform: FakePlatform(
            operatingSystem: 'windows',
            environment: <String, String>{
              'PROGRAMFILES(X86)': r'C:\Program Files (x86)\',
              'FLUTTER_ROOT': r'C:\flutter',
            },
          ),
          processManager: processManager,
        ),
      );

      await device.buildForDevice(buildInfo: BuildInfo.debug);

      expect(processManager.hasRemainingExpectations, isFalse);
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'windows-cmake-generation',
        ),
        true,
      );
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'windows-cmake-build',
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

WindowsDevice setUpWindowsDevice({
  FileSystem? fileSystem,
  Logger? logger,
  ProcessManager? processManager,
}) {
  return WindowsDevice(
    context: _TestWindowsDevicesContext(
      fs: fileSystem,
      logger: logger,
      processManager: processManager,
    ),
  );
}

class _TestWindowsDevicesContext implements WindowsDevicesContext {
  _TestWindowsDevicesContext({
    this.analytics = const NoOpAnalytics(),
    this._cache,
    FeatureFlags? featureFlags,
    FileSystem? fs,
    Logger? logger,
    Platform? platform,
    ProcessManager? processManager,
    WindowsWorkflow? windowsWorkflow,
  }) : featureFlags = featureFlags ?? TestFeatureFlags(isWindowsEnabled: true),
       fs = fs ?? MemoryFileSystem.test(),
       logger = logger ?? BufferLogger.test(),
       platform = platform ?? FakePlatform(operatingSystem: 'windows'),
       processManager = processManager ?? FakeProcessManager.any(),
       windowsWorkflow =
           windowsWorkflow ??
           WindowsWorkflow(
             featureFlags: featureFlags ?? TestFeatureFlags(isWindowsEnabled: true),
             platform: platform ?? FakePlatform(operatingSystem: 'windows'),
           );

  final Cache? _cache;

  @override
  final Analytics analytics;

  @override
  Artifacts get artifacts => Artifacts.test();

  @override
  BotDetector get botDetector => const FakeBotDetector(false);

  @override
  late final Cache cache = _cache ?? Cache.test(processManager: processManager);

  @override
  final Config config = FakeConfig();

  @override
  final FeatureFlags featureFlags;

  @override
  late final FileSystemUtils fileSystemUtils = FileSystemUtils(fileSystem: fs, platform: platform);

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final OperatingSystemUtils os = FakeOperatingSystemUtils();

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  @override
  late final ProcessUtils processUtils = ProcessUtils(
    processManager: processManager,
    logger: logger,
  );

  @override
  FlutterProjectFactory get projectFactory =>
      FlutterProjectFactory(fileSystem: fs, logger: logger, config: config);

  @override
  VisualStudio get visualStudio => VisualStudio(
    toolContext: FakeToolContext(
      cache: cache,
      fs: fs,
      logger: logger,
      os: os,
      platform: platform,
      processManager: processManager,
    ),
  );

  @override
  final WindowsWorkflow windowsWorkflow;
}

class FakeWindowsApp extends Fake implements WindowsApp {
  @override
  String executable(BuildMode buildMode, TargetPlatform targetPlatform, [String? flavor]) =>
      '${buildMode.cliName}/executable';
}
