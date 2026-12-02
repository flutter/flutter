// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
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
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/simulators.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/cocoapods_validator.dart';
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
import 'package:unified_analytics/unified_analytics.dart';

import 'fake_process_manager.dart';
import 'fakes.dart';
import 'throwing_pub.dart';

T? _fromProvider<P extends Object, T>(Object source, T Function(P) read) =>
    source is P ? read(source) : null;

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
       _cache = cache ?? _fromProvider<CacheProvider, Cache>(other, (p) => p.cache),
       _config = config ?? _fromProvider<ConfigProvider, Config>(other, (p) => p.config),
       _featureFlags =
           featureFlags ??
           _fromProvider<FeatureFlagsProvider, FeatureFlags>(other, (p) => p.featureFlags),
       _fileSystemUtils =
           fileSystemUtils ??
           (other is TestFlutterCommandContext
               ? other._fileSystemUtils
               : _fromProvider<FileSystemUtilsProvider, FileSystemUtils>(
                   other,
                   (p) => p.fileSystemUtils,
                 )),
       _flutterVersion =
           flutterVersion ??
           _fromProvider<FlutterVersionProvider, FlutterVersion>(other, (p) => p.flutterVersion),
       _fs = fs ?? _fromProvider<FileSystemProvider, FileSystem>(other, (p) => p.fs),
       _logger = logger ?? _fromProvider<LoggerProvider, Logger>(other, (p) => p.logger),
       _os =
           os ??
           _fromProvider<OperatingSystemUtilsProvider, OperatingSystemUtils>(other, (p) => p.os),
       _outputPreferences =
           outputPreferences ??
           _fromProvider<OutputPreferencesProvider, OutputPreferences>(
             other,
             (p) => p.outputPreferences,
           ),
       _platform = platform ?? _fromProvider<PlatformProvider, Platform>(other, (p) => p.platform),
       _preRunValidator =
           preRunValidator ??
           _fromProvider<PreRunValidatorProvider, PreRunValidator>(other, (p) => p.preRunValidator),
       _processInfo =
           processInfo ??
           _fromProvider<ProcessInfoProvider, ProcessInfo>(other, (p) => p.processInfo),
       _projectFactory =
           projectFactory ??
           _fromProvider<FlutterProjectFactoryProvider, FlutterProjectFactory>(
             other,
             (p) => p.projectFactory,
           ),
       _signals = signals ?? _fromProvider<SignalsProvider, Signals>(other, (p) => p.signals),
       _stdio = stdio ?? _fromProvider<StdioProvider, Stdio>(other, (p) => p.stdio),
       _systemClock =
           systemClock ??
           _fromProvider<SystemClockProvider, SystemClock>(other, (p) => p.systemClock),
       _toolContext =
           toolContext ??
           (other is TestFlutterCommandContext
               ? other._toolContext
               : _fromProvider<ToolContextProvider, ToolContext>(other, (p) => p.toolContext)),
       _userMessages =
           userMessages ??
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
      androidSdkBuilder: () => self is AndroidSdkProvider ? self.androidSdk : null,
      androidStudioBuilder: () => self is AndroidStudioProvider ? self.androidStudio : null,
      gradleUtilsBuilder: () => self is GradleUtilsProvider ? self.gradleUtils : FakeGradleUtils(),
      javaBuilder: () => self is JavaProvider ? self.java : null,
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
    this._templatePathProvider,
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
    TemplatePathProvider? templatePathProvider,
    TemplateRenderer? templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : _cocoaPods =
           cocoaPods ?? _fromProvider<CocoaPodsProvider, CocoaPods>(other, (p) => p.cocoaPods),
       _gradleUtils =
           gradleUtils ??
           _fromProvider<GradleUtilsProvider, GradleUtils>(other, (p) => p.gradleUtils),
       _plistParser =
           plistParser ??
           _fromProvider<PlistParserProvider, PlistParser>(other, (p) => p.plistParser),
       _pub = pub ?? _fromProvider<PubProvider, Pub>(other, (p) => p.pub),
       _templatePathProvider =
           templatePathProvider ??
           _fromProvider<TemplatePathProviderProvider, TemplatePathProvider>(
             other,
             (p) => p.templatePathProvider,
           ),
       _templateRenderer =
           templateRenderer ??
           _fromProvider<TemplateRendererProvider, TemplateRenderer>(
             other,
             (p) => p.templateRenderer,
           ),
       super.from();

  final CocoaPods? _cocoaPods;
  final GradleUtils? _gradleUtils;
  final PlistParser? _plistParser;
  final Pub? _pub;
  final TemplatePathProvider? _templatePathProvider;
  final TemplateRenderer? _templateRenderer;

  @override
  late final CocoaPods cocoaPods = _cocoaPods ?? FakeCocoaPods();

  @override
  late final GradleUtils gradleUtils = _gradleUtils ?? FakeGradleUtils();

  @override
  late final PlistParser plistParser = _plistParser ?? FakePlistParser();

  @override
  late final Pub pub = _pub ?? const ThrowingPub();

  @override
  late final TemplatePathProvider templatePathProvider =
      _templatePathProvider ?? TemplatePathProvider(flutterRoot: cache.flutterRoot);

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
    super.templatePathProvider,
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
    super.templatePathProvider,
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
    this._applicationPackageFactory,
    this._artifacts,
    this._botDetector,
    super.cache,
    this._cocoaPods,
    super.config,
    this._deviceManager,
    this._devtoolsLauncher,
    this._doctor,
    this._extensionManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    this._gradleUtils,
    this._localEngineLocator,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    this._plistParser,
    super.preRunValidator,
    super.processInfo,
    this._processManager,
    super.projectFactory,
    this._pub,
    this._shutdownHooks,
    super.signals,
    super.stdio,
    super.systemClock,
    this._templatePathProvider,
    this._templateRenderer,
    super.toolContext,
    super.userMessages,
  });

  TestFlutterCommandRunnerContext.from(
    super.other, {
    super.analytics,
    super.androidContext,
    super.appleContext,
    ApplicationPackageFactory? applicationPackageFactory,
    Artifacts? artifacts,
    BotDetector? botDetector,
    super.cache,
    CocoaPods? cocoaPods,
    super.config,
    DeviceManager? deviceManager,
    DevtoolsLauncher? devtoolsLauncher,
    Doctor? doctor,
    ExtensionManager? extensionManager,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    GradleUtils? gradleUtils,
    LocalEngineLocator? localEngineLocator,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    PlistParser? plistParser,
    super.preRunValidator,
    super.processInfo,
    ProcessManager? processManager,
    super.projectFactory,
    Pub? pub,
    ShutdownHooks? shutdownHooks,
    super.signals,
    super.stdio,
    super.systemClock,
    TemplatePathProvider? templatePathProvider,
    TemplateRenderer? templateRenderer,
    super.toolContext,
    super.userMessages,
  }) : _applicationPackageFactory =
           applicationPackageFactory ??
           _fromProvider<ApplicationPackageFactoryProvider, ApplicationPackageFactory>(
             other,
             (p) => p.applicationPackageFactory,
           ),
       _artifacts =
           artifacts ?? _fromProvider<ArtifactsProvider, Artifacts>(other, (p) => p.artifacts),
       _botDetector =
           botDetector ??
           _fromProvider<BotDetectorProvider, BotDetector>(other, (p) => p.botDetector),
       _cocoaPods =
           cocoaPods ?? _fromProvider<CocoaPodsProvider, CocoaPods>(other, (p) => p.cocoaPods),
       _deviceManager =
           deviceManager ??
           _fromProvider<DeviceManagerProvider, DeviceManager>(other, (p) => p.deviceManager),
       _devtoolsLauncher =
           devtoolsLauncher ??
           _fromProvider<DevtoolsLauncherProvider, DevtoolsLauncher>(
             other,
             (p) => p.devtoolsLauncher,
           ),
       _doctor = doctor ?? _fromProvider<DoctorProvider, Doctor>(other, (p) => p.doctor),
       _extensionManager =
           extensionManager ??
           _fromProvider<ExtensionManagerProvider, ExtensionManager>(
             other,
             (p) => p.extensionManager,
           ),
       _gradleUtils =
           gradleUtils ??
           _fromProvider<GradleUtilsProvider, GradleUtils>(other, (p) => p.gradleUtils),
       _localEngineLocator =
           localEngineLocator ??
           _fromProvider<LocalEngineLocatorProvider, LocalEngineLocator>(
             other,
             (p) => p.localEngineLocator,
           ),
       _plistParser =
           plistParser ??
           _fromProvider<PlistParserProvider, PlistParser>(other, (p) => p.plistParser),
       _processManager =
           processManager ??
           _fromProvider<ProcessManagerProvider, ProcessManager>(other, (p) => p.processManager),
       _pub = pub ?? _fromProvider<PubProvider, Pub>(other, (p) => p.pub),
       _shutdownHooks =
           shutdownHooks ??
           _fromProvider<ShutdownHooksProvider, ShutdownHooks>(other, (p) => p.shutdownHooks),
       _templatePathProvider =
           templatePathProvider ??
           _fromProvider<TemplatePathProviderProvider, TemplatePathProvider>(
             other,
             (p) => p.templatePathProvider,
           ),
       _templateRenderer =
           templateRenderer ??
           _fromProvider<TemplateRendererProvider, TemplateRenderer>(
             other,
             (p) => p.templateRenderer,
           ),
       super.from();

  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final CocoaPods? _cocoaPods;
  final DeviceManager? _deviceManager;
  final DevtoolsLauncher? _devtoolsLauncher;
  final Doctor? _doctor;
  final ExtensionManager? _extensionManager;
  final GradleUtils? _gradleUtils;
  final LocalEngineLocator? _localEngineLocator;
  final PlistParser? _plistParser;
  final ProcessManager? _processManager;
  final Pub? _pub;
  final ShutdownHooks? _shutdownHooks;
  final TemplatePathProvider? _templatePathProvider;
  final TemplateRenderer? _templateRenderer;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        androidSdkBuilder: () => androidContext.androidSdk,
        plistParserBuilder: () => plistParser,
        templatePathProvider: templatePathProvider,
        toolContext: toolContext,
      );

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
  late final CocoaPods cocoaPods = _cocoaPods ?? _appleContext?.cocoaPods ?? FakeCocoaPods();

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  late final Doctor doctor = _doctor ?? FakeDoctor();

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  late final GradleUtils gradleUtils =
      _gradleUtils ?? _androidContext?.gradleUtils ?? FakeGradleUtils();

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
  late final PlistParser plistParser =
      _plistParser ?? _appleContext?.plistParser ?? FakePlistParser();

  @override
  late final ProcessManager processManager =
      _processManager ?? _toolContext?.processManager ?? FakeProcessManager.empty();

  @override
  late final Pub pub = _pub ?? const ThrowingPub();

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ?? _toolContext?.shutdownHooks ?? ShutdownHooks();

  @override
  late final TemplatePathProvider templatePathProvider =
      _templatePathProvider ?? TemplatePathProvider(flutterRoot: cache.flutterRoot);

  @override
  late final TemplateRenderer templateRenderer =
      _templateRenderer ?? const MustacheTemplateRenderer();
}
