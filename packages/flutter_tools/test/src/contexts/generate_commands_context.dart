// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/executable.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/experimental/extension_clean_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/web/web_runner.dart';

import '../fakes.dart';
import 'build_command_context.dart';

/// Concrete test implementation of [GenerateCommandsContext] with lazy defaults.
class TestGenerateCommandsContext extends TestBuildCommandContext
    implements GenerateCommandsContext {
  TestGenerateCommandsContext({
    super.base,
    super.analytics,
    super.artifacts,
    super.cache,
    super.cocoaPods,
    super.config,
    super.deviceManager,
    super.doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.gradleUtils,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.plistParser,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templatePathProvider,
    super.templateRenderer,
    super.terminal,
    super.userMessages,
    super.androidBuilder,
    super.androidSdk,
    super.botDetector,
    super.buildSystem,
    super.buildTargets,
    super.extensionBuildManager,
    super.visualStudio,
    super.xcode,
    super.xcodeProjectInterpreter,
    this.androidStudio,
    this._androidWorkflow,
    ApplicationPackageFactory? applicationPackageFactory,
    this._assetBundleFactory,
    this._customDevicesConfig,
    this._devtoolsLauncher,
    this._emulatorManager,
    this._extensionCleanManager,
    this._extensionManager,
    this.flutterHookRunner,
    this._git,
    this._iosWorkflow,
    this.java,
    this.nativeAssetsBuilder,
    this._persistentToolState,
    this._shutdownHooks,
    this.webRunnerFactory,
  }) : _applicationPackageFactoryOverride = applicationPackageFactory;

  final AndroidWorkflow? _androidWorkflow;
  final ApplicationPackageFactory? _applicationPackageFactoryOverride;
  final AssetBundleFactory? _assetBundleFactory;
  final CustomDevicesConfig? _customDevicesConfig;
  final DevtoolsLauncher? _devtoolsLauncher;
  final EmulatorManager? _emulatorManager;
  final ExtensionCleanManager? _extensionCleanManager;
  final ExtensionManager? _extensionManager;
  final Git? _git;
  final IOSWorkflow? _iosWorkflow;
  final PersistentToolState? _persistentToolState;
  final ShutdownHooks? _shutdownHooks;

  @override
  final AndroidStudio? androidStudio;

  @override
  late final AndroidWorkflow androidWorkflow =
      _androidWorkflow ??
      AndroidWorkflow(androidSdkBuilder: () => androidSdk, featureFlags: featureFlags);

  @override
  ApplicationPackageFactory get applicationPackageFactory => _applicationPackageFactoryLazy;

  late final ApplicationPackageFactory _applicationPackageFactoryLazy =
      _applicationPackageFactoryOverride ?? FlutterApplicationPackageFactory(context: this);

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
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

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
  late final IOSWorkflow iosWorkflow =
      _iosWorkflow ?? IOSWorkflow(featureFlags: featureFlags, platform: platform, xcode: xcode);

  @override
  final Java? java;

  @override
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder;

  @override
  late final PersistentToolState persistentToolState =
      _persistentToolState ??
      PersistentToolState.test(directory: fs.currentDirectory, logger: logger);

  @override
  late final ShutdownHooks shutdownHooks = _shutdownHooks ?? ShutdownHooks();

  @override
  final WebRunnerFactory? webRunnerFactory;
}
