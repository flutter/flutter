// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/isolated/resident_web_runner.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_device.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fakes.dart';
import '../src/package_config.dart';
import '../src/test_build_system.dart';

void main() {
  late FakeFlutterDevice mockFlutterDevice;
  late FakeWebDevFS mockWebDevFS;
  late MemoryFileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    mockWebDevFS = FakeWebDevFS();
    final mockWebDevice = FakeWebDevice();
    mockFlutterDevice = FakeFlutterDevice(mockWebDevice);
    mockFlutterDevice._devFS = mockWebDevFS;

    fileSystem.file('pubspec.yaml').writeAsStringSync('''
name: my_app
''');

    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
    fileSystem.file(fileSystem.path.join('lib', 'main.dart')).createSync(recursive: true);
    fileSystem.file(fileSystem.path.join('web', 'index.html')).createSync(recursive: true);
  });

  test('Can successfully run and connect without vmservice', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );

    final connectionInfoCompleter = Completer<DebugConnectionInfo>();
    unawaited(residentWebRunner.run(connectionInfoCompleter: connectionInfoCompleter));
    final DebugConnectionInfo debugConnectionInfo = await connectionInfoCompleter.future;

    expect(debugConnectionInfo.wsUri, null);
  });

  test('Can run with enableExpressionEvaluation enabled when generator is null', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.enabled(
        BuildInfo.profile,
        platformOptions: const <PlatformDebuggingOptions>[
          WebDebugConfig(enableExpressionEvaluation: true),
        ],
      ),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );

    final connectionInfoCompleter = Completer<DebugConnectionInfo>();
    unawaited(residentWebRunner.run(connectionInfoCompleter: connectionInfoCompleter));
    final DebugConnectionInfo debugConnectionInfo = await connectionInfoCompleter.future;

    expect(debugConnectionInfo.wsUri, null);
  });

  // Regression test for https://github.com/flutter/flutter/issues/60613
  test('ResidentWebRunner calls appFailedToStart if initial compilation fails', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.all(BuildResult(success: false)),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );

    expect(() => residentWebRunner.run(), throwsToolExit());
    expect(await residentWebRunner.waitForAppToFinish(), 1);
  });

  // Regression test for https://github.com/flutter/flutter/issues/60613
  test('ResidentWebRunner calls appFailedToStart if error is thrown during startup', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.error(Exception('foo')),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );

    expect(() async => residentWebRunner.run(), throwsException);
    expect(await residentWebRunner.waitForAppToFinish(), 1);
  });

  test('Can full restart after attaching', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );
    final connectionInfoCompleter = Completer<DebugConnectionInfo>();
    unawaited(residentWebRunner.run(connectionInfoCompleter: connectionInfoCompleter));
    await connectionInfoCompleter.future;
    final OperationResult result = await residentWebRunner.restart(fullRestart: true);

    expect(result.code, 0);
  });

  test('Fails on compilation errors in hot restart', () async {
    final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    final residentWebRunner = ResidentWebRunner(
      mockFlutterDevice,
      applicationPackageFactory: FlutterApplicationPackageFactory(
        androidSdkBuilder: () => null,
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        toolContext: FakeToolContext(fs: fileSystem),
      ),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fileSystem,
        flutterRoot: getFlutterRoot(),
        logger: BufferLogger.test(),
        platform: FakePlatform(),
      ),
      flutterProject: project,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.list(<BuildResult>[
        BuildResult(success: true),
        BuildResult(success: false),
      ]),
      buildTargets: const BuildTargetsImpl(),
      featureFlags: TestFeatureFlags(),
      toolContext: FakeToolContext(
        fs: fileSystem,
        systemClock: SystemClock.fixed(DateTime(0, 0, 0)),
      ),
      analytics: getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      ),
    );
    final connectionInfoCompleter = Completer<DebugConnectionInfo>();
    unawaited(residentWebRunner.run(connectionInfoCompleter: connectionInfoCompleter));
    await connectionInfoCompleter.future;
    final OperationResult result = await residentWebRunner.restart(fullRestart: true);

    expect(result.code, 1);
    expect(result.message, contains('Failed to recompile application.'));
  });
}

class FakeWebDevFS extends Fake implements WebDevFS {
  @override
  List<Uri> get sources => <Uri>[];

  @override
  Future<Uri> create() async {
    return Uri.base;
  }

  @override
  void markReady() {}
}

class FakeWebDevice extends Fake implements Device {
  @override
  String get name => 'web';

  @override
  String get displayName => name;

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    return true;
  }

  @override
  Future<String> get sdkNameAndVersion async {
    return 'Flutter Tools';
  }

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage? package, {
    String? mainPath,
    String? route,
    DebuggingOptions? debuggingOptions,
    Map<String, dynamic>? platformArgs,
    bool prebuiltApplication = false,
    bool ipv6 = false,
    String? userIdentifier,
  }) async {
    return LaunchResult.succeeded();
  }
}

class FakeFlutterDevice extends WebCapabilityFlutterDevice {
  FakeFlutterDevice(FakeWebDevice super.device)
    : super(
        buildInfo: BuildInfo.release,
        developmentShaderCompiler: const FakeShaderCompiler(),
        generator: null,
        targetPlatform: TargetPlatform.web_javascript,
        toolContext: FakeToolContext(),
      );

  @override
  FakeWebDevice get device => super.device! as FakeWebDevice;

  DevFS? _devFS;

  @override
  DevFS? get devFS => _devFS;

  @override
  set devFS(DevFS? value) {}

  @override
  Future<void> handleHotRestart() async {}
}

class FakeShaderCompiler implements DevelopmentShaderCompiler {
  const FakeShaderCompiler();

  @override
  void configureCompiler(TargetPlatform? platform) {}

  @override
  Future<DevFSContent> recompileShader(DevFSContent inputShader) {
    throw UnimplementedError();
  }

  @override
  bool areDependenciesModified(DevFSContent shaderContent) => false;
}
