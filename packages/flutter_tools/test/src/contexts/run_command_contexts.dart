// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/commands/attach.dart';
import 'package:flutter_tools/src/commands/daemon.dart';
import 'package:flutter_tools/src/commands/drive.dart';
import 'package:flutter_tools/src/commands/run.dart';
import 'package:flutter_tools/src/commands/test.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:flutter_tools/src/devtools_launcher.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';

import '../contexts.dart';
import '../fakes.dart';

/// Concrete test implementation of [AttachCommandContext].
class TestAttachCommandContext extends TestDaemonCommandContext implements AttachCommandContext {
  TestAttachCommandContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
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
    super.androidSdk,
    super.androidWorkflow,
    super.assetBundleFactory,
    super.buildSystem,
    super.buildTargets,
    super.devtoolsLauncher,
    super.flutterHookRunner,
    super.java,
    super.shutdownHooks,
    super.visualStudio,
    super.webRunnerFactory,
    super.xcode,
  });
}

/// Concrete test implementation of [DaemonCommandContext].
class TestDaemonCommandContext extends TestFlutterCommandContext implements DaemonCommandContext {
  TestDaemonCommandContext({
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
    this._androidSdk,
    this._androidWorkflow,
    ApplicationPackageFactory? applicationPackageFactory,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._devtoolsLauncher,
    this._flutterHookRunner,
    this._iosWorkflow,
    this._java,
    this._shutdownHooks,
    this._visualStudio,
    this._webRunnerFactory,
    this._xcode,
  }) : _daemonBase = base,
       _applicationPackageFactoryOverride = applicationPackageFactory;

  final FlutterCommandContext? _daemonBase;
  final AndroidSdk? _androidSdk;
  final AndroidWorkflow? _androidWorkflow;
  final ApplicationPackageFactory? _applicationPackageFactoryOverride;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DevtoolsLauncher? _devtoolsLauncher;
  final FlutterHookRunner? _flutterHookRunner;
  final IOSWorkflow? _iosWorkflow;
  final Java? _java;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;
  final WebRunnerFactory? _webRunnerFactory;
  final Xcode? _xcode;

  @override
  late final AndroidSdk? androidSdk =
      _androidSdk ??
      switch (_daemonBase) {
        final AndroidSdkProvider provider => provider.androidSdk,
        _ => null,
      };

  @override
  late final AndroidWorkflow androidWorkflow =
      _androidWorkflow ??
      switch (_daemonBase) {
        final AndroidWorkflowProvider provider => provider.androidWorkflow,
        _ => AndroidWorkflow(androidSdkBuilder: () => androidSdk, featureFlags: featureFlags),
      };

  @override
  ApplicationPackageFactory get applicationPackageFactory => _applicationPackageFactoryLazy;

  late final ApplicationPackageFactory _applicationPackageFactoryLazy =
      _applicationPackageFactoryOverride ??
      (androidSdk == null && _daemonBase != null
          ? _daemonBase.applicationPackageFactory
          : FlutterApplicationPackageFactory(context: this));

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      switch (_daemonBase) {
        final AssetBundleFactoryProvider provider => provider.assetBundleFactory,
        _ => AssetBundleFactory.defaultInstance(
          logger: logger,
          fileSystem: fs,
          flutterRoot: cache.flutterRoot,
          platform: platform,
        ),
      };

  @override
  late final BuildSystem buildSystem =
      _buildSystem ??
      switch (_daemonBase) {
        final BuildSystemProvider provider => provider.buildSystem,
        _ => FakeBuildSystem(),
      };

  @override
  late final BuildTargets buildTargets =
      _buildTargets ??
      switch (_daemonBase) {
        final BuildTargetsProvider provider => provider.buildTargets,
        _ => const NoOpBuildTargets(),
      };

  @override
  late final DevtoolsLauncher devtoolsLauncher =
      _devtoolsLauncher ??
      switch (_daemonBase) {
        final DevtoolsLauncherProvider provider => provider.devtoolsLauncher,
        _ => FakeDevtoolsLauncher(),
      };

  @override
  late final FlutterHookRunner? flutterHookRunner =
      _flutterHookRunner ??
      switch (_daemonBase) {
        final FlutterHookRunnerProvider provider => provider.flutterHookRunner,
        _ => null,
      };

  @override
  late final Java? java =
      _java ??
      switch (_daemonBase) {
        final JavaProvider provider => provider.java,
        _ => null,
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_daemonBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };

  @override
  late final VisualStudio visualStudio =
      _visualStudio ??
      switch (_daemonBase) {
        final VisualStudioProvider provider => provider.visualStudio,
        _ => VisualStudio(
          context: _TestVisualStudioContext(
            fs: fs,
            logger: logger,
            os: os,
            platform: platform,
            processUtils: processUtils,
          ),
        ),
      };

  @override
  late final WebRunnerFactory? webRunnerFactory =
      _webRunnerFactory ??
      switch (_daemonBase) {
        final WebRunnerFactoryProvider provider => provider.webRunnerFactory,
        _ => null,
      };

  @override
  late final IOSWorkflow iosWorkflow =
      _iosWorkflow ??
      switch (_daemonBase) {
        final IOSWorkflowProvider provider => provider.iosWorkflow,
        _ => IOSWorkflow(featureFlags: featureFlags, platform: platform, xcode: xcode),
      };

  @override
  late final Xcode xcode =
      _xcode ??
      switch (_daemonBase) {
        final XcodeProvider provider => provider.xcode,
        _ => FakeXcode(),
      };
}

/// Concrete test implementation of [DriveCommandContext].
class TestDriveCommandContext extends TestFlutterCommandContext implements DriveCommandContext {
  TestDriveCommandContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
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
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._devtoolsLauncher,
    this._flutterHookRunner,
    this._shutdownHooks,
    this._visualStudio,
    this._webRunnerFactory,
    this._xcode,
  }) : _driveBase = base;

  final FlutterCommandContext? _driveBase;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DevtoolsLauncher? _devtoolsLauncher;
  final FlutterHookRunner? _flutterHookRunner;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;
  final WebRunnerFactory? _webRunnerFactory;
  final Xcode? _xcode;

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      switch (_driveBase) {
        final AssetBundleFactoryProvider provider => provider.assetBundleFactory,
        _ => AssetBundleFactory.defaultInstance(
          logger: logger,
          fileSystem: fs,
          flutterRoot: cache.flutterRoot,
          platform: platform,
        ),
      };

  @override
  late final BuildSystem buildSystem =
      _buildSystem ??
      switch (_driveBase) {
        final BuildSystemProvider provider => provider.buildSystem,
        _ => FakeBuildSystem(),
      };

  @override
  late final BuildTargets buildTargets =
      _buildTargets ??
      switch (_driveBase) {
        final BuildTargetsProvider provider => provider.buildTargets,
        _ => const NoOpBuildTargets(),
      };

  @override
  late final DevtoolsLauncher devtoolsLauncher =
      _devtoolsLauncher ??
      switch (_driveBase) {
        final DevtoolsLauncherProvider provider => provider.devtoolsLauncher,
        _ => FakeDevtoolsLauncher(),
      };

  @override
  late final FlutterHookRunner? flutterHookRunner =
      _flutterHookRunner ??
      switch (_driveBase) {
        final FlutterHookRunnerProvider provider => provider.flutterHookRunner,
        _ => null,
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_driveBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };

  @override
  late final VisualStudio visualStudio =
      _visualStudio ??
      switch (_driveBase) {
        final VisualStudioProvider provider => provider.visualStudio,
        _ => VisualStudio(
          context: _TestVisualStudioContext(
            fs: fs,
            logger: logger,
            os: os,
            platform: platform,
            processUtils: processUtils,
          ),
        ),
      };

  @override
  late final WebRunnerFactory? webRunnerFactory =
      _webRunnerFactory ??
      switch (_driveBase) {
        final WebRunnerFactoryProvider provider => provider.webRunnerFactory,
        _ => null,
      };

  @override
  late final Xcode xcode =
      _xcode ??
      switch (_driveBase) {
        final XcodeProvider provider => provider.xcode,
        _ => FakeXcode(),
      };
}

/// Concrete test implementation of [RunCommandContext].
class TestRunCommandContext extends TestDaemonCommandContext implements RunCommandContext {
  TestRunCommandContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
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
    super.androidSdk,
    super.androidWorkflow,
    super.assetBundleFactory,
    super.buildSystem,
    super.buildTargets,
    super.devtoolsLauncher,
    super.flutterHookRunner,
    super.java,
    super.shutdownHooks,
    super.visualStudio,
    super.webRunnerFactory,
    super.xcode,
  });
}

/// Concrete test implementation of [TestCommandContext].
class TestTestCommandContext extends TestFlutterCommandContext implements TestCommandContext {
  TestTestCommandContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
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
    this._assetBundleFactory,
    this._botDetector,
    this._nativeAssetsBuilder,
    this._shutdownHooks,
    this._visualStudio,
  }) : _testBase = base;

  final FlutterCommandContext? _testBase;
  final AssetBundleFactory? _assetBundleFactory;
  final BotDetector? _botDetector;
  final TestCompilerNativeAssetsBuilder? _nativeAssetsBuilder;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      switch (_testBase) {
        final AssetBundleFactoryProvider provider => provider.assetBundleFactory,
        _ => AssetBundleFactory.defaultInstance(
          logger: logger,
          fileSystem: fs,
          flutterRoot: cache.flutterRoot,
          platform: platform,
        ),
      };

  @override
  late final BotDetector botDetector =
      _botDetector ??
      switch (_testBase) {
        final BotDetectorProvider provider => provider.botDetector,
        _ => const FakeBotDetector(false),
      };

  @override
  late final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder =
      _nativeAssetsBuilder ??
      switch (_testBase) {
        final NativeAssetsBuilderProvider provider => provider.nativeAssetsBuilder,
        _ => null,
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_testBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };

  @override
  late final VisualStudio visualStudio =
      _visualStudio ??
      switch (_testBase) {
        final VisualStudioProvider provider => provider.visualStudio,
        _ => VisualStudio(
          context: _TestVisualStudioContext(
            fs: fs,
            logger: logger,
            os: os,
            platform: platform,
            processUtils: processUtils,
          ),
        ),
      };
}

/// Concrete test implementation of [WidgetPreviewCommandContext].
class TestWidgetPreviewCommandContext extends TestFlutterCommandContext
    implements WidgetPreviewCommandContext {
  TestWidgetPreviewCommandContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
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
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._flutterHookRunner,
    this._shutdownHooks,
    this._visualStudio,
    this._xcode,
  }) : _previewBase = base;

  final FlutterCommandContext? _previewBase;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final FlutterHookRunner? _flutterHookRunner;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      switch (_previewBase) {
        final AssetBundleFactoryProvider provider => provider.assetBundleFactory,
        _ => AssetBundleFactory.defaultInstance(
          logger: logger,
          fileSystem: fs,
          flutterRoot: cache.flutterRoot,
          platform: platform,
        ),
      };

  @override
  late final BuildSystem buildSystem =
      _buildSystem ??
      switch (_previewBase) {
        final BuildSystemProvider provider => provider.buildSystem,
        _ => FakeBuildSystem(),
      };

  @override
  late final BuildTargets buildTargets =
      _buildTargets ??
      switch (_previewBase) {
        final BuildTargetsProvider provider => provider.buildTargets,
        _ => const NoOpBuildTargets(),
      };

  @override
  late final FlutterHookRunner? flutterHookRunner =
      _flutterHookRunner ??
      switch (_previewBase) {
        final FlutterHookRunnerProvider provider => provider.flutterHookRunner,
        _ => null,
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_previewBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };

  @override
  late final VisualStudio visualStudio =
      _visualStudio ??
      switch (_previewBase) {
        final VisualStudioProvider provider => provider.visualStudio,
        _ => VisualStudio(
          context: _TestVisualStudioContext(
            fs: fs,
            logger: logger,
            os: os,
            platform: platform,
            processUtils: processUtils,
          ),
        ),
      };

  @override
  late final Xcode xcode =
      _xcode ??
      switch (_previewBase) {
        final XcodeProvider provider => provider.xcode,
        _ => FakeXcode(),
      };
}

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;
