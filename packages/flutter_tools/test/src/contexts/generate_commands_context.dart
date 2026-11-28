// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/executable.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/experimental/extension_clean_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/web/web_runner.dart';

import '../fakes.dart';
import '../throwing_pub.dart';
import 'build_command_context.dart';

/// Concrete test implementation of [GenerateCommandsContext] with lazy defaults.
class TestGenerateCommandsContext extends TestBuildCommandContext
    implements GenerateCommandsContext {
  TestGenerateCommandsContext({
    super.base,
    super.artifacts,
    super.cache,
    super.config,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.terminal,
    super.userMessages,
    super.analytics,
    super.androidBuilder,
    super.androidSdk,
    super.botDetector,
    super.buildSystem,
    super.buildTargets,
    super.cocoaPods,
    super.extensionBuildManager,
    super.featureFlags,
    super.plistParser,
    super.templatePathProvider,
    super.templateRenderer,
    super.visualStudio,
    super.xcode,
    super.xcodeProjectInterpreter,
    this.androidStudio,
    this._androidWorkflow,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._customDevicesConfig,
    this._deviceManager,
    this._devtoolsLauncher,
    this._doctor,
    this._emulatorManager,
    this._extensionCleanManager,
    this._extensionManager,
    this.flutterHookRunner,
    this._git,
    this._gradleUtils,
    this.java,
    this.nativeAssetsBuilder,
    this._persistentToolState,
    this._pub,
    this._shutdownHooks,
    this.webRunnerFactory,
  });

  final AndroidWorkflow? _androidWorkflow;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final CustomDevicesConfig? _customDevicesConfig;
  final DeviceManager? _deviceManager;
  final DevtoolsLauncher? _devtoolsLauncher;
  final Doctor? _doctor;
  final EmulatorManager? _emulatorManager;
  final ExtensionCleanManager? _extensionCleanManager;
  final ExtensionManager? _extensionManager;
  final Git? _git;
  final GradleUtils? _gradleUtils;
  final PersistentToolState? _persistentToolState;
  final Pub? _pub;
  final ShutdownHooks? _shutdownHooks;

  @override
  final AndroidStudio? androidStudio;

  @override
  late final AndroidWorkflow androidWorkflow =
      _androidWorkflow ??
      AndroidWorkflow(androidSdkBuilder: () => androidSdk, featureFlags: featureFlags);

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidSdk,
        context: this,
        plistParserBuilder: () => plistParser,
        templatePathProvider: templatePathProvider,
      );

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      AssetBundleFactory.defaultInstance(
        logger: logger,
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        platform: platform,
      );

  @override
  late final CustomDevicesConfig customDevicesConfig =
      _customDevicesConfig ??
      CustomDevicesConfig(cache: cache, fileSystem: fs, logger: logger, platform: platform);

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  late final Doctor doctor = _doctor ?? FakeDoctor();

  @override
  late final EmulatorManager emulatorManager = _emulatorManager ?? FakeEmulatorManager();

  @override
  late final ExtensionCleanManager extensionCleanManager =
      _extensionCleanManager ??
      ExtensionCleanManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  late final Git git = _git ?? Git(currentPlatform: platform, runProcessWith: processUtils);

  @override
  late final GradleUtils gradleUtils = _gradleUtils ?? FakeGradleUtils();

  @override
  final Java? java;

  @override
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder;

  @override
  late final PersistentToolState persistentToolState =
      _persistentToolState ??
      PersistentToolState.test(directory: fs.currentDirectory, logger: logger);

  @override
  late final Pub pub = _pub ?? const ThrowingPub();

  @override
  late final ShutdownHooks shutdownHooks = _shutdownHooks ?? ShutdownHooks();

  @override
  final WebRunnerFactory? webRunnerFactory;
}
