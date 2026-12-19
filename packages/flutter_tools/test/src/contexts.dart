// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/analyze.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/commands/config.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/commands/daemon.dart';
import 'package:flutter_tools/src/commands/devices.dart';
import 'package:flutter_tools/src/commands/install.dart';
import 'package:flutter_tools/src/commands/logs.dart';
import 'package:flutter_tools/src/commands/packages.dart';
import 'package:flutter_tools/src/commands/run.dart';
import 'package:flutter_tools/src/commands/upgrade.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/simulators.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/linux/linux_device.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/cocoapods_validator.dart';
import 'package:flutter_tools/src/macos/macos_device.dart';
import 'package:flutter_tools/src/macos/macos_workflow.dart';
import 'package:flutter_tools/src/macos/xcdevice.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/pre_run_validator.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/reporting/analytics_provider.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:flutter_tools/src/runner/local_engine.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:flutter_tools/src/windows/windows_device.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'android_common.dart';
import 'fake_process_manager.dart';
import 'fakes.dart';
import 'test_build_system.dart';
import 'throwing_pub.dart';

T? _fromProvider<P extends Object, T>(Object source, T Function(P) read) =>
    source is P ? read(source) : null;

AndroidSdkLocator _resolveAndroidSdkLocator(
  AndroidSdkLocator? locator,
  AndroidSdk? androidSdk,
  AndroidContext? androidContext,
) => switch ((locator, androidSdk, androidContext)) {
  (final AndroidSdkLocator locator, _, _) => locator,
  (_, final AndroidSdk sdk, _) => AndroidSdkLocator.fixed(sdk),
  (_, _, final AndroidContext context) => AndroidSdkLocator(() => context.androidSdk),
  _ => const AndroidSdkLocator.fixed(null),
};

AndroidStudioLocator _resolveAndroidStudioLocator(
  AndroidStudioLocator? locator,
  AndroidStudio? androidStudio,
  AndroidContext? androidContext,
) => switch ((locator, androidStudio, androidContext)) {
  (final AndroidStudioLocator locator, _, _) => locator,
  (_, final AndroidStudio studio, _) => AndroidStudioLocator.fixed(studio),
  (_, _, final AndroidContext context) => AndroidStudioLocator(() => context.androidStudio),
  _ => const AndroidStudioLocator.fixed(null),
};

JavaLocator _resolveJavaLocator(JavaLocator? locator, Java? java, AndroidContext? androidContext) =>
    switch ((locator, java, androidContext)) {
      (final JavaLocator locator, _, _) => locator,
      (_, final Java java, _) => JavaLocator.fixed(java),
      (_, _, final AndroidContext context) => JavaLocator(() => context.java),
      _ => const JavaLocator.fixed(null),
    };

/// Strict test base implementing [FlutterCommandContext] with safe hermetic
/// defaults for the 18 base command services (plus temporary legacy context
/// getters during the top-down migration).
///
/// Intentionally does not `extend Fake` so missing providers on subclasses
/// fail at compile time.
class TestFlutterCommandContext
    implements AndroidContextProvider, AppleContextProvider, FlutterCommandContext {
  TestFlutterCommandContext({
    this._analytics,
    this._androidContext,
    this._appleContext,
    this._cache,
    this._config,
    this._featureFlags,
    this._fileSystemUtils,
    this._flutterVersion,
    this._fs,
    this._logger,
    this._os,
    this._outputPreferences,
    this._platform,
    this._preRunValidator,
    this._processInfo,
    this._projectFactory,
    this._signals,
    this._stdio,
    this._systemClock,
    this._toolContext,
    this._userMessages,
  });

  /// Copies the base service instances from [other] while allowing individual
  /// overrides.
  ///
  /// Subclasses should use this constructor so tests share the exact same
  /// base instances (such as [fs], [logger], [cache], and [platform]) with
  /// their command context.
  TestFlutterCommandContext.from(
    Object other, {
    Analytics? analytics,
    AndroidContext? androidContext,
    AppleContext? appleContext,
    Cache? cache,
    Config? config,
    FeatureFlags? featureFlags,
    FileSystemUtils? fileSystemUtils,
    FlutterVersion? flutterVersion,
    FileSystem? fs,
    Logger? logger,
    OperatingSystemUtils? os,
    OutputPreferences? outputPreferences,
    Platform? platform,
    PreRunValidator? preRunValidator,
    ProcessInfo? processInfo,
    FlutterProjectFactory? projectFactory,
    Signals? signals,
    Stdio? stdio,
    SystemClock? systemClock,
    ToolContext? toolContext,
    UserMessages? userMessages,
  }) : _analytics =
           analytics ?? _fromProvider<AnalyticsProvider, Analytics>(other, (p) => p.analytics),
       _androidContext =
           androidContext ??
           (other is TestFlutterCommandContext
               ? other._androidContext
               : _fromProvider<AndroidContextProvider, AndroidContext>(
                   other,
                   (p) => p.androidContext,
                 )),
       _appleContext =
           appleContext ??
           (other is TestFlutterCommandContext
               ? other._appleContext
               : _fromProvider<AppleContextProvider, AppleContext>(other, (p) => p.appleContext)),
       _cache =
           cache ??
           toolContext?.cache ??
           _fromProvider<CacheProvider, Cache>(other, (p) => p.cache),
       _config =
           config ??
           toolContext?.config ??
           _fromProvider<ConfigProvider, Config>(other, (p) => p.config),
       _featureFlags =
           featureFlags ??
           _fromProvider<FeatureFlagsProvider, FeatureFlags>(other, (p) => p.featureFlags),
       _fileSystemUtils =
           fileSystemUtils ??
           toolContext?.fileSystemUtils ??
           (other is TestFlutterCommandContext
               ? other._fileSystemUtils
               : _fromProvider<FileSystemUtilsProvider, FileSystemUtils>(
                   other,
                   (p) => p.fileSystemUtils,
                 )),
       _flutterVersion =
           flutterVersion ??
           toolContext?.flutterVersion ??
           _fromProvider<FlutterVersionProvider, FlutterVersion>(other, (p) => p.flutterVersion),
       _fs =
           fs ??
           toolContext?.fs ??
           _fromProvider<FileSystemProvider, FileSystem>(other, (p) => p.fs),
       _logger =
           logger ??
           toolContext?.logger ??
           _fromProvider<LoggerProvider, Logger>(other, (p) => p.logger),
       _os =
           os ??
           toolContext?.os ??
           _fromProvider<OperatingSystemUtilsProvider, OperatingSystemUtils>(other, (p) => p.os),
       _outputPreferences =
           outputPreferences ??
           toolContext?.outputPreferences ??
           _fromProvider<OutputPreferencesProvider, OutputPreferences>(
             other,
             (p) => p.outputPreferences,
           ),
       _platform =
           platform ??
           toolContext?.platform ??
           _fromProvider<PlatformProvider, Platform>(other, (p) => p.platform),
       _preRunValidator =
           preRunValidator ??
           toolContext?.preRunValidator ??
           _fromProvider<PreRunValidatorProvider, PreRunValidator>(other, (p) => p.preRunValidator),
       _processInfo =
           processInfo ??
           toolContext?.processInfo ??
           _fromProvider<ProcessInfoProvider, ProcessInfo>(other, (p) => p.processInfo),
       _projectFactory =
           projectFactory ??
           toolContext?.projectFactory ??
           _fromProvider<FlutterProjectFactoryProvider, FlutterProjectFactory>(
             other,
             (p) => p.projectFactory,
           ),
       _signals =
           signals ??
           toolContext?.signals ??
           _fromProvider<SignalsProvider, Signals>(other, (p) => p.signals),
       _stdio =
           stdio ??
           toolContext?.stdio ??
           _fromProvider<StdioProvider, Stdio>(other, (p) => p.stdio),
       _systemClock =
           systemClock ??
           toolContext?.systemClock ??
           _fromProvider<SystemClockProvider, SystemClock>(other, (p) => p.systemClock),
       _toolContext =
           toolContext ??
           (other is TestFlutterCommandContext
               ? other._toolContext
               : _fromProvider<ToolContextProvider, ToolContext>(other, (p) => p.toolContext)),
       _userMessages =
           userMessages ??
           toolContext?.userMessages ??
           _fromProvider<UserMessagesProvider, UserMessages>(other, (p) => p.userMessages);

  final Analytics? _analytics;
  final AndroidContext? _androidContext;
  final AppleContext? _appleContext;
  final Cache? _cache;
  final Config? _config;
  final FeatureFlags? _featureFlags;
  final FileSystemUtils? _fileSystemUtils;
  final FlutterVersion? _flutterVersion;
  final FileSystem? _fs;
  final Logger? _logger;
  final OperatingSystemUtils? _os;
  final OutputPreferences? _outputPreferences;
  final Platform? _platform;
  final PreRunValidator? _preRunValidator;
  final ProcessInfo? _processInfo;
  final FlutterProjectFactory? _projectFactory;
  final Signals? _signals;
  final Stdio? _stdio;
  final SystemClock? _systemClock;
  final ToolContext? _toolContext;
  final UserMessages? _userMessages;

  /// Returns a copy of this context with the specified fields replaced.
  TestFlutterCommandContext copyWith({
    Analytics? analytics,
    AndroidContext? androidContext,
    AppleContext? appleContext,
    Cache? cache,
    Config? config,
    FeatureFlags? featureFlags,
    FileSystemUtils? fileSystemUtils,
    FlutterVersion? flutterVersion,
    FileSystem? fs,
    Logger? logger,
    OperatingSystemUtils? os,
    OutputPreferences? outputPreferences,
    Platform? platform,
    PreRunValidator? preRunValidator,
    ProcessInfo? processInfo,
    FlutterProjectFactory? projectFactory,
    Signals? signals,
    Stdio? stdio,
    SystemClock? systemClock,
    ToolContext? toolContext,
    UserMessages? userMessages,
  }) {
    return TestFlutterCommandContext.from(
      this,
      analytics: analytics,
      androidContext: androidContext,
      appleContext: appleContext,
      cache: cache,
      config: config,
      featureFlags: featureFlags,
      fileSystemUtils: fileSystemUtils,
      flutterVersion: flutterVersion,
      fs: fs,
      logger: logger,
      os: os,
      outputPreferences: outputPreferences,
      platform: platform,
      preRunValidator: preRunValidator,
      processInfo: processInfo,
      projectFactory: projectFactory,
      signals: signals,
      stdio: stdio,
      systemClock: systemClock,
      toolContext: toolContext,
      userMessages: userMessages,
    );
  }

  @override
  late final Analytics analytics = _analytics ?? const NoOpAnalytics();

  @override
  late final Cache cache = _cache ?? _toolContext?.cache ?? FakeCache(fileSystem: fs);

  @override
  late final Config config = _config ?? _toolContext?.config ?? FakeConfig();

  @override
  late final FeatureFlags featureFlags = _featureFlags ?? TestFeatureFlags();

  @override
  late final FileSystemUtils fileSystemUtils =
      _fileSystemUtils ??
      _toolContext?.fileSystemUtils ??
      FileSystemUtils(fileSystem: fs, platform: platform);

  @override
  late final FlutterVersion flutterVersion =
      _flutterVersion ?? _toolContext?.flutterVersion ?? FakeFlutterVersion();

  @override
  late final FileSystem fs = _fs ?? _toolContext?.fs ?? MemoryFileSystem.test();

  @override
  late final Logger logger = _logger ?? _toolContext?.logger ?? BufferLogger.test();

  @override
  late final OperatingSystemUtils os = _os ?? _toolContext?.os ?? FakeOperatingSystemUtils();

  @override
  late final OutputPreferences outputPreferences =
      _outputPreferences ?? _toolContext?.outputPreferences ?? OutputPreferences.test();

  @override
  late final Platform platform = _platform ?? _toolContext?.platform ?? FakePlatform();

  @override
  late final PreRunValidator preRunValidator =
      _preRunValidator ?? _toolContext?.preRunValidator ?? const NoOpPreRunValidator();

  @override
  late final ProcessInfo processInfo =
      _processInfo ?? _toolContext?.processInfo ?? ProcessInfo.test(fs);

  @override
  late final FlutterProjectFactory projectFactory =
      _projectFactory ??
      _toolContext?.projectFactory ??
      FlutterProjectFactory(
        config: config,
        featureFlags: featureFlags,
        fileSystem: fs,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );

  @override
  late final Signals signals = _signals ?? _toolContext?.signals ?? FakeSignals();

  @override
  late final Stdio stdio = _stdio ?? _toolContext?.stdio ?? FakeStdio();

  @override
  late final SystemClock systemClock =
      _systemClock ?? _toolContext?.systemClock ?? const SystemClock();

  @override
  late final UserMessages userMessages =
      _userMessages ?? _toolContext?.userMessages ?? UserMessages();

  @override
  late final ToolContext toolContext = _toolContext ?? _createToolContext();

  @override
  late final AndroidContext androidContext = _androidContext ?? _createAndroidContext();

  @override
  late final AppleContext appleContext = _appleContext ?? _createAppleContext();

  ToolContext _createToolContext() {
    final Object self = this;
    return FakeToolContext(
      artifacts: self is ArtifactsProvider ? self.artifacts : null,
      botDetector: self is BotDetectorProvider ? self.botDetector : null,
      cache: cache,
      config: config,
      customDevicesConfig: self is CustomDevicesConfigProvider ? self.customDevicesConfig : null,
      fileSystemUtils: fileSystemUtils,
      flutterVersion: flutterVersion,
      fs: fs,
      git: self is GitProvider ? self.git : null,
      localEngineLocator: self is LocalEngineLocatorProvider ? self.localEngineLocator : null,
      logger: logger,
      nativeAssetsBuilder: self is NativeAssetsBuilderProvider ? self.nativeAssetsBuilder : null,
      os: os,
      outputPreferences: outputPreferences,
      persistentToolState: self is PersistentToolStateProvider ? self.persistentToolState : null,
      platform: platform,
      preRunValidator: preRunValidator,
      processInfo: processInfo,
      processManager: self is ProcessManagerProvider
          ? self.processManager
          : FakeProcessManager.empty(),
      processUtils: self is ProcessUtilsProvider ? self.processUtils : null,
      projectFactory: projectFactory,
      shutdownHooks: self is ShutdownHooksProvider ? self.shutdownHooks : null,
      signals: signals,
      stdio: stdio,
      systemClock: systemClock,
      terminal: self is TerminalProvider ? self.terminal : null,
      userMessages: userMessages,
    );
  }

  AndroidContext _createAndroidContext() {
    final Object self = this;
    return AndroidContext(
      androidSdkBuilder: () =>
          self is AndroidSdkLocatorProvider ? self.androidSdkLocator.androidSdk : null,
      androidStudioBuilder: () =>
          self is AndroidStudioLocatorProvider ? self.androidStudioLocator.androidStudio : null,
      gradleUtilsBuilder: () => self is GradleUtilsProvider ? self.gradleUtils : FakeGradleUtils(),
      javaBuilder: () => self is JavaLocatorProvider ? self.javaLocator.java : null,
    );
  }

  AppleContext _createAppleContext() {
    final Object self = this;
    return AppleContext(
      cocoaPodsBuilder: () => self is CocoaPodsProvider ? self.cocoaPods : FakeCocoaPods(),
      cocoapodsValidatorBuilder: () =>
          self is CocoaPodsValidatorProvider ? self.cocoapodsValidator : FakeCocoaPodsValidator(),
      iosSimulatorUtilsBuilder: () =>
          self is IOSSimulatorUtilsProvider ? self.iosSimulatorUtils : FakeIOSSimulatorUtils(),
      iosWorkflowBuilder: () => self is IOSWorkflowProvider ? self.iosWorkflow : FakeIOSWorkflow(),
      plistParserBuilder: () => self is PlistParserProvider ? self.plistParser : FakePlistParser(),
      xcdeviceBuilder: () => self is XCDeviceProvider ? self.xcdevice : FakeXCDevice(),
      xcodeBuilder: () => self is XcodeProvider ? self.xcode : FakeXcode(),
      xcodeProjectInterpreterBuilder: () => self is XcodeProjectInterpreterProvider
          ? self.xcodeProjectInterpreter
          : FakeXcodeProjectInterpreter(),
    );
  }
}

/// Shared test base for commands using [PubAndToolingCommandMixin].
class TestPubAndToolingCommandContext extends TestFlutterCommandContext
    implements PubAndToolingCommandContext {
  TestPubAndToolingCommandContext({
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    this._cocoaPods,
    super.config,
    this._extensionBuildManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    this._gradleUtils,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    this._plistParser,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    this._pub,
    super.signals,
    super.stdio,
    super.systemClock,
    this._templateLocator,
    this._templateRenderer,
    super.toolContext,
    super.userMessages,
  });

  TestPubAndToolingCommandContext.from(
    super.other, {
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    CocoaPods? cocoaPods,
    super.config,
    ExtensionBuildManager? extensionBuildManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    GradleUtils? gradleUtils,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    PlistParser? plistParser,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    Pub? pub,
    super.signals,
    super.stdio,
    super.systemClock,
    TemplateLocator? templateLocator,
    TemplateRenderer? templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : _cocoaPods =
           cocoaPods ??
           appleContext?.cocoaPods ??
           _fromProvider<CocoaPodsProvider, CocoaPods>(other, (p) => p.cocoaPods),
       _extensionBuildManager =
           extensionBuildManager ??
           _fromProvider<ExtensionBuildManagerProvider, ExtensionBuildManager>(
             other,
             (p) => p.extensionBuildManager,
           ),
       _gradleUtils =
           gradleUtils ??
           androidContext?.gradleUtils ??
           _fromProvider<GradleUtilsProvider, GradleUtils>(other, (p) => p.gradleUtils),
       _plistParser =
           plistParser ??
           appleContext?.plistParser ??
           _fromProvider<PlistParserProvider, PlistParser>(other, (p) => p.plistParser),
       _pub = pub ?? _fromProvider<PubProvider, Pub>(other, (p) => p.pub),
       _templateLocator =
           templateLocator ??
           _fromProvider<TemplateLocatorProvider, TemplateLocator>(other, (p) => p.templateLocator),
       _templateRenderer =
           templateRenderer ??
           _fromProvider<TemplateRendererProvider, TemplateRenderer>(
             other,
             (p) => p.templateRenderer,
           ),
       super.from();

  final CocoaPods? _cocoaPods;
  final ExtensionBuildManager? _extensionBuildManager;
  final GradleUtils? _gradleUtils;
  final PlistParser? _plistParser;
  final Pub? _pub;
  final TemplateLocator? _templateLocator;
  final TemplateRenderer? _templateRenderer;

  @override
  late final CocoaPods cocoaPods = _cocoaPods ?? _appleContext?.cocoaPods ?? FakeCocoaPods();

  @override
  late final ExtensionBuildManager extensionBuildManager =
      _extensionBuildManager ??
      ExtensionBuildManager(
        extensionManager: FakeExtensionManager(),
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  late final GradleUtils gradleUtils =
      _gradleUtils ?? _androidContext?.gradleUtils ?? FakeGradleUtils();

  @override
  late final PlistParser plistParser =
      _plistParser ?? _appleContext?.plistParser ?? FakePlistParser();

  @override
  late final Pub pub = _pub ?? const ThrowingPub();

  @override
  late final TemplateLocator templateLocator =
      _templateLocator ?? TemplateLocator(flutterRoot: cache.flutterRoot);

  @override
  late final TemplateRenderer templateRenderer =
      _templateRenderer ?? const MustacheTemplateRenderer();
}

/// Shared test base for commands using [TargetDevicesCommandMixin].
class TestTargetDevicesCommandContext extends TestFlutterCommandContext
    implements TargetDevicesCommandContext {
  TestTargetDevicesCommandContext({
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    this._deviceManager,
    this._doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  TestTargetDevicesCommandContext.from(
    super.other, {
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    DeviceManager? deviceManager,
    Doctor? doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  }) : _deviceManager =
           deviceManager ??
           _fromProvider<DeviceManagerProvider, DeviceManager>(other, (p) => p.deviceManager),
       _doctor = doctor ?? _fromProvider<DoctorProvider, Doctor>(other, (p) => p.doctor),
       super.from();

  final DeviceManager? _deviceManager;
  final Doctor? _doctor;

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final Doctor doctor = _doctor ?? FakeDoctor();
}

/// Shared test base for commands using both [PubAndToolingCommandMixin] and
/// [TargetDevicesCommandMixin] (such as `run`, `drive`, and `test`).
class TestPubAndTargetDevicesCommandContext extends TestPubAndToolingCommandContext
    implements TargetDevicesCommandContext {
  TestPubAndTargetDevicesCommandContext({
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    this._deviceManager,
    this._doctor,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  });

  TestPubAndTargetDevicesCommandContext.from(
    super.other, {
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    DeviceManager? deviceManager,
    Doctor? doctor,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : _deviceManager =
           deviceManager ??
           _fromProvider<DeviceManagerProvider, DeviceManager>(other, (p) => p.deviceManager),
       _doctor = doctor ?? _fromProvider<DoctorProvider, Doctor>(other, (p) => p.doctor),
       super.from();

  final DeviceManager? _deviceManager;
  final Doctor? _doctor;

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final Doctor doctor = _doctor ?? FakeDoctor();
}

/// Test context implementing [FlutterCommandRunnerContext], sharing runner
/// services (such as [deviceManager], [artifacts], [devtoolsLauncher],
/// [extensionManager], [analytics], and [featureFlags]) with a command context
/// when constructed via [TestFlutterCommandRunnerContext.from].
class TestFlutterCommandRunnerContext extends TestFlutterCommandContext
    implements FlutterCommandRunnerContext {
  TestFlutterCommandRunnerContext({
    super.analytics,
    super.androidContext,
    super.appleContext,
    this._artifacts,
    this._botDetector,
    super.cache,
    super.config,
    this._deviceManager,
    this._devtoolsLauncher,
    this._extensionManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    this._localEngineLocator,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    this._shutdownHooks,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  TestFlutterCommandRunnerContext.from(
    super.other, {
    super.analytics,
    super.androidContext,
    super.appleContext,
    Artifacts? artifacts,
    BotDetector? botDetector,
    super.cache,
    super.config,
    DeviceManager? deviceManager,
    DevtoolsLauncher? devtoolsLauncher,
    ExtensionManager? extensionManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    LocalEngineLocator? localEngineLocator,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    ShutdownHooks? shutdownHooks,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  }) : _artifacts =
           artifacts ??
           toolContext?.artifacts ??
           _fromProvider<ArtifactsProvider, Artifacts>(other, (p) => p.artifacts),
       _botDetector =
           botDetector ??
           toolContext?.botDetector ??
           _fromProvider<BotDetectorProvider, BotDetector>(other, (p) => p.botDetector),
       _deviceManager =
           deviceManager ??
           _fromProvider<DeviceManagerProvider, DeviceManager>(other, (p) => p.deviceManager),
       _devtoolsLauncher =
           devtoolsLauncher ??
           _fromProvider<DevtoolsLauncherProvider, DevtoolsLauncher>(
             other,
             (p) => p.devtoolsLauncher,
           ),
       _extensionManager =
           extensionManager ??
           _fromProvider<ExtensionManagerProvider, ExtensionManager>(
             other,
             (p) => p.extensionManager,
           ),
       _localEngineLocator =
           localEngineLocator ??
           toolContext?.localEngineLocator ??
           _fromProvider<LocalEngineLocatorProvider, LocalEngineLocator>(
             other,
             (p) => p.localEngineLocator,
           ),
       _shutdownHooks =
           shutdownHooks ??
           toolContext?.shutdownHooks ??
           _fromProvider<ShutdownHooksProvider, ShutdownHooks>(other, (p) => p.shutdownHooks),
       super.from();

  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final DeviceManager? _deviceManager;
  final DevtoolsLauncher? _devtoolsLauncher;
  final ExtensionManager? _extensionManager;
  final LocalEngineLocator? _localEngineLocator;
  final ShutdownHooks? _shutdownHooks;

  @override
  late final Artifacts artifacts = switch (_artifacts ?? _toolContext?.artifacts) {
    final DeferredArtifacts deferredArtifacts => deferredArtifacts,
    final Artifacts providedArtifacts => DeferredArtifacts(providedArtifacts),
    null => DeferredArtifacts(FakeArtifacts(fileSystem: fs)),
  };

  @override
  late final BotDetector botDetector =
      _botDetector ?? _toolContext?.botDetector ?? const FakeBotDetector(false);

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  late final LocalEngineLocator localEngineLocator =
      _localEngineLocator ??
      _toolContext?.localEngineLocator ??
      LocalEngineLocator(
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
        platform: platform,
        userMessages: userMessages,
      );

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ?? _toolContext?.shutdownHooks ?? ShutdownHooks();
}

/// Shared strict test context for [AnalyzeCommand].
class TestAnalyzeCommandContext extends TestPubAndToolingCommandContext
    implements AnalyzeCommandContext {
  TestAnalyzeCommandContext({
    this._androidBuilder,
    this._artifacts,
    this._botDetector,
    this._processManager,
    this._terminal,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  });

  final AndroidBuilder? _androidBuilder;
  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final ProcessManager? _processManager;
  final AnsiTerminal? _terminal;

  @override
  AndroidBuilder get androidBuilder =>
      _androidBuilder ?? (throw UnimplementedError('androidBuilder'));

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final BotDetector botDetector =
      _botDetector ?? _toolContext?.botDetector ?? const FakeBotDetector(false);

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);
}

/// Shared strict test context for [ConfigCommand].
class TestConfigCommandContext extends TestFlutterCommandContext implements ConfigCommandContext {
  TestConfigCommandContext({
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
    AndroidStudio? androidStudio,
    AndroidStudioLocator? androidStudioLocator,
    this._extensionManager,
    Java? java,
    JavaLocator? javaLocator,
    this._processManager,
    this._processUtils,
    this._terminal,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       assert(
         androidStudio == null || androidStudioLocator == null,
         'Cannot provide both androidStudio and androidStudioLocator.',
       ),
       assert(java == null || javaLocator == null, 'Cannot provide both java and javaLocator.'),
       _androidSdk = androidSdk,
       _androidSdkLocator = androidSdkLocator,
       _androidStudio = androidStudio,
       _androidStudioLocator = androidStudioLocator,
       _java = java,
       _javaLocator = javaLocator;

  final AndroidSdk? _androidSdk;
  final AndroidSdkLocator? _androidSdkLocator;
  final AndroidStudio? _androidStudio;
  final AndroidStudioLocator? _androidStudioLocator;
  final ExtensionManager? _extensionManager;
  final Java? _java;
  final JavaLocator? _javaLocator;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final AnsiTerminal? _terminal;

  @override
  late final AndroidSdkLocator androidSdkLocator = _resolveAndroidSdkLocator(
    _androidSdkLocator,
    _androidSdk,
    _androidContext,
  );

  @override
  late final AndroidStudioLocator androidStudioLocator = _resolveAndroidStudioLocator(
    _androidStudioLocator,
    _androidStudio,
    _androidContext,
  );

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  late final JavaLocator javaLocator = _resolveJavaLocator(_javaLocator, _java, _androidContext);

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final ProcessUtils processUtils =
      _processUtils ??
      _toolContext?.processUtils ??
      ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);
}

/// Shared strict test context for [CreateCommand].
class TestCreateCommandContext extends TestPubAndToolingCommandContext
    implements CreateCommandContext {
  TestCreateCommandContext({
    Java? java,
    JavaLocator? javaLocator,
    this._processManager,
    this._terminal,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : assert(java == null || javaLocator == null, 'Cannot provide both java and javaLocator.'),
       _java = java,
       _javaLocator = javaLocator;

  final Java? _java;
  final JavaLocator? _javaLocator;
  final ProcessManager? _processManager;
  final AnsiTerminal? _terminal;

  @override
  late final JavaLocator javaLocator = _resolveJavaLocator(_javaLocator, _java, _androidContext);

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);
}

/// Shared strict test context for [DevicesCommand].
class TestDevicesCommandContext extends TestTargetDevicesCommandContext
    implements DevicesCommandContext {
  TestDevicesCommandContext({
    this._terminal,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.deviceManager,
    super.doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  final AnsiTerminal? _terminal;

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);
}

/// Shared strict test context for [InstallCommand].
class TestInstallCommandContext extends TestTargetDevicesCommandContext
    implements InstallCommandContext {
  TestInstallCommandContext({
    required this.applicationPackageFactory,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.deviceManager,
    super.doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  @override
  final ApplicationPackageFactory applicationPackageFactory;
}

/// Shared strict test context for [LogsCommand].
class TestLogsCommandContext extends TestTargetDevicesCommandContext implements LogsCommandContext {
  TestLogsCommandContext({
    required this.applicationPackageFactory,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.deviceManager,
    super.doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  @override
  final ApplicationPackageFactory applicationPackageFactory;
}

/// Shared strict test context for [PackagesCommand].
class TestPackagesCommandContext extends TestPubAndToolingCommandContext
    implements PackagesCommandContext {
  TestPackagesCommandContext({
    this._artifacts,
    this._botDetector,
    this._buildSystem,
    this._processManager,
    Pub? pub,
    this._terminal,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : _pubOverride = pub;

  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final BuildSystem? _buildSystem;
  final ProcessManager? _processManager;
  final Pub? _pubOverride;
  final AnsiTerminal? _terminal;

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final BotDetector botDetector =
      _botDetector ?? _toolContext?.botDetector ?? const FakeBotDetector(false);

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  late final Pub _resolvedPub =
      _pubOverride ?? Pub(featureFlags: featureFlags, toolContext: toolContext);

  @override
  Pub get pub => _resolvedPub;

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);
}

/// Shared strict test context for [UpgradeCommand].
class TestUpgradeCommandContext extends TestFlutterCommandContext implements UpgradeCommandContext {
  TestUpgradeCommandContext({
    this._git,
    this._persistentToolState,
    this._processUtils,
    this._pub,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  final Git? _git;
  final PersistentToolState? _persistentToolState;
  final ProcessUtils? _processUtils;
  final Pub? _pub;

  @override
  late final Git git =
      _git ?? _toolContext?.git ?? Git(runProcessWith: processUtils, currentPlatform: platform);

  @override
  late final PersistentToolState persistentToolState =
      _persistentToolState ??
      _toolContext?.persistentToolState ??
      PersistentToolState.test(directory: fs.systemTempDirectory, logger: logger);

  @override
  late final ProcessUtils processUtils =
      _processUtils ??
      _toolContext?.processUtils ??
      ProcessUtils(
        processManager: _toolContext?.processManager ?? FakeProcessManager.empty(),
        logger: logger,
      );

  @override
  late final Pub pub = _pub ?? const ThrowingPub();
}

/// Shared strict test context for [AssembleCommand].
class TestAssembleCommandContext extends TestFlutterCommandContext
    implements AssembleCommandContext {
  TestAssembleCommandContext({
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
    this._artifacts,
    this._buildSystem,
    this.extensionArtifactManager,
    this._extensionBuildManager,
    this._processManager,
    this._visualStudio,
    this._xcode,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       _androidSdk = androidSdk,
       _androidSdkLocator = androidSdkLocator;

  final AndroidSdk? _androidSdk;
  final AndroidSdkLocator? _androidSdkLocator;
  final Artifacts? _artifacts;
  final BuildSystem? _buildSystem;
  final ExtensionBuildManager? _extensionBuildManager;
  final ProcessManager? _processManager;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;

  @override
  late final AndroidSdkLocator androidSdkLocator = _resolveAndroidSdkLocator(
    _androidSdkLocator,
    _androidSdk,
    _androidContext,
  );

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  final ExtensionArtifactManager? extensionArtifactManager;

  @override
  late final ExtensionBuildManager extensionBuildManager =
      _extensionBuildManager ??
      ExtensionBuildManager(
        extensionManager: FakeExtensionManager(),
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final VisualStudio visualStudio = _visualStudio ?? VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? _appleContext?.xcode ?? FakeXcode();
}

/// Shared strict test context for [BuildCommand] and all of its subcommands.
class TestBuildCommandContext extends TestPubAndToolingCommandContext
    implements BuildCommandContext {
  TestBuildCommandContext({
    this._androidBuilder,
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
    this._applicationPackageFactory,
    this._artifacts,
    this._botDetector,
    this._buildSystem,
    this._buildTargets,
    this.extensionArtifactManager,
    this._processManager,
    this._processUtils,
    this._terminal,
    this._visualStudio,
    this._xcode,
    this._xcodeProjectInterpreter,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       _androidSdk = androidSdk,
       _androidSdkLocator = androidSdkLocator;

  final AndroidBuilder? _androidBuilder;
  final AndroidSdk? _androidSdk;
  final AndroidSdkLocator? _androidSdkLocator;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final AnsiTerminal? _terminal;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;
  final XcodeProjectInterpreter? _xcodeProjectInterpreter;

  @override
  late final AndroidBuilder androidBuilder = _androidBuilder ?? FakeAndroidBuilder();

  @override
  late final AndroidSdkLocator androidSdkLocator = _resolveAndroidSdkLocator(
    _androidSdkLocator,
    _androidSdk,
    _androidContext,
  );

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidContext.androidSdk,
        plistParserBuilder: () => plistParser,
        templateLocator: templateLocator,
        toolContext: toolContext,
      );

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final BotDetector botDetector =
      _botDetector ?? _toolContext?.botDetector ?? const FakeBotDetector(false);

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  late final BuildTargets buildTargets = _buildTargets ?? const BuildTargetsImpl();

  @override
  final ExtensionArtifactManager? extensionArtifactManager;

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final ProcessUtils processUtils =
      _processUtils ??
      _toolContext?.processUtils ??
      ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);

  @override
  late final VisualStudio visualStudio = _visualStudio ?? VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? _appleContext?.xcode ?? FakeXcode();

  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter =
      _xcodeProjectInterpreter ??
      _appleContext?.xcodeProjectInterpreter ??
      FakeXcodeProjectInterpreter();
}

/// Shared strict test context for [Daemon] and [AppDaemonContext] consumers.
class TestAppDaemonContext extends TestFlutterCommandContext implements AppDaemonContext {
  TestAppDaemonContext({
    this._applicationPackageFactory,
    this._artifacts,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._devtoolsLauncher,
    this.flutterHookRunner,
    this._processManager,
    this._shutdownHooks,
    this._terminal,
    this._visualStudio,
    this._xcode,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.config,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.toolContext,
    super.userMessages,
  });

  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DevtoolsLauncher? _devtoolsLauncher;
  final ProcessManager? _processManager;
  final ShutdownHooks? _shutdownHooks;
  final AnsiTerminal? _terminal;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidContext.androidSdk,
        plistParserBuilder: () => appleContext.plistParser,
        templateLocator: TemplateLocator(flutterRoot: cache.flutterRoot),
        toolContext: toolContext,
      );

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
        platform: platform,
      );

  @override
  late final BuildSystem buildSystem =
      _buildSystem ?? TestBuildSystem.all(BuildResult(success: true));

  @override
  late final BuildTargets buildTargets = _buildTargets ?? const BuildTargetsImpl();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ?? _toolContext?.shutdownHooks ?? ShutdownHooks();

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);

  @override
  late final VisualStudio visualStudio = _visualStudio ?? VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? _appleContext?.xcode ?? FakeXcode();
}

/// Shared strict test context for [RunCommand] and [RunCommandBase] consumers.
class TestRunCommandContext extends TestPubAndTargetDevicesCommandContext
    implements RunCommandContext {
  TestRunCommandContext({
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
    this._androidWorkflow,
    this._applicationPackageFactory,
    this._artifacts,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._devtoolsLauncher,
    this._emulatorManager,
    this.flutterHookRunner,
    this._iosWorkflow,
    Java? java,
    JavaLocator? javaLocator,
    this._processManager,
    this._shutdownHooks,
    this._terminal,
    this._visualStudio,
    this._xcode,
    super.analytics,
    super.androidContext,
    super.appleContext,
    super.cache,
    super.cocoaPods,
    super.config,
    super.deviceManager,
    super.doctor,
    super.extensionBuildManager,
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
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templateLocator,
    super.templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       assert(java == null || javaLocator == null, 'Cannot provide both java and javaLocator.'),
       _androidSdk = androidSdk,
       _androidSdkLocator = androidSdkLocator,
       _java = java,
       _javaLocator = javaLocator;

  final AndroidSdk? _androidSdk;
  final AndroidSdkLocator? _androidSdkLocator;
  final AndroidWorkflow? _androidWorkflow;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final DevtoolsLauncher? _devtoolsLauncher;
  final EmulatorManager? _emulatorManager;
  final IOSWorkflow? _iosWorkflow;
  final Java? _java;
  final JavaLocator? _javaLocator;
  final ProcessManager? _processManager;
  final ShutdownHooks? _shutdownHooks;
  final AnsiTerminal? _terminal;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;

  @override
  late final AndroidSdkLocator androidSdkLocator = _resolveAndroidSdkLocator(
    _androidSdkLocator,
    _androidSdk,
    _androidContext,
  );

  @override
  late final AndroidWorkflow androidWorkflow =
      _androidWorkflow ??
      AndroidWorkflow(
        androidSdkBuilder: () => androidSdkLocator.androidSdk,
        featureFlags: featureFlags,
      );

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidSdkLocator.androidSdk,
        plistParserBuilder: () => plistParser,
        templateLocator: templateLocator,
        toolContext: toolContext,
      );

  @override
  late final Artifacts artifacts = _artifacts ?? _toolContext?.artifacts ?? Artifacts.test();

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ??
      AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
        platform: platform,
      );

  @override
  late final BuildSystem buildSystem =
      _buildSystem ?? TestBuildSystem.all(BuildResult(success: true));

  @override
  late final BuildTargets buildTargets = _buildTargets ?? const BuildTargetsImpl();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  late final EmulatorManager emulatorManager = _emulatorManager ?? FakeEmulatorManager();

  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  late final IOSWorkflow iosWorkflow =
      _iosWorkflow ?? _appleContext?.iosWorkflow ?? FakeIOSWorkflow();

  @override
  late final JavaLocator javaLocator = _resolveJavaLocator(_javaLocator, _java, _androidContext);

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ?? _toolContext?.shutdownHooks ?? ShutdownHooks();

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _toolContext?.terminal ?? AnsiTerminal(platform: platform, stdio: stdio);

  @override
  late final VisualStudio visualStudio = _visualStudio ?? VisualStudio(toolContext: toolContext);

  @override
  late final Xcode xcode = _xcode ?? _appleContext?.xcode ?? FakeXcode();
}

/// Shared strict test context for [WebDriverService].
class TestWebDriverServiceContext extends TestAppDaemonContext implements WebDriverServiceContext {
  TestWebDriverServiceContext({super.toolContext})
    : super(
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        featureFlags: TestFeatureFlags(isWebEnabled: true),
      );

  @override
  late final ProcessUtils processUtils =
      _toolContext?.processUtils ?? ProcessUtils(processManager: processManager, logger: logger);
}

/// Shared strict test context for [FlutterDriverService].
class TestFlutterDriverServiceContext implements FlutterDriverServiceContext {
  TestFlutterDriverServiceContext({
    required this.applicationPackageFactory,
    required this.devtoolsLauncher,
    required this._toolContext,
  });

  final ToolContext _toolContext;

  @override
  final ApplicationPackageFactory applicationPackageFactory;

  @override
  Artifacts get artifacts => _toolContext.artifacts;

  @override
  final DevtoolsLauncher devtoolsLauncher;

  @override
  FlutterVersion get flutterVersion => _toolContext.flutterVersion;

  @override
  FileSystem get fs => _toolContext.fs;

  @override
  Logger get logger => _toolContext.logger;

  @override
  Platform get platform => _toolContext.platform;

  @override
  ProcessUtils get processUtils => _toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => _toolContext.projectFactory;
}

/// Shared strict test context for desktop devices and device discoveries
/// ([LinuxDevices], [MacOSDevices], and [WindowsDevices]).
class TestDesktopDevicesContext
    implements LinuxDevicesContext, MacOSDevicesContext, WindowsDevicesContext {
  TestDesktopDevicesContext({
    this.analytics = const NoOpAnalytics(),
    this.botDetector = const FakeBotDetector(false),
    this._cache,
    FeatureFlags? featureFlags,
    FileSystem? fs,
    Logger? logger,
    this._macOSWorkflow,
    OperatingSystemUtils? os,
    Platform? platform,
    ProcessManager? processManager,
    this._windowsWorkflow,
  }) : featureFlags = featureFlags ?? TestFeatureFlags(),
       fs = fs ?? MemoryFileSystem.test(),
       logger = logger ?? BufferLogger.test(),
       os = os ?? FakeOperatingSystemUtils(),
       platform = platform ?? FakePlatform(),
       processManager = processManager ?? FakeProcessManager.any();

  final Cache? _cache;
  final MacOSWorkflow? _macOSWorkflow;
  final WindowsWorkflow? _windowsWorkflow;

  @override
  final Analytics analytics;

  @override
  late final AppleContext appleContext = FakeAppleContext();

  @override
  late final Artifacts artifacts = Artifacts.test(fileSystem: fs);

  @override
  final BotDetector botDetector;

  @override
  late final Cache cache = _cache ?? Cache.test(fileSystem: fs, processManager: processManager);

  @override
  late final Config config = FakeConfig();

  @override
  final FeatureFlags featureFlags;

  @override
  late final FileSystemUtils fileSystemUtils = FileSystemUtils(fileSystem: fs, platform: platform);

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  late final MacOSWorkflow macOSWorkflow =
      _macOSWorkflow ?? MacOSWorkflow(featureFlags: featureFlags, platform: platform);

  @override
  final OperatingSystemUtils os;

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
  late final FlutterProjectFactory projectFactory = FlutterProjectFactory(
    fileSystem: fs,
    logger: logger,
    config: config,
  );

  @override
  late final TemplateRenderer templateRenderer = FakeTemplateRenderer();

  @override
  late final AnsiTerminal terminal = FakeTerminal();

  @override
  late final ToolContext toolContext = FakeToolContext(
    artifacts: artifacts,
    botDetector: botDetector,
    cache: cache,
    config: config,
    fs: fs,
    logger: logger,
    os: os,
    platform: platform,
    processManager: processManager,
  );

  @override
  late final UserMessages userMessages = UserMessages();

  @override
  late final VisualStudio visualStudio = VisualStudio(toolContext: toolContext);

  @override
  late final WindowsWorkflow windowsWorkflow =
      _windowsWorkflow ?? WindowsWorkflow(featureFlags: featureFlags, platform: platform);
}
