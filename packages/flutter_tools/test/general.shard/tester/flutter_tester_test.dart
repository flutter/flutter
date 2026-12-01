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
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/tester/flutter_tester.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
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
        context: _flutterTesterDeviceContext(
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
    });
  });
}

/// Fake [VisualStudio] for tests that do not exercise Visual Studio detection.
class _FakeVisualStudio extends Fake implements VisualStudio {}

/// Concrete test implementation of [FlutterTesterDeviceContext].
class _TestFlutterTesterDeviceContext({
  @override required final Analytics analytics,
  @override required final Artifacts artifacts,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final VisualStudio visualStudio,
}) implements FlutterTesterDeviceContext;

FlutterTesterDeviceContext _flutterTesterDeviceContext({
  BuildSystem? buildSystem,
  FileSystem? fs,
  ProcessManager? processManager,
}) {
  final FileSystem resolvedFs = fs ?? MemoryFileSystem.test();
  final Logger logger = BufferLogger.test();
  final config = Config.test();
  final ProcessManager resolvedProcessManager = processManager ?? FakeProcessManager.any();
  return _TestFlutterTesterDeviceContext(
    analytics: const NoOpAnalytics(),
    artifacts: Artifacts.test(),
    buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
    buildTargets: const BuildTargetsImpl(),
    cache: Cache.test(processManager: resolvedProcessManager),
    config: config,
    featureFlags: TestFeatureFlags(),
    fs: resolvedFs,
    projectFactory: FlutterProjectFactory(fileSystem: resolvedFs, logger: logger, config: config),
    flutterVersion: FakeFlutterVersion(),
    logger: logger,
    nativeAssetsBuilder: null,
    platform: FakePlatform(),
    processManager: resolvedProcessManager,
    visualStudio: _FakeVisualStudio(),
  );
}

FlutterTesterDevices setUpFlutterTesterDevices() {
  return FlutterTesterDevices(context: _flutterTesterDeviceContext());
}

class FakeApplicationPackage extends Fake implements ApplicationPackage {}
