// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/tester/flutter_tester.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';

void main() {
  late MemoryFileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
  });

  test('FlutterTesterApp can be created from the current directory', () async {
    const projectPath = '/home/my/projects/my_project';
    await fileSystem.directory(projectPath).create(recursive: true);
    fileSystem.currentDirectory = projectPath;

    final app = FlutterTesterApp.fromCurrentDirectory(fileSystem);

    expect(app.name, 'my_project');
  });

  group('FlutterTesterDevices', () {
    tearDown(() {
      FlutterTesterDevices.showFlutterTesterDevice = false;
    });

    test('no device', () async {
      final FlutterTesterDevices discoverer = setUpFlutterTesterDevices();

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('has device', () async {
      FlutterTesterDevices.showFlutterTesterDevice = true;
      final FlutterTesterDevices discoverer = setUpFlutterTesterDevices();

      final List<Device> devices = await discoverer.devices();
      expect(devices, hasLength(1));

      final Device device = devices.single;
      expect(device, isA<FlutterTesterDevice>());
      expect(device.id, 'flutter-tester');
    });

    test('discoverDevices', () async {
      FlutterTesterDevices.showFlutterTesterDevice = true;
      final FlutterTesterDevices discoverer = setUpFlutterTesterDevices();

      // Timeout ignored.
      final List<Device> devices = await discoverer.discoverDevices(
        timeout: const Duration(seconds: 10),
      );
      expect(devices, hasLength(1));
    });
  });

  group('startApp', () {
    late FlutterTesterDevice device;
    late List<String> logLines;
    String? mainPath;

    late FakeProcessManager fakeProcessManager;
    late TestBuildSystem buildSystem;

    setUp(() {
      buildSystem = TestBuildSystem.all(BuildResult(success: true));
      fakeProcessManager = FakeProcessManager.empty();
      device = FlutterTesterDevice(
        'flutter-tester',
        context: _TestFlutterTesterDeviceContext(
          buildSystem: buildSystem,
          fs: fileSystem,
          processManager: fakeProcessManager,
        ),
      );
      logLines = <String>[];
      device.getLogReader().logLines.listen(logLines.add);
    });

    test('default settings', () async {
      expect(device.id, 'flutter-tester');
      expect(await device.isLocalEmulator, isFalse);
      expect(device.name, 'Flutter test device');
      expect(device.portForwarder, isNot(isNull));
      expect(await device.targetPlatform, TargetPlatform.tester);

      expect(await device.installApp(FakeApplicationPackage()), isTrue);
      expect(await device.isAppInstalled(FakeApplicationPackage()), isFalse);
      expect(await device.isLatestBuildInstalled(FakeApplicationPackage()), isFalse);
      expect(await device.uninstallApp(FakeApplicationPackage()), isTrue);

      expect(await device.isSupported(), isTrue);
    });

    test('does not accept profile, release, or jit-release builds', () async {
      final LaunchResult releaseResult = await device.startApp(
        FakeApplicationPackage(),
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );
      final LaunchResult profileResult = await device.startApp(
        FakeApplicationPackage(),
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.profile),
      );
      final LaunchResult jitReleaseResult = await device.startApp(
        FakeApplicationPackage(),
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.jitRelease),
      );

      expect(releaseResult.started, isFalse);
      expect(profileResult.started, isFalse);
      expect(jitReleaseResult.started, isFalse);
    });

    test('performs a build and starts in debug mode', () async {
      final app = FlutterTesterApp.fromCurrentDirectory(fileSystem);
      final Uri vmServiceUri = Uri.parse('http://127.0.0.1:6666/');
      final completer = Completer<void>();
      fakeProcessManager.addCommand(
        FakeCommand(
          command: const <String>[
            'Artifact.flutterTester',
            '--run-forever',
            '--non-interactive',
            '--enable-dart-profiling',
            '--packages=.dart_tool/package_config.json',
            '--flutter-assets-dir=/.tmp_rand0/flutter_tester.rand0',
            '/.tmp_rand0/flutter_tester.rand0/flutter-tester-app.dill',
          ],
          completer: completer,
          stdout:
              '''
The Dart VM service is listening on $vmServiceUri
Hello!
''',
        ),
      );

      final LaunchResult result = await device.startApp(
        app,
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.enabled(
          const BuildInfo(
            BuildMode.debug,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
      );
      expect(result.started, isTrue);
      expect(result.vmServiceUri, vmServiceUri);
      expect(logLines.last, 'Hello!');
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('performs a build and starts in debug mode with track-widget-creation', () async {
      final app = FlutterTesterApp.fromCurrentDirectory(fileSystem);
      final Uri vmServiceUri = Uri.parse('http://127.0.0.1:6666/');
      final completer = Completer<void>();
      fakeProcessManager.addCommand(
        FakeCommand(
          command: const <String>[
            'Artifact.flutterTester',
            '--run-forever',
            '--non-interactive',
            '--enable-dart-profiling',
            '--packages=.dart_tool/package_config.json',
            '--flutter-assets-dir=/.tmp_rand0/flutter_tester.rand0',
            '/.tmp_rand0/flutter_tester.rand0/flutter-tester-app.dill.track.dill',
          ],
          completer: completer,
          stdout:
              '''
The Dart VM service is listening on $vmServiceUri
Hello!
''',
        ),
      );

      final LaunchResult result = await device.startApp(
        app,
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

        expect(result.started, isTrue);
        expect(result.vmServiceUri, vmServiceUri);
        expect(logLines.last, 'Hello!');
        expect(fakeProcessManager, hasNoRemainingExpectations);
      },
      overrides: startOverrides,
    );

    testUsingContext("names a local engine's icudtl.dat to flutter_tester", () async {
      final artifacts = Artifacts.testLocalEngine(
        localEngine: 'out/android_debug_unopt',
        localEngineHost: 'out/host_debug_unopt',
        fileSystem: fileSystem,
      );
      device = FlutterTesterDevice(
        'flutter-tester',
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(
          artifacts: artifacts,
          cache: Cache.test(processManager: fakeProcessManager),
          config: Config.test(),
          flutterVersion: FakeFlutterVersion(),
          fs: fileSystem,
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: fakeProcessManager,
        ),
        analytics: const NoOpAnalytics(),
        buildSystem: buildSystem,
        buildTargets: const BuildTargetsImpl(),
      );
      final app = FlutterTesterApp.fromCurrentDirectory(fileSystem);
      final completer = Completer<void>();
      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            artifacts.getArtifactPath(Artifact.flutterTester),
            '--run-forever',
            '--non-interactive',
            // A Bazel build directory keeps the file away from flutter_tester.
            '--icu-data-file-path=${artifacts.getArtifactPath(Artifact.icuData)}',
            '--enable-dart-profiling',
            '--packages=.dart_tool/package_config.json',
            '--flutter-assets-dir=/.tmp_rand0/flutter_tester.rand0',
            '/.tmp_rand0/flutter_tester.rand0/flutter-tester-app.dill',
          ],
          completer: completer,
          stdout: 'The Dart VM service is listening on http://127.0.0.1:6666/\n',
        ),
      );

      final LaunchResult result = await device.startApp(
        app,
        mainPath: mainPath,
        debuggingOptions: DebuggingOptions.enabled(
          const BuildInfo(
            BuildMode.debug,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
      );
      expect(result.started, isTrue);
      expect(fakeProcessManager, hasNoRemainingExpectations);
    }, overrides: <Type, Generator>{...startOverrides, Artifacts: () => Artifacts.test()});
  });
}

FlutterTesterDevices setUpFlutterTesterDevices() {
  return FlutterTesterDevices(
    context: _TestFlutterTesterDeviceContext(
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      fs: MemoryFileSystem.test(),
      processManager: FakeProcessManager.any(),
    ),
  );
}

class _TestFlutterTesterDeviceContext implements FlutterTesterDeviceContext {
  _TestFlutterTesterDeviceContext({
    required this.buildSystem,
    required this.fs,
    required this.processManager,
  });

  @override
  Analytics get analytics => const NoOpAnalytics();

  @override
  final Artifacts artifacts = Artifacts.test();

  @override
  final BuildSystem buildSystem;

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  final Config config = Config.test();

  @override
  final FeatureFlags featureFlags = TestFeatureFlags();

  @override
  final FlutterVersion flutterVersion = FakeFlutterVersion();

  @override
  final FileSystem fs;

  @override
  final Logger logger = BufferLogger.test();

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => null;

  @override
  final Platform platform = FakePlatform();

  @override
  final ProcessManager processManager;

  @override
  late final FlutterProjectFactory projectFactory = FlutterProjectFactory(
    fileSystem: fs,
    logger: logger,
    config: config,
  );

  @override
  late final ToolContext toolContext = FakeToolContext(
    artifacts: artifacts,
    cache: Cache.test(fileSystem: fs, processManager: processManager),
    config: config,
    flutterVersion: flutterVersion,
    fs: fs,
    logger: logger,
    platform: platform,
    processManager: processManager,
  );
}

class FakeApplicationPackage extends Fake implements ApplicationPackage {}
