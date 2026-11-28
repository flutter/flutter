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
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/commands/attach.dart';
import 'package:flutter_tools/src/commands/daemon.dart';
import 'package:flutter_tools/src/commands/drive.dart';
import 'package:flutter_tools/src/commands/run.dart';
import 'package:flutter_tools/src/commands/test.dart';
import 'package:flutter_tools/src/commands/widget_preview.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/devtools_launcher.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/reporting/analytics_provider.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../contexts.dart';
import '../fakes.dart';
import '../throwing_pub.dart';

/// Concrete test implementation of [AttachCommandContext].
class TestAttachCommandContext extends TestDaemonCommandContext implements AttachCommandContext {
  TestAttachCommandContext({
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
    super.androidSdk,
    super.androidWorkflow,
    super.applicationPackageFactory,
    super.assetBundleFactory,
    super.buildSystem,
    super.buildTargets,
    super.deviceManager,
    super.devtoolsLauncher,
    super.featureFlags,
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
    this._analytics,
    this._androidSdk,
    this._androidWorkflow,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._deviceManager,
    this._devtoolsLauncher,
    this._featureFlags,
    this._flutterHookRunner,
    this._java,
    this._shutdownHooks,
    this._visualStudio,
    this._webRunnerFactory,
    this._xcode,
  }) : _daemonBase = base;

  final FlutterCommandContext? _daemonBase;
  final Analytics? _analytics;
  final AndroidSdk? _androidSdk;
  final AndroidWorkflow? _androidWorkflow;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DeviceManager? _deviceManager;
  final DevtoolsLauncher? _devtoolsLauncher;
  final FeatureFlags? _featureFlags;
  final FlutterHookRunner? _flutterHookRunner;
  final Java? _java;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;
  final WebRunnerFactory? _webRunnerFactory;
  final Xcode? _xcode;

  @override
  late final Analytics analytics =
      _analytics ??
      switch (_daemonBase) {
        final AnalyticsProvider provider => provider.analytics,
        _ => const NoOpAnalytics(),
      };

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
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      _defaultTestApplicationPackageFactory(this, base: _daemonBase, androidSdk: androidSdk);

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
  late final DeviceManager deviceManager =
      _deviceManager ??
      switch (_daemonBase) {
        final DeviceManagerProvider provider => provider.deviceManager,
        _ => FakeDeviceManager(),
      };

  @override
  late final DevtoolsLauncher devtoolsLauncher =
      _devtoolsLauncher ??
      switch (_daemonBase) {
        final DevtoolsLauncherProvider provider => provider.devtoolsLauncher,
        _ => FakeDevtoolsLauncher(),
      };

  @override
  late final FeatureFlags featureFlags =
      _featureFlags ??
      switch (_daemonBase) {
        final FeatureFlagsProvider provider => provider.featureFlags,
        _ => TestFeatureFlags(),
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
    this._analytics,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._devtoolsLauncher,
    this._featureFlags,
    this._flutterHookRunner,
    this._shutdownHooks,
    this._visualStudio,
    this._webRunnerFactory,
  }) : _driveBase = base;

  final FlutterCommandContext? _driveBase;
  final Analytics? _analytics;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DevtoolsLauncher? _devtoolsLauncher;
  final FeatureFlags? _featureFlags;
  final FlutterHookRunner? _flutterHookRunner;
  final ShutdownHooks? _shutdownHooks;
  final VisualStudio? _visualStudio;
  final WebRunnerFactory? _webRunnerFactory;

  @override
  late final Analytics analytics =
      _analytics ??
      switch (_driveBase) {
        final AnalyticsProvider provider => provider.analytics,
        _ => const NoOpAnalytics(),
      };

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ?? _defaultTestApplicationPackageFactory(this, base: _driveBase);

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
  late final FeatureFlags featureFlags =
      _featureFlags ??
      switch (_driveBase) {
        final FeatureFlagsProvider provider => provider.featureFlags,
        _ => TestFeatureFlags(),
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
}

/// Concrete test implementation of [RunCommandContext].
class TestRunCommandContext extends TestDaemonCommandContext implements RunCommandContext {
  TestRunCommandContext({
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
    super.androidSdk,
    super.androidWorkflow,
    super.applicationPackageFactory,
    super.assetBundleFactory,
    super.buildSystem,
    super.buildTargets,
    super.deviceManager,
    super.devtoolsLauncher,
    super.featureFlags,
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
    this._analytics,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._botDetector,
    this._featureFlags,
    this._nativeAssetsBuilder,
    this._shutdownHooks,
    this._templateRenderer,
    this._visualStudio,
  }) : _testBase = base;

  final FlutterCommandContext? _testBase;
  final Analytics? _analytics;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BotDetector? _botDetector;
  final FeatureFlags? _featureFlags;
  final TestCompilerNativeAssetsBuilder? _nativeAssetsBuilder;
  final ShutdownHooks? _shutdownHooks;
  final TemplateRenderer? _templateRenderer;
  final VisualStudio? _visualStudio;

  @override
  late final Analytics analytics =
      _analytics ??
      switch (_testBase) {
        final AnalyticsProvider provider => provider.analytics,
        _ => const NoOpAnalytics(),
      };

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ?? _defaultTestApplicationPackageFactory(this, base: _testBase);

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
  late final FeatureFlags featureFlags =
      _featureFlags ??
      switch (_testBase) {
        final FeatureFlagsProvider provider => provider.featureFlags,
        _ => TestFeatureFlags(),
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
  late final TemplateRenderer templateRenderer =
      _templateRenderer ??
      switch (_testBase) {
        final TemplateRendererProvider provider => provider.templateRenderer,
        _ => const MustacheTemplateRenderer(),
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
    this._analytics,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._deviceManager,
    this._featureFlags,
    this._flutterHookRunner,
    this._pub,
    this._shutdownHooks,
    this._templatePathProvider,
    this._visualStudio,
  }) : _previewBase = base;

  final FlutterCommandContext? _previewBase;
  final Analytics? _analytics;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DeviceManager? _deviceManager;
  final FeatureFlags? _featureFlags;
  final FlutterHookRunner? _flutterHookRunner;
  final Pub? _pub;
  final ShutdownHooks? _shutdownHooks;
  final TemplatePathProvider? _templatePathProvider;
  final VisualStudio? _visualStudio;

  @override
  late final Analytics analytics =
      _analytics ??
      switch (_previewBase) {
        final AnalyticsProvider provider => provider.analytics,
        _ => const NoOpAnalytics(),
      };

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ?? _defaultTestApplicationPackageFactory(this, base: _previewBase);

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
  late final DeviceManager deviceManager =
      _deviceManager ??
      switch (_previewBase) {
        final DeviceManagerProvider provider => provider.deviceManager,
        _ => FakeDeviceManager(),
      };

  @override
  late final FeatureFlags featureFlags =
      _featureFlags ??
      switch (_previewBase) {
        final FeatureFlagsProvider provider => provider.featureFlags,
        _ => TestFeatureFlags(),
      };

  @override
  late final FlutterHookRunner? flutterHookRunner =
      _flutterHookRunner ??
      switch (_previewBase) {
        final FlutterHookRunnerProvider provider => provider.flutterHookRunner,
        _ => null,
      };

  @override
  late final Pub pub =
      _pub ??
      switch (_previewBase) {
        final PubProvider provider => provider.pub,
        _ => const ThrowingPub(),
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_previewBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };

  @override
  late final TemplatePathProvider templatePathProvider =
      _templatePathProvider ??
      switch (_previewBase) {
        final TemplatePathProviderProvider provider => provider.templatePathProvider,
        _ => TemplatePathProvider(flutterRoot: cache.flutterRoot),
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
}

ApplicationPackageFactory _defaultTestApplicationPackageFactory(
  TestFlutterCommandContext self, {
  FlutterCommandContext? base,
  AndroidSdk? androidSdk,
}) {
  return switch (base) {
    final ApplicationPackageFactoryProvider provider => provider.applicationPackageFactory,
    final FlutterApplicationPackageFactoryContext appPackageContext =>
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidSdk,
        plistParserBuilder: () => FakePlistParser(),
        templatePathProvider: TemplatePathProvider(flutterRoot: self.cache.flutterRoot),
        context: appPackageContext,
      ),
    _ => FlutterApplicationPackageFactory(
      androidSdkBuilder: () => androidSdk,
      plistParserBuilder: () => FakePlistParser(),
      templatePathProvider: TemplatePathProvider(flutterRoot: self.cache.flutterRoot),
      context: self,
    ),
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
