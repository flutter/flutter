// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport '../../executable.dart';
library;

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android/android_builder.dart';
import '../android/android_sdk.dart';
import '../android/android_studio.dart';
import '../android/android_workflow.dart';
import '../android/gradle.dart';
import '../android/gradle_utils.dart';
import '../android/java.dart';
import '../application_package.dart';
import '../artifacts.dart';
import '../asset.dart';
import '../base/bot_detector.dart';
import '../base/config.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/signals.dart';
import '../base/template.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../base/user_messages.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../custom_devices/custom_devices_config.dart';
import '../dart/pub.dart';
import '../device.dart';
import '../devtools_launcher.dart';
import '../doctor.dart';
import '../emulator.dart';
import '../experimental/extension_artifact_manager.dart';
import '../experimental/extension_build_manager.dart';
import '../experimental/extension_clean_manager.dart';
import '../experimental/extension_discovery.dart';
import '../experimental/extension_manager.dart';
import '../features.dart';
import '../flutter_application_package.dart';
import '../flutter_cache.dart';
import '../flutter_device_manager.dart';
import '../flutter_features.dart';
import '../flutter_features_config.dart';
import '../flutter_manifest.dart';
import '../git.dart';
import '../hook_runner.dart';
import '../ios/ios_workflow.dart';
import '../ios/iproxy.dart';
import '../ios/plist_parser.dart';
import '../ios/simulators.dart';
import '../ios/xcodeproj.dart';
import '../macos/cocoapods.dart';
import '../macos/cocoapods_validator.dart';
import '../macos/macos_workflow.dart';
import '../macos/xcdevice.dart';
import '../macos/xcode.dart';
import '../mdns_discovery.dart';
import '../native_assets.dart';
import '../persistent_tool_state.dart';
import '../pre_run_validator.dart';
import '../project.dart';
import '../reporting/analytics_provider.dart';
import '../reporting/crash_reporting.dart';
import '../reporting/unified_analytics.dart';
import '../resident_runner.dart';
import '../runner/local_engine.dart';
import '../template.dart';
import '../version.dart';
import '../web/chrome.dart';
import '../web/web_runner.dart';
import '../web/workflow.dart';
import '../windows/visual_studio.dart';
import '../windows/windows_workflow.dart';
import 'android_context.dart';
import 'apple_context.dart';
import 'tool_context.dart';
import 'web_context.dart';

/// The root of the Flutter tool's dependency graph.
///
/// [ToolDependencies.bootstrap] is called once per tool invocation, before any
/// command runs, and constructs the tool's long-lived services in dependency
/// order. The result holds the [ToolContext], the platform-specific
/// [AndroidContext], [AppleContext], and [WebContext], and services that don't
/// belong to a single context (such as [Analytics], [BuildSystem], [Doctor],
/// and [FeatureFlags]).
///
/// Like [ToolContext], it only holds instances that live for the whole tool
/// invocation; the two differ in what they expose, not in lifetime.
/// [ToolDependencies] holds [ToolContext] (not the reverse) and is only used at
/// the composition root: [generateCommands] unpacks it and passes each command
/// only the contexts and services that command needs. Passing
/// [ToolDependencies] itself into commands or services would expose the whole
/// graph to every component and turn it into a service locator.
class ToolDependencies
    implements
        AnalyticsProvider,
        AndroidBuilderProvider,
        AndroidContextProvider,
        AndroidSdkLocatorProvider,
        AndroidStudioLocatorProvider,
        AndroidWorkflowProvider,
        AppleContextProvider,
        ApplicationPackageFactoryProvider,
        ArtifactsProvider,
        AssetBundleFactoryProvider,
        BotDetectorProvider,
        BuildSystemProvider,
        BuildTargetsProvider,
        CacheProvider,
        CocoaPodsProvider,
        CocoaPodsValidatorProvider,
        ConfigProvider,
        CrashReporterProvider,
        CustomDevicesConfigProvider,
        DeviceManagerProvider,
        DevtoolsLauncherProvider,
        DoctorProvider,
        EmulatorManagerProvider,
        ExtensionArtifactManagerProvider,
        ExtensionBuildManagerProvider,
        ExtensionCleanManagerProvider,
        ExtensionManagerProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FileSystemUtilsProvider,
        FlutterHookRunnerProvider,
        FlutterProjectFactoryProvider,
        FlutterVersionProvider,
        GitProvider,
        GradleUtilsProvider,
        IOSSimulatorUtilsProvider,
        IOSWorkflowProvider,
        JavaLocatorProvider,
        LocalEngineLocatorProvider,
        LoggerProvider,
        MDnsVmServiceDiscoveryProvider,
        MacOSWorkflowProvider,
        NativeAssetsBuilderProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        PersistentToolStateProvider,
        PlatformProvider,
        PlistParserProvider,
        PreRunValidatorProvider,
        ProcessInfoProvider,
        ProcessManagerProvider,
        ProcessUtilsProvider,
        PubProvider,
        ShutdownHooksProvider,
        SignalsProvider,
        StdioProvider,
        SystemClockProvider,
        TemplateLocatorProvider,
        TemplateRendererProvider,
        TerminalProvider,
        ToolContextProvider,
        UserMessagesProvider,
        VisualStudioProvider,
        WebContextProvider,
        WebRunnerFactoryProvider,
        WindowsWorkflowProvider,
        XCDeviceProvider,
        XcodeProjectInterpreterProvider,
        XcodeProvider {
  ToolDependencies({
    required this.analytics,
    required AndroidBuilder androidBuilder,
    required this.androidContext,
    AndroidSdkLocator? androidSdkLocator,
    AndroidStudioLocator? androidStudioLocator,
    required this.androidWorkflow,
    required this.appleContext,
    required ApplicationPackageFactory applicationPackageFactory,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this.crashReporter,
    required DeviceManager deviceManager,
    required this.devtoolsLauncher,
    required Doctor doctor,
    required EmulatorManager emulatorManager,
    required this.extensionBuildManager,
    required this.extensionCleanManager,
    required this.extensionManager,
    required this.featureFlags,
    JavaLocator? javaLocator,
    required this.macOSWorkflow,
    required this.mdnsVmServiceDiscovery,
    required Pub pub,
    required this.templateLocator,
    required this.templateRenderer,
    required this.toolContext,
    required this.webContext,
    required this.windowsWorkflow,
    this.extensionArtifactManager,
    this.flutterHookRunner,
    this._visualStudioBuilder,
    this.webRunnerFactory,
  }) : _androidBuilderBuilder = (() => androidBuilder),
       androidSdkLocator = androidSdkLocator ?? AndroidSdkLocator(() => androidContext.androidSdk),
       androidStudioLocator =
           androidStudioLocator ?? AndroidStudioLocator(() => androidContext.androidStudio),
       _applicationPackageFactoryBuilder = (() => applicationPackageFactory),
       _cocoaPodsBuilder = (() => appleContext.cocoaPods),
       _cocoapodsValidatorBuilder = (() => appleContext.cocoapodsValidator),
       _deviceManagerBuilder = (() => deviceManager),
       _doctorBuilder = (() => doctor),
       _emulatorManagerBuilder = (() => emulatorManager),
       _gradleUtilsBuilder = (() => androidContext.gradleUtils),
       _iosSimulatorUtilsBuilder = (() => appleContext.iosSimulatorUtils),
       _iosWorkflowBuilder = (() => appleContext.iosWorkflow),
       javaLocator = javaLocator ?? JavaLocator(() => androidContext.java),
       _plistParserBuilder = (() => appleContext.plistParser),
       _pubBuilder = (() => pub),
       _xcdeviceBuilder = (() => appleContext.xcdevice),
       _xcodeBuilder = (() => appleContext.xcode),
       _xcodeProjectInterpreterBuilder = (() => appleContext.xcodeProjectInterpreter);

  ToolDependencies._({
    required this.analytics,
    required this._androidBuilderBuilder,
    required this.androidContext,
    required this.androidSdkLocator,
    required this.androidStudioLocator,
    required this.androidWorkflow,
    required this.appleContext,
    required this._applicationPackageFactoryBuilder,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this._cocoaPodsBuilder,
    required this._cocoapodsValidatorBuilder,
    required this.crashReporter,
    required this._deviceManagerBuilder,
    required this.devtoolsLauncher,
    required this._doctorBuilder,
    required this._emulatorManagerBuilder,
    this.extensionArtifactManager,
    required this.extensionBuildManager,
    required this.extensionCleanManager,
    required this.extensionManager,
    required this.featureFlags,
    required this.flutterHookRunner,
    required this._gradleUtilsBuilder,
    required this._iosSimulatorUtilsBuilder,
    required this._iosWorkflowBuilder,
    required this.javaLocator,
    required this.macOSWorkflow,
    required this.mdnsVmServiceDiscovery,
    required this._plistParserBuilder,
    required this._pubBuilder,
    required this.templateLocator,
    required this.templateRenderer,
    required this.toolContext,
    required this._visualStudioBuilder,
    required this.webContext,
    required this.webRunnerFactory,
    required this.windowsWorkflow,
    required this._xcdeviceBuilder,
    required this._xcodeBuilder,
    required this._xcodeProjectInterpreterBuilder,
  });

  /// Copies [other] without eagerly triggering any lazy service builders.
  ///
  /// Intended for thin composition-root subclasses (such as
  /// [ExecutableToolDependencies] or embedder-specific overrides) that expose
  /// narrow command/tool contexts or override a single service like [fs].
  @protected
  ToolDependencies.from(ToolDependencies other)
    : analytics = other.analytics,
      _androidBuilderBuilder = (() => other.androidBuilder),
      androidContext = other.androidContext,
      androidSdkLocator = other.androidSdkLocator,
      androidStudioLocator = other.androidStudioLocator,
      androidWorkflow = other.androidWorkflow,
      appleContext = other.appleContext,
      _applicationPackageFactoryBuilder = (() => other.applicationPackageFactory),
      assetBundleFactory = other.assetBundleFactory,
      buildSystem = other.buildSystem,
      buildTargets = other.buildTargets,
      _cocoaPodsBuilder = (() => other.cocoaPods),
      _cocoapodsValidatorBuilder = (() => other.cocoapodsValidator),
      crashReporter = other.crashReporter,
      _deviceManagerBuilder = (() => other.deviceManager),
      devtoolsLauncher = other.devtoolsLauncher,
      _doctorBuilder = (() => other.doctor),
      _emulatorManagerBuilder = (() => other.emulatorManager),
      extensionArtifactManager = other.extensionArtifactManager,
      extensionBuildManager = other.extensionBuildManager,
      extensionCleanManager = other.extensionCleanManager,
      extensionManager = other.extensionManager,
      featureFlags = other.featureFlags,
      flutterHookRunner = other.flutterHookRunner,
      _gradleUtilsBuilder = (() => other.gradleUtils),
      _iosSimulatorUtilsBuilder = (() => other.iosSimulatorUtils),
      _iosWorkflowBuilder = (() => other.iosWorkflow),
      javaLocator = other.javaLocator,
      macOSWorkflow = other.macOSWorkflow,
      mdnsVmServiceDiscovery = other.mdnsVmServiceDiscovery,
      _plistParserBuilder = (() => other.plistParser),
      _pubBuilder = (() => other.pub),
      templateLocator = other.templateLocator,
      templateRenderer = other.templateRenderer,
      toolContext = other.toolContext,
      _visualStudioBuilder = (() => other.visualStudio),
      webContext = other.webContext,
      webRunnerFactory = other.webRunnerFactory,
      windowsWorkflow = other.windowsWorkflow,
      _xcdeviceBuilder = (() => other.xcdevice),
      _xcodeBuilder = (() => other.xcode),
      _xcodeProjectInterpreterBuilder = (() => other.xcodeProjectInterpreter);

  final AndroidBuilder Function() _androidBuilderBuilder;
  final ApplicationPackageFactory Function() _applicationPackageFactoryBuilder;
  final CocoaPods Function() _cocoaPodsBuilder;
  final CocoaPodsValidator Function() _cocoapodsValidatorBuilder;
  final DeviceManager Function() _deviceManagerBuilder;
  final Doctor Function() _doctorBuilder;
  final EmulatorManager Function() _emulatorManagerBuilder;
  final GradleUtils Function() _gradleUtilsBuilder;
  final IOSSimulatorUtils Function() _iosSimulatorUtilsBuilder;
  final IOSWorkflow Function() _iosWorkflowBuilder;
  final PlistParser Function() _plistParserBuilder;
  final Pub Function() _pubBuilder;
  final VisualStudio Function()? _visualStudioBuilder;
  final XCDevice Function() _xcdeviceBuilder;
  final Xcode Function() _xcodeBuilder;
  final XcodeProjectInterpreter Function() _xcodeProjectInterpreterBuilder;

  /// Telemetry and analytics reporter for command and feature usage.
  @override
  final Analytics analytics;

  /// Builder for Android APK, AAR, and App Bundle artifacts.
  @override
  late final AndroidBuilder androidBuilder = _androidBuilderBuilder();

  /// Sub-context containing Android-specific platform services.
  @override
  final AndroidContext androidContext;

  /// Locates and caches the local Android SDK installation.
  @override
  final AndroidSdkLocator androidSdkLocator;

  /// Locates and caches local Android Studio installations.
  @override
  final AndroidStudioLocator androidStudioLocator;

  /// Evaluates host readiness and toolchain requirements for Android workflows.
  @override
  final AndroidWorkflow androidWorkflow;

  /// Sub-context containing Apple platform services.
  @override
  final AppleContext appleContext;

  /// Factory for creating target-platform [ApplicationPackage] instances.
  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactoryBuilder();

  @override
  Artifacts get artifacts => toolContext.artifacts;

  /// Factory for creating [AssetBundle] instances.
  @override
  final AssetBundleFactory assetBundleFactory;

  @override
  BotDetector get botDetector => toolContext.botDetector;

  /// High-performance compilation and build pipeline orchestrator.
  @override
  final BuildSystem buildSystem;

  /// Factory interface for constructing compile and bundle build targets.
  @override
  final BuildTargets buildTargets;

  @override
  Cache get cache => toolContext.cache;

  /// Interacts with and executes CocoaPods dependency management commands.
  @override
  late final CocoaPods cocoaPods = _cocoaPodsBuilder();

  /// Validates the host CocoaPods installation health and doctor status.
  @override
  late final CocoaPodsValidator cocoapodsValidator = _cocoapodsValidatorBuilder();

  @override
  Config get config => toolContext.config;

  /// Captures and submits unhandled tool crash reports and stack traces.
  @override
  final CrashReporter crashReporter;

  @override
  CustomDevicesConfig get customDevicesConfig => toolContext.customDevicesConfig;

  /// Manager for discovering and filtering connected target devices.
  @override
  late final DeviceManager deviceManager = _deviceManagerBuilder();

  /// Launcher for the Dart DevTools debugger and analysis server.
  @override
  final DevtoolsLauncher devtoolsLauncher;

  /// System health diagnostics and toolchain validator.
  @override
  late final Doctor doctor = _doctorBuilder();

  /// Manager for discovering, launching, and creating emulators.
  @override
  late final EmulatorManager emulatorManager = _emulatorManagerBuilder();

  /// Manager for querying and downloading custom artifacts via tool extensions.
  @override
  final ExtensionArtifactManager? extensionArtifactManager;

  /// Manager for querying custom build targets and executing builds via tool extensions.
  @override
  final ExtensionBuildManager extensionBuildManager;

  /// Manager for delegating project-specific clean operations to tool extensions.
  @override
  final ExtensionCleanManager extensionCleanManager;

  /// Manager for discovering and communicating with active tool extensions.
  @override
  final ExtensionManager extensionManager;

  /// Feature flags that govern tool capabilities and rollouts.
  @override
  final FeatureFlags featureFlags;

  @override
  late final FileSystemUtils fileSystemUtils = FileSystemUtils(fileSystem: fs, platform: platform);

  /// Runner for Dart build and link hooks when supported by the embedder.
  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Git get git => toolContext.git;

  /// Utility helpers for interacting with Gradle builds and resolving project configs.
  @override
  late final GradleUtils gradleUtils = _gradleUtilsBuilder();

  /// Manages discovery, booting, and queries for iOS simulator devices.
  @override
  late final IOSSimulatorUtils iosSimulatorUtils = _iosSimulatorUtilsBuilder();

  /// Evaluates host readiness and toolchain requirements for iOS workflows.
  @override
  late final IOSWorkflow iosWorkflow = _iosWorkflowBuilder();

  /// Locates and caches the local Java JDK installation.
  @override
  final JavaLocator javaLocator;

  @override
  LocalEngineLocator get localEngineLocator => toolContext.localEngineLocator;

  @override
  Logger get logger => toolContext.logger;

  /// Evaluates host readiness and toolchain requirements for macOS workflows.
  @override
  final MacOSWorkflow macOSWorkflow;

  /// mDNS discovery service for locating Dart VM Service instances on local networks.
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => toolContext.nativeAssetsBuilder;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;

  @override
  PersistentToolState get persistentToolState => toolContext.persistentToolState;

  @override
  Platform get platform => toolContext.platform;

  /// Parses Apple Property List (`.plist`) XML and binary format files.
  @override
  late final PlistParser plistParser = _plistParserBuilder();

  @override
  PreRunValidator get preRunValidator => toolContext.preRunValidator;

  @override
  ProcessInfo get processInfo => toolContext.processInfo;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;

  /// Interface for interacting with the `pub` package manager.
  @override
  late final Pub pub = _pubBuilder();

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  Signals get signals => toolContext.signals;

  @override
  Stdio get stdio => toolContext.stdio;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  /// Resolves filesystem paths for Flutter project templates and template images.
  @override
  final TemplateLocator templateLocator;

  /// Renderer for mustache project and platform templates.
  @override
  final TemplateRenderer templateRenderer;

  @override
  AnsiTerminal get terminal => toolContext.terminal;

  /// Core container holding host environment and SDK configuration dependencies.
  @override
  final ToolContext toolContext;

  @override
  UserMessages get userMessages => toolContext.userMessages;

  /// Lazily creates and caches the [VisualStudio] instance (unless explicitly
  /// overridden via a builder).
  @override
  late final VisualStudio visualStudio =
      _visualStudioBuilder?.call() ?? VisualStudio(toolContext: toolContext);

  /// Sub-context containing web platform services.
  @override
  final WebContext webContext;

  /// Factory for creating web resident runners when supported by the embedder.
  @override
  final WebRunnerFactory? webRunnerFactory;

  /// Evaluates host readiness and toolchain requirements for Windows workflows.
  @override
  final WindowsWorkflow windowsWorkflow;

  /// Discovers and interacts with physical iOS devices attached to the host.
  @override
  late final XCDevice xcdevice = _xcdeviceBuilder();

  /// Inspects and validates the host Xcode installation and SDK version compliance.
  @override
  late final Xcode xcode = _xcodeBuilder();

  /// Evaluates Xcode project settings, schemes, and target configurations.
  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter = _xcodeProjectInterpreterBuilder();

  /// Bootstraps the dependency graph and constructs all contexts.
  ///
  /// [FlutterVersion] uses [Git], which runs processes through the
  /// [ErrorHandlingProcessManager], which reads [Analytics] to propagate the
  /// analytics-suppression flag to child processes; [Analytics] in turn
  /// depends on [FlutterVersion]. To break this cycle, the process manager
  /// gets a lazy callback that returns [NoOpAnalytics] until [Analytics] has
  /// been constructed.
  ///
  /// When [enablePreRunValidator] is true, a [PreRunValidator] that checks the
  /// Flutter SDK installation is constructed. Otherwise a
  /// [NoOpPreRunValidator] is used. It can't be combined with an explicit
  /// [preRunValidator].
  static Future<ToolDependencies> bootstrap({
    required TemplateRenderer templateRenderer,
    Analytics? analytics,
    AndroidBuilder? androidBuilder,
    AndroidSdk? androidSdk,
    AndroidStudio? androidStudio,
    ApplicationPackageFactory? applicationPackageFactory,
    Artifacts? artifacts,
    AssetBundleFactory? assetBundleFactory,
    BotDetector? botDetector,
    BuildSystem? buildSystem,
    BuildTargets? buildTargets,
    Cache? cache,
    CocoaPods? cocoaPods,
    CocoaPodsValidator? cocoapodsValidator,
    Config? config,
    CrashReporter? crashReporter,
    CustomDevicesConfig? customDevicesConfig,
    DeviceManager? deviceManager,
    DevtoolsLauncher? devtoolsLauncher,
    Doctor? doctor,
    DoctorValidatorsProvider? doctorValidatorsProvider,
    bool enablePreRunValidator = false,
    List<ExtensionEntryPoint> extensionEntryPoints = const <ExtensionEntryPoint>[],
    FeatureFlags? featureFlags,
    FlutterHookRunner? flutterHookRunner,
    String? flutterRoot,
    FlutterVersion? flutterVersion,
    FileSystem? fs,
    Git? git,
    GradleUtils? gradleUtils,
    HttpClientFactory? httpClientFactory,
    IOSSimulatorUtils? iosSimulatorUtils,
    IOSWorkflow? iosWorkflow,
    Java? java,
    LocalEngineLocator? localEngineLocator,
    Logger? logger,
    MDnsVmServiceDiscovery? mdnsVmServiceDiscovery,
    TestCompilerNativeAssetsBuilder? nativeAssetsBuilder,
    OutputPreferences? outputPreferences,
    PersistentToolState? persistentToolState,
    Platform? platform,
    PlistParser? plistParser,
    PreRunValidator? preRunValidator,
    ProcessInfo? processInfo,
    ProcessManager? processManager,
    FlutterProjectFactory? projectFactory,
    Pub? pub,
    ShutdownHooks? shutdownHooks,
    Signals? signals,
    Stdio? stdio,
    SystemClock? systemClock,
    TemplateLocator? templateLocator,
    AnsiTerminal? terminal,
    UserMessages? userMessages,
    VisualStudio? visualStudio,
    WebContext? webContext,
    WebFlutterDeviceBuilder? webFlutterDeviceBuilder,
    WebRunnerFactory? webRunnerFactory,
    XCDevice? xcdevice,
    Xcode? xcode,
    XcodeProjectInterpreter? xcodeProjectInterpreter,
  }) async {
    assert(
      preRunValidator == null || !enablePreRunValidator,
      'Cannot provide both preRunValidator and enablePreRunValidator to ToolDependencies.bootstrap.',
    );
    assert(
      cache == null || flutterRoot == null,
      'Cannot provide both cache and flutterRoot to ToolDependencies.bootstrap.',
    );
    assert(
      webContext == null || webFlutterDeviceBuilder == null,
      'Cannot provide both webContext and webFlutterDeviceBuilder to ToolDependencies.bootstrap.',
    );

    // 1. Core Platform Inputs
    final Platform finalPlatform = platform ?? const LocalPlatform();
    final SystemClock finalSystemClock = systemClock ?? const SystemClock();
    final UserMessages finalUserMessages = userMessages ?? UserMessages();
    final ShutdownHooks finalShutdownHooks = shutdownHooks ?? ShutdownHooks();
    final Signals finalSignals = signals ?? LocalSignals.instance;
    final Stdio finalStdio = stdio ?? Stdio();

    // 2. Terminal and Preferences
    final AnsiTerminal finalTerminal =
        terminal ??
        AnsiTerminal(
          stdio: finalStdio,
          platform: finalPlatform,
          now: finalSystemClock.now(),
          // So that we don't animate anything before calling applyFeatureFlags, default
          // the animations to disabled in real apps.
          defaultCliAnimationEnabled: false,
          shutdownHooks: finalShutdownHooks,
        );

    final OutputPreferences finalOutputPreferences =
        outputPreferences ??
        OutputPreferences(
          wrapText: finalStdio.hasTerminal,
          showColor: finalPlatform.stdoutSupportsAnsi,
          stdio: finalStdio,
        );

    // 3. Logger
    final Logger finalLogger =
        logger ??
        (finalPlatform.isWindows
            ? WindowsStdoutLogger(
                terminal: finalTerminal,
                stdio: finalStdio,
                outputPreferences: finalOutputPreferences,
              )
            : StdoutLogger(
                terminal: finalTerminal,
                stdio: finalStdio,
                outputPreferences: finalOutputPreferences,
              ));

    // 4. File System
    final finalFS = fs == null
        ? ErrorHandlingFileSystem(
            delegate: LocalFileSystem(finalSignals, Signals.defaultExitSignals, finalShutdownHooks),
            platform: finalPlatform,
          )
        : ErrorHandlingFileSystem(delegate: fs, platform: finalPlatform);

    // 5. Bot Detector and Config
    final PersistentToolState finalPersistentToolState =
        persistentToolState ??
        PersistentToolState(fileSystem: finalFS, logger: finalLogger, platform: finalPlatform);

    final BotDetector finalBotDetector = botDetector ?? BotDetector(platform: finalPlatform);

    final bool isBot = finalBotDetector.isRunningOnBot;

    final Config finalConfig =
        config ??
        Config(
          Config.kFlutterSettings,
          fileSystem: finalFS,
          logger: finalLogger,
          platform: finalPlatform,
        );

    // 6. Process Management & Git (resolving cycle via lazy analytics closure)
    var finalAnalyticsInitialized = false;
    late final Analytics finalAnalytics;

    final finalProcessManager = ErrorHandlingProcessManager(
      delegate: processManager ?? const LocalProcessManager(),
      platform: finalPlatform,
      analytics: () => finalAnalyticsInitialized ? finalAnalytics : const NoOpAnalytics(),
    );

    final finalProcessUtils = ProcessUtils(
      processManager: finalProcessManager,
      logger: finalLogger,
    );

    final Git finalGit =
        git ?? Git(currentPlatform: finalPlatform, runProcessWith: finalProcessUtils);

    // 7. Project Factory, Operating System Utilities, and Cache
    final String finalFlutterRoot =
        flutterRoot ??
        cache?.flutterRoot ??
        Cache.defaultFlutterRoot(
          platform: finalPlatform,
          fileSystem: finalFS,
          userMessages: finalUserMessages,
        );

    final TemplateLocator finalTemplateLocator =
        templateLocator ?? TemplateLocator(flutterRoot: finalFlutterRoot);

    // FeatureFlags depends on FlutterVersion, which depends on Cache, which
    // depends on FlutterProjectFactory. The project factory resolves feature
    // flags lazily to break this cycle.
    late final FeatureFlags finalFeatureFlags;
    late final ToolDependencies toolDependencies;

    late final PlistParser finalPlistParser =
        plistParser ??
        PlistParser(fileSystem: finalFS, processManager: finalProcessManager, logger: finalLogger);

    final FlutterProjectFactory finalProjectFactory =
        projectFactory ??
        FlutterProjectFactory(
          config: finalConfig,
          featureFlagsBuilder: () => finalFeatureFlags,
          fileSystem: finalFS,
          logger: finalLogger,
          plistParser: finalPlistParser,
          xcodeBuilder: () => toolDependencies.xcode,
          xcodeProjectInterpreterBuilder: () => toolDependencies.xcodeProjectInterpreter,
        );

    final finalOS = OperatingSystemUtils(
      fileSystem: finalFS,
      logger: finalLogger,
      platform: finalPlatform,
      processManager: finalProcessManager,
    );

    late final Artifacts finalArtifacts;

    final Cache finalCache =
        cache ??
        FlutterCache(
          flutterRoot: finalFlutterRoot,
          fileSystem: finalFS,
          isLocalEngineBuilder: () => finalArtifacts.localEngineInfo != null,
          logger: finalLogger,
          platform: finalPlatform,
          processManager: finalProcessManager,
          osUtils: finalOS,
          projectFactory: finalProjectFactory,
          pub: () => toolDependencies.pub,
          stdio: finalStdio,
        );

    // 8. Flutter Version
    final FlutterVersion finalFlutterVersion =
        flutterVersion ??
        FlutterVersion(
          cache: finalCache,
          flutterRoot: finalFlutterRoot,
          fs: finalFS,
          git: finalGit,
          isOmitLegacyVersionFileEnabled: () => finalFeatureFlags.isOmitLegacyVersionFileEnabled,
          logger: finalLogger,
          platform: finalPlatform,
        );

    // 9. Analytics and Feature Flags
    finalAnalytics =
        analytics ??
        getAnalytics(
          runningOnBot: isBot,
          flutterVersion: finalFlutterVersion,
          environment: finalPlatform.environment,
          clientIde: finalPlatform.environment['FLUTTER_HOST'],
          config: finalConfig,
        );
    finalAnalyticsInitialized = true;
    if (finalSignals is LocalSignals) {
      finalSignals.configureExit(analytics: finalAnalytics, logger: finalLogger);
    }

    final String projectRoot = findProjectRoot(finalFS) ?? finalFS.currentDirectory.path;
    final FlutterManifest? projectManifest = FlutterManifest.createFromPath(
      finalFS.path.join(projectRoot, 'pubspec.yaml'),
      fileSystem: finalFS,
      logger: finalLogger,
    );

    finalFeatureFlags =
        featureFlags ??
        FlutterFeatureFlags(
          flutterVersion: finalFlutterVersion,
          featuresConfig: FlutterFeaturesConfig(
            globalConfig: finalConfig,
            platform: finalPlatform,
            projectManifest: projectManifest,
          ),
          platform: finalPlatform,
        );

    // 10. Remaining ToolContext Dependencies
    final BuildSystem finalBuildSystem =
        buildSystem ??
        FlutterBuildSystem(fileSystem: finalFS, logger: finalLogger, platform: finalPlatform);

    final BuildTargets finalBuildTargets = buildTargets ?? const NoOpBuildTargets();

    final CrashReporter finalCrashReporter =
        crashReporter ??
        CrashReporter(
          fileSystem: finalFS,
          logger: finalLogger,
          flutterProjectFactory: finalProjectFactory,
        );

    final CustomDevicesConfig finalCustomDevicesConfig =
        customDevicesConfig ??
        CustomDevicesConfig(
          cache: finalCache,
          fileSystem: finalFS,
          logger: finalLogger,
          platform: finalPlatform,
        );

    final PreRunValidator finalPreRunValidator =
        preRunValidator ??
        (enablePreRunValidator
            ? PreRunValidator(cache: finalCache, fileSystem: finalFS)
            : const NoOpPreRunValidator());

    final ProcessInfo finalProcessInfo = processInfo ?? ProcessInfo(finalFS);

    final LocalEngineLocator finalLocalEngineLocator =
        localEngineLocator ??
        LocalEngineLocator(
          userMessages: finalUserMessages,
          logger: finalLogger,
          platform: finalPlatform,
          fileSystem: finalFS,
          flutterRoot: finalFlutterRoot,
        );

    final finalNativeAssetsBuilder = nativeAssetsBuilder;

    // Artifacts will be updated later if a local engine is used.
    finalArtifacts = switch (artifacts) {
      final DeferredArtifacts deferredArtifacts => deferredArtifacts,
      final Artifacts providedArtifacts => DeferredArtifacts(providedArtifacts),
      null => DeferredArtifacts(
        CachedArtifacts(
          fileSystem: finalFS,
          cache: finalCache,
          platform: finalPlatform,
          operatingSystemUtils: finalOS,
        ),
      ),
    };

    final finalToolContext = ToolContext(
      artifacts: finalArtifacts,
      botDetector: finalBotDetector,
      cache: finalCache,
      config: finalConfig,
      customDevicesConfig: finalCustomDevicesConfig,
      flutterVersion: finalFlutterVersion,
      fs: finalFS,
      git: finalGit,
      localEngineLocator: finalLocalEngineLocator,
      logger: finalLogger,
      nativeAssetsBuilder: finalNativeAssetsBuilder,
      os: finalOS,
      outputPreferences: finalOutputPreferences,
      persistentToolState: finalPersistentToolState,
      platform: finalPlatform,
      preRunValidator: finalPreRunValidator,
      processInfo: finalProcessInfo,
      processManager: finalProcessManager,
      processUtils: finalProcessUtils,
      projectFactory: finalProjectFactory,
      shutdownHooks: finalShutdownHooks,
      signals: finalSignals,
      stdio: finalStdio,
      systemClock: finalSystemClock,
      terminal: finalTerminal,
      userMessages: finalUserMessages,
    );

    final AssetBundleFactory finalAssetBundleFactory =
        assetBundleFactory ??
        AssetBundleFactory.defaultInstance(
          logger: finalLogger,
          fileSystem: finalFS,
          flutterRoot: finalFlutterRoot,
          platform: finalPlatform,
        );

    final DevtoolsLauncher finalDevtoolsLauncher =
        devtoolsLauncher ??
        DevtoolsServerLauncher(
          processManager: finalProcessManager,
          artifacts: finalArtifacts,
          logger: finalLogger,
          botDetector: finalBotDetector,
        );

    final MDnsVmServiceDiscovery finalMDnsVmServiceDiscovery =
        mdnsVmServiceDiscovery ??
        MDnsVmServiceDiscovery(
          logger: finalLogger,
          analytics: finalAnalytics,
          platform: finalPlatform,
        );

    // 11. Platform Contexts and Workflows
    final finalAndroidContext = AndroidContext(
      androidSdkBuilder: () => toolDependencies.androidSdkLocator.androidSdk,
      androidStudioBuilder: () => toolDependencies.androidStudioLocator.androidStudio,
      gradleUtilsBuilder: () => toolDependencies.gradleUtils,
      javaBuilder: () => toolDependencies.javaLocator.java,
    );

    final finalAppleContext = AppleContext(
      cocoaPodsBuilder: () => toolDependencies.cocoaPods,
      cocoapodsValidatorBuilder: () => toolDependencies.cocoapodsValidator,
      iosSimulatorUtilsBuilder: () => toolDependencies.iosSimulatorUtils,
      iosWorkflowBuilder: () => toolDependencies.iosWorkflow,
      plistParserBuilder: () => toolDependencies.plistParser,
      xcdeviceBuilder: () => toolDependencies.xcdevice,
      xcodeBuilder: () => toolDependencies.xcode,
      xcodeProjectInterpreterBuilder: () => toolDependencies.xcodeProjectInterpreter,
    );

    final finalAndroidWorkflow = AndroidWorkflow(
      androidSdkBuilder: () => toolDependencies.androidSdkLocator.androidSdk,
      featureFlags: finalFeatureFlags,
    );

    final finalMacOSWorkflow = MacOSWorkflow(
      featureFlags: finalFeatureFlags,
      platform: finalPlatform,
    );

    final finalWindowsWorkflow = WindowsWorkflow(
      featureFlags: finalFeatureFlags,
      platform: finalPlatform,
    );

    final extensionManager = ExtensionManager(
      entryPoints: extensionEntryPoints,
      featureFlags: finalFeatureFlags,
      toolContext: finalToolContext,
    );
    finalShutdownHooks.addShutdownHook(extensionManager.dispose);

    final extensionArtifactManager = ExtensionArtifactManager(
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      httpClientFactory: httpClientFactory,
      toolContext: finalToolContext,
    );
    finalShutdownHooks.addShutdownHook(extensionArtifactManager.dispose);

    final extensionBuildManager = ExtensionBuildManager(
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      logger: finalLogger,
    );

    final extensionCleanManager = ExtensionCleanManager(
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      logger: finalLogger,
    );

    final WebContext finalWebContext =
        webContext ??
        WebContext(
          chromiumLauncherBuilder: () => ChromiumLauncher(
            browserFinder: findChromeExecutable,
            fileSystem: finalFS,
            logger: finalLogger,
            operatingSystemUtils: finalOS,
            platform: finalPlatform,
            processManager: finalProcessManager,
          ),
          webFlutterDeviceBuilder: webFlutterDeviceBuilder,
          webWorkflowBuilder: () =>
              WebWorkflow(featureFlags: finalFeatureFlags, platform: finalPlatform),
        );

    // 12. Assemble ToolDependencies with lazy service builders
    toolDependencies = ToolDependencies._(
      analytics: finalAnalytics,
      androidBuilderBuilder: () =>
          androidBuilder ??
          AndroidGradleBuilder.fromContexts(
            analytics: finalAnalytics,
            androidContext: finalAndroidContext,
            toolContext: finalToolContext,
          ),
      androidContext: finalAndroidContext,
      androidSdkLocator: androidSdk != null
          ? AndroidSdkLocator.fixed(androidSdk)
          : AndroidSdkLocator(() => AndroidSdk.locateAndroidSdk(toolContext: finalToolContext)),
      androidStudioLocator: androidStudio != null
          ? AndroidStudioLocator.fixed(androidStudio)
          : AndroidStudioLocator(
              () => AndroidStudio.latestValid(
                plistParser: toolDependencies.plistParser,
                toolContext: finalToolContext,
              ),
            ),
      androidWorkflow: finalAndroidWorkflow,
      appleContext: finalAppleContext,
      applicationPackageFactoryBuilder: () =>
          applicationPackageFactory ??
          FlutterApplicationPackageFactory(
            androidSdkBuilder: () => toolDependencies.androidSdkLocator.androidSdk,
            plistParserBuilder: () => toolDependencies.plistParser,
            templateLocator: finalTemplateLocator,
            toolContext: finalToolContext,
          ),
      assetBundleFactory: finalAssetBundleFactory,
      buildSystem: finalBuildSystem,
      buildTargets: finalBuildTargets,
      cocoaPodsBuilder: () =>
          cocoaPods ??
          CocoaPods(
            analytics: finalAnalytics,
            toolContext: finalToolContext,
            xcodeProjectInterpreter: toolDependencies.xcodeProjectInterpreter,
          ),
      cocoapodsValidatorBuilder: () =>
          cocoapodsValidator ?? CocoaPodsValidator(toolDependencies.cocoaPods, finalUserMessages),
      crashReporter: finalCrashReporter,
      deviceManagerBuilder: () =>
          deviceManager ??
          FlutterDeviceManager(
            analytics: finalAnalytics,
            androidBuilder: toolDependencies.androidBuilder,
            androidSdkBuilder: () => toolDependencies.androidSdkLocator.androidSdk,
            androidWorkflow: finalAndroidWorkflow,
            appleContext: finalAppleContext,
            applicationPackageFactory: toolDependencies.applicationPackageFactory,
            buildSystem: finalBuildSystem,
            buildTargets: finalBuildTargets,
            extensionArtifactManager: extensionArtifactManager,
            extensionBuildManager: extensionBuildManager,
            extensionManager: extensionManager,
            featureFlags: finalFeatureFlags,
            macOSWorkflow: finalMacOSWorkflow,
            mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
            templateRenderer: templateRenderer,
            toolContext: finalToolContext,
            webContext: finalWebContext,
            windowsWorkflow: finalWindowsWorkflow,
          ),
      devtoolsLauncher: finalDevtoolsLauncher,
      doctorBuilder: () =>
          doctor ??
          Doctor(
            analytics: finalAnalytics,
            cache: finalCache,
            clock: finalSystemClock,
            logger: finalLogger,
            validatorsProviderBuilder: ({ExtensionManager? extensionManager}) =>
                doctorValidatorsProvider ??
                DoctorValidatorsProvider.create(
                  androidContext: finalAndroidContext,
                  androidWorkflow: finalAndroidWorkflow,
                  appleContext: finalAppleContext,
                  deviceManager: toolDependencies.deviceManager,
                  extensionManager: extensionManager,
                  featureFlags: finalFeatureFlags,
                  httpClientFactory: httpClientFactory,
                  toolContext: finalToolContext,
                  webContext: finalWebContext,
                  windowsWorkflow: finalWindowsWorkflow,
                ),
          ),
      emulatorManagerBuilder: () => EmulatorManager(
        androidWorkflow: finalAndroidWorkflow,
        iosWorkflow: toolDependencies.iosWorkflow,
        javaBuilder: () => toolDependencies.javaLocator.java,
        toolContext: finalToolContext,
        xcode: toolDependencies.xcode,
        androidSdkBuilder: () => toolDependencies.androidSdkLocator.androidSdk,
        extensionManager: extensionManager,
      ),
      extensionArtifactManager: extensionArtifactManager,
      extensionBuildManager: extensionBuildManager,
      extensionCleanManager: extensionCleanManager,
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      flutterHookRunner: flutterHookRunner,
      gradleUtilsBuilder: () =>
          gradleUtils ??
          GradleUtils(
            platform: finalPlatform,
            logger: finalLogger,
            cache: finalCache,
            operatingSystemUtils: finalOS,
          ),
      iosSimulatorUtilsBuilder: () =>
          iosSimulatorUtils ??
          IOSSimulatorUtils(
            analytics: finalAnalytics,
            cocoaPods: toolDependencies.cocoaPods,
            featureFlags: finalFeatureFlags,
            mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
            plistParser: toolDependencies.plistParser,
            templateRenderer: templateRenderer,
            toolContext: finalToolContext,
            xcode: toolDependencies.xcode,
            xcodeProjectInterpreter: toolDependencies.xcodeProjectInterpreter,
          ),
      iosWorkflowBuilder: () =>
          iosWorkflow ??
          IOSWorkflow(
            featureFlags: finalFeatureFlags,
            xcode: toolDependencies.xcode,
            platform: finalPlatform,
          ),
      javaLocator: java != null
          ? JavaLocator.fixed(java)
          : JavaLocator(
              () => Java.find(
                androidStudioBuilder: () => toolDependencies.androidStudioLocator.androidStudio,
                config: finalConfig,
                fileSystem: finalFS,
                logger: finalLogger,
                platform: finalPlatform,
                processManager: finalProcessManager,
              ),
            ),
      macOSWorkflow: finalMacOSWorkflow,
      mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
      plistParserBuilder: () => finalPlistParser,
      pubBuilder: () => pub ?? Pub(featureFlags: finalFeatureFlags, toolContext: finalToolContext),
      templateLocator: finalTemplateLocator,
      templateRenderer: templateRenderer,
      toolContext: finalToolContext,
      visualStudioBuilder: visualStudio != null ? () => visualStudio : null,
      webContext: finalWebContext,
      webRunnerFactory: webRunnerFactory,
      windowsWorkflow: finalWindowsWorkflow,
      xcdeviceBuilder: () =>
          xcdevice ??
          XCDevice(
            analytics: finalAnalytics,
            cocoaPods: toolDependencies.cocoaPods,
            featureFlags: finalFeatureFlags,
            iproxy: IProxy(
              artifacts: finalArtifacts,
              logger: finalLogger,
              processManager: finalProcessManager,
              dyLdLibEntry: finalCache.dyLdLibEntry,
            ),
            mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
            plistParser: toolDependencies.plistParser,
            templateLocator: finalTemplateLocator,
            templateRenderer: templateRenderer,
            toolContext: finalToolContext,
            xcode: toolDependencies.xcode,
            xcodeProjectInterpreter: toolDependencies.xcodeProjectInterpreter,
          ),
      xcodeBuilder: () =>
          xcode ??
          Xcode(
            toolContext: finalToolContext,
            xcodeProjectInterpreter: toolDependencies.xcodeProjectInterpreter,
          ),
      xcodeProjectInterpreterBuilder: () =>
          xcodeProjectInterpreter ??
          XcodeProjectInterpreter(analytics: finalAnalytics, toolContext: finalToolContext),
    );

    return toolDependencies;
  }
}
