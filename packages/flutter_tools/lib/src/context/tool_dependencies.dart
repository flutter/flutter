// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport '../../executable.dart';
library;

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../runner.dart';
import '../android/android_builder.dart';
import '../android/android_sdk.dart';
import '../android/android_studio.dart';
import '../android/android_workflow.dart';
import '../android/application_package.dart';
import '../android/deferred_components_prebuild_validator.dart';
import '../android/gradle.dart';
import '../android/gradle_errors.dart';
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
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../bundle_builder.dart';
import '../cache.dart';
import '../commands/analyze_base.dart';
import '../commands/validate_project.dart';
import '../custom_devices/custom_device.dart';
import '../custom_devices/custom_devices_config.dart';
import '../dart/analysis.dart';
import '../dart/package_map.dart';
import '../dart/pub.dart';
import '../desktop_device.dart';
import '../devfs.dart';
import '../device.dart';
import '../devtools_launcher.dart';
import '../doctor.dart';
import '../emulator.dart';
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
import '../flutter_plugins.dart';
import '../git.dart';
import '../hook_runner.dart';
import '../ios/application_package.dart';
import '../ios/code_signing.dart';
import '../ios/core_devices.dart';
import '../ios/device_support.dart';
import '../ios/devices.dart';
import '../ios/ios_deploy.dart';
import '../ios/ios_emulators.dart';
import '../ios/ios_workflow.dart';
import '../ios/iproxy.dart';
import '../ios/mac.dart';
import '../ios/plist_parser.dart';
import '../ios/simulators.dart';
import '../ios/xcode_build_settings.dart';
import '../ios/xcodeproj.dart';
import '../linux/build_linux.dart';
import '../linux/linux_device.dart';
import '../macos/application_package.dart';
import '../macos/build_macos.dart';
import '../macos/cocoapod_utils.dart';
import '../macos/cocoapods.dart';
import '../macos/cocoapods_validator.dart';
import '../macos/macos_device.dart';
import '../macos/macos_ipad_device.dart';
import '../macos/macos_workflow.dart';
import '../macos/swift_package_manager.dart';
import '../macos/xcdevice.dart';
import '../macos/xcode.dart';
import '../mdns_discovery.dart';
import '../migrations/swift_package_manager_integration_migration.dart';
import '../native_assets.dart';
import '../persistent_tool_state.dart';
import '../pre_run_validator.dart';
import '../project.dart';
import '../project_validator.dart';
import '../reporting/analytics_provider.dart';
import '../reporting/crash_reporting.dart';
import '../reporting/unified_analytics.dart';
import '../resident_runner.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart';
import '../runner/local_engine.dart';
import '../runner/target_devices.dart';
import '../template.dart';
import '../test/coverage_collector.dart';
import '../test/flutter_platform.dart';
import '../test/flutter_tester_device.dart';
import '../test/flutter_web_platform.dart';
import '../test/font_config_manager.dart';
import '../test/integration_test_device.dart';
import '../test/runner.dart';
import '../test/test_compiler.dart';
import '../test/test_golden_comparator.dart';
import '../test/web_test_compiler.dart';
import '../tester/flutter_tester.dart';
import '../version.dart';
import '../web/compile.dart';
import '../web/web_runner.dart';
import '../widget_preview/lsp_preview_detector.dart';
import '../windows/application_package.dart';
import '../windows/build_windows.dart';
import '../windows/visual_studio.dart';
import '../windows/windows_device.dart';
import '../windows/windows_workflow.dart';
import 'android_context.dart';
import 'apple_context.dart';
import 'tool_context.dart';

/// The root of the Flutter tool's dependency graph.
///
/// [ToolDependencies.bootstrap] is called once per tool invocation, before any
/// command runs, and constructs the tool's long-lived services in dependency
/// order. The result holds the [ToolContext], the platform-specific
/// [AndroidContext] and [AppleContext], and services that don't belong to a
/// single context (such as [Analytics], [BuildSystem], [Doctor], and
/// [FeatureFlags]).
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
        AnalysisServerContext,
        AnalyzeBaseContext,
        AnalyticsProvider,
        AndroidApkContext,
        AndroidBuilderProvider,
        AndroidGradleBuilderContext,
        AndroidProjectToolingContext,
        AndroidSdkContext,
        AndroidSdkProvider,
        AndroidStudioContext,
        AndroidStudioProvider,
        AndroidWorkflowProvider,
        ApplicationPackageFactoryProvider,
        ArtifactsProvider,
        BotDetectorProvider,
        BuildAssetsContext,
        BuildDirectoryContext,
        BuildIOSContext,
        BuildLinuxContext,
        BuildMacosContext,
        BuildSystemProvider,
        BuildTargetsProvider,
        BuildWindowsContext,
        BundleBuilderContext,
        CacheProvider,
        CocoaPodsContext,
        CocoaPodsProvider,
        CocoaPodsValidatorProvider,
        CodeSigningContext,
        ConfigProvider,
        CoverageCollectorContext,
        CrashReporterProvider,
        CustomDeviceContext,
        CustomDevicesConfigProvider,
        CustomDevicesContext,
        DeferredComponentsPrebuildValidatorContext,
        DesktopDeviceContext,
        DevFSContext,
        DeviceManagerProvider,
        DeviceSupportContext,
        DevtoolsLauncherProvider,
        DoctorProvider,
        DoctorValidatorsContext,
        EmulatorManagerContext,
        EmulatorManagerProvider,
        ExtensionManagerProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FileSystemUtilsProvider,
        FlutterApplicationPackageFactoryContext,
        FlutterCommandContext,
        FlutterCommandRunnerContext,
        FlutterDeviceContext,
        FlutterPlatformContext,
        FlutterPluginsContext,
        FlutterProjectFactoryProvider,
        FlutterTestRunnerContext,
        FlutterTesterDeviceContext,
        FlutterTesterTestDeviceContext,
        FlutterVersionProvider,
        FlutterWebPlatformContext,
        FontConfigManagerContext,
        FuchsiaTesterContext,
        GitProvider,
        GradleErrorHandlerContext,
        GradleUtilsProvider,
        IOSAppContext,
        IOSCoreDeviceControlContext,
        IOSCoreDeviceLauncherContext,
        IOSDeployContext,
        IOSDeviceContext,
        IOSEmulatorContext,
        IOSEmulatorsContext,
        IOSSimulatorUtilsProvider,
        IOSWorkflowProvider,
        IntegrationTestTestDeviceContext,
        IosProjectToolingContext,
        JavaProvider,
        LinuxDeviceContext,
        LocalEngineArtifactsContext,
        LocalEngineLocatorProvider,
        LoggerProvider,
        LspPreviewDetectorContext,
        MDnsVmServiceDiscoveryProvider,
        MacOSAppContext,
        MacOSDesignedForIPadDeviceContext,
        MacOSDesignedForIPadDevicesContext,
        MacOSDeviceContext,
        NativeAssetsBuilderProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        PackageConfigContext,
        PlatformProvider,
        PlistParserProvider,
        PreRunValidatorProvider,
        ProcessInfoProvider,
        ProcessManagerProvider,
        ProcessPodsContext,
        ProcessUtilsProvider,
        ProjectToolingContext,
        ProjectValidatorContext,
        PubProvider,
        RemoveExtendedAttributesContext,
        RunToolContext,
        ShutdownHooksProvider,
        SignalsProvider,
        StdioProvider,
        SwiftPackageManagerContext,
        SwiftPackageManagerIntegrationMigrationContext,
        SystemClockProvider,
        TargetDevicesContext,
        TemplatePathProviderProvider,
        TemplateRendererProvider,
        TerminalProvider,
        TestCompilerContext,
        TestGoldenComparatorContext,
        UserMessagesProvider,
        ValidateProjectContext,
        VisualStudioContext,
        VisualStudioProvider,
        WebAssetServerContext,
        WebCompileContext,
        WebTestCompilerContext,
        WindowsAppContext,
        WindowsBuildDirectoryContext,
        WindowsDeviceContext,
        WindowsWorkflowProvider,
        WriteBundleContext,
        XcodeBuildSettingsContext,
        XcodeContext,
        XcodeProjectInterpreterContext,
        XcodeProjectInterpreterProvider,
        XcodeProvider {
  ToolDependencies({
    required this.analytics,
    required this._androidBuilderBuilder,
    required this.androidContext,
    required this.androidWorkflow,
    required this.appleContext,
    required this._applicationPackageFactoryBuilder,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this.crashReporter,
    required this._deviceManagerBuilder,
    required this.devtoolsLauncher,
    required this.doctor,
    required this._emulatorManagerBuilder,
    required this.extensionBuildManager,
    required this.extensionCleanManager,
    required this.extensionManager,
    required this.featureFlags,
    required this.macOSWorkflow,
    required this.mdnsVmServiceDiscovery,
    required this._pubBuilder,
    required this.templatePathProvider,
    required this.templateRenderer,
    required this.toolContext,
    required this.windowsWorkflow,
    this.flutterHookRunner,
    this._visualStudioBuilder,
    this.webRunnerFactory,
  });

  /// Creates a [ToolDependencies] view delegating all fields and lazy getters
  /// to [other] without eagerly evaluating any lazy services.
  @protected
  ToolDependencies.from(ToolDependencies other)
    : analytics = other.analytics,
      _androidBuilderBuilder = (() => other.androidBuilder),
      androidContext = other.androidContext,
      androidWorkflow = other.androidWorkflow,
      appleContext = other.appleContext,
      _applicationPackageFactoryBuilder = (() => other.applicationPackageFactory),
      assetBundleFactory = other.assetBundleFactory,
      buildSystem = other.buildSystem,
      buildTargets = other.buildTargets,
      crashReporter = other.crashReporter,
      _deviceManagerBuilder = (() => other.deviceManager),
      devtoolsLauncher = other.devtoolsLauncher,
      doctor = other.doctor,
      _emulatorManagerBuilder = (() => other.emulatorManager),
      extensionBuildManager = other.extensionBuildManager,
      extensionCleanManager = other.extensionCleanManager,
      extensionManager = other.extensionManager,
      featureFlags = other.featureFlags,
      flutterHookRunner = other.flutterHookRunner,
      macOSWorkflow = other.macOSWorkflow,
      mdnsVmServiceDiscovery = other.mdnsVmServiceDiscovery,
      _pubBuilder = (() => other.pub),
      templatePathProvider = other.templatePathProvider,
      templateRenderer = other.templateRenderer,
      toolContext = other.toolContext,
      _visualStudioBuilder = (() => other.visualStudio),
      webRunnerFactory = other.webRunnerFactory,
      windowsWorkflow = other.windowsWorkflow;

  /// Telemetry and analytics reporter for command and feature usage.
  @override
  final Analytics analytics;

  final AndroidBuilder Function() _androidBuilderBuilder;

  /// Builder for Android APK, AAR, and App Bundle artifacts.
  @override
  late final AndroidBuilder androidBuilder = _androidBuilderBuilder();

  /// Sub-context containing Android-specific platform services.
  final AndroidContext androidContext;

  /// Evaluates host readiness and toolchain requirements for Android workflows.
  @override
  final AndroidWorkflow androidWorkflow;

  /// Sub-context containing Apple platform services.
  final AppleContext appleContext;

  final ApplicationPackageFactory Function() _applicationPackageFactoryBuilder;

  /// Factory for creating target-platform [ApplicationPackage] instances.
  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactoryBuilder();

  /// Factory for creating [AssetBundle] instances.
  final AssetBundleFactory assetBundleFactory;

  /// High-performance compilation and build pipeline orchestrator.
  @override
  final BuildSystem buildSystem;

  /// Factory interface for constructing compile and bundle build targets.
  @override
  final BuildTargets buildTargets;

  /// Captures and submits unhandled tool crash reports and stack traces.
  @override
  final CrashReporter crashReporter;

  final DeviceManager Function() _deviceManagerBuilder;

  /// Manager for discovering and filtering connected target devices.
  @override
  late final DeviceManager deviceManager = _deviceManagerBuilder();

  /// Launcher for the Dart DevTools debugger and analysis server.
  @override
  final DevtoolsLauncher devtoolsLauncher;

  /// System health diagnostics and toolchain validator.
  @override
  final Doctor doctor;

  final EmulatorManager Function() _emulatorManagerBuilder;

  /// Manager for discovering, launching, and creating emulators.
  @override
  late final EmulatorManager emulatorManager = _emulatorManagerBuilder();

  /// Manager for querying custom build targets and executing builds via tool extensions.
  final ExtensionBuildManager extensionBuildManager;

  /// Manager for delegating project-specific clean operations to tool extensions.
  final ExtensionCleanManager extensionCleanManager;

  /// Manager for discovering and communicating with active tool extensions.
  @override
  final ExtensionManager extensionManager;

  /// Feature flags that govern tool capabilities and rollouts.
  @override
  final FeatureFlags featureFlags;

  /// Runner for Dart build and link hooks when supported by the embedder.
  final FlutterHookRunner? flutterHookRunner;

  /// Evaluates host readiness and toolchain requirements for macOS workflows.
  final MacOSWorkflow macOSWorkflow;

  /// mDNS discovery service for locating Dart VM Service instances on local networks.
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;

  final Pub Function() _pubBuilder;

  /// Interface for interacting with the `pub` package manager.
  @override
  late final Pub pub = _pubBuilder();

  /// Resolves filesystem paths for Flutter project templates and template images.
  @override
  final TemplatePathProvider templatePathProvider;

  /// Renderer for mustache project and platform templates.
  @override
  final TemplateRenderer templateRenderer;

  /// Core container holding host environment and SDK configuration dependencies.
  final ToolContext toolContext;

  final VisualStudio Function()? _visualStudioBuilder;

  /// Discovers and inspects local Visual Studio installations on Windows.
  @override
  late final VisualStudio visualStudio =
      _visualStudioBuilder?.call() ?? VisualStudio(context: this);

  /// Factory for creating web resident runners when supported by the embedder.
  final WebRunnerFactory? webRunnerFactory;

  /// Evaluates host readiness and toolchain requirements for Windows workflows.
  @override
  final WindowsWorkflow windowsWorkflow;

  @override
  AndroidSdk? get androidSdk => androidContext.androidSdk;

  @override
  AndroidStudio? get androidStudio => androidContext.androidStudio;

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  BotDetector get botDetector => toolContext.botDetector;

  @override
  Cache get cache => toolContext.cache;

  @override
  CocoaPods get cocoaPods => appleContext.cocoaPods;

  @override
  CocoaPodsValidator get cocoapodsValidator => appleContext.cocoapodsValidator;

  @override
  Config get config => toolContext.config;

  @override
  CustomDevicesConfig get customDevicesConfig => toolContext.customDevicesConfig;

  @override
  FileSystemUtils get fileSystemUtils => toolContext.fileSystemUtils;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Git get git => toolContext.git;

  @override
  GradleUtils get gradleUtils => androidContext.gradleUtils;

  @override
  IOSSimulatorUtils get iosSimulatorUtils => appleContext.iosSimulatorUtils;

  @override
  IOSWorkflow get iosWorkflow => appleContext.iosWorkflow;

  @override
  Java? get java => androidContext.java;

  @override
  LocalEngineLocator get localEngineLocator => toolContext.localEngineLocator;

  @override
  Logger get logger => toolContext.logger;

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => toolContext.nativeAssetsBuilder;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;

  @override
  Platform get platform => toolContext.platform;

  @override
  PlistParser get plistParser => appleContext.plistParser;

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

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  Signals get signals => toolContext.signals;

  @override
  Stdio get stdio => toolContext.stdio;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  AnsiTerminal get terminal => toolContext.terminal;

  @override
  UserMessages get userMessages => toolContext.userMessages;

  @override
  Xcode get xcode => appleContext.xcode;

  @override
  XcodeProjectInterpreter get xcodeProjectInterpreter => appleContext.xcodeProjectInterpreter;

  /// Bootstraps the dependency graph and constructs all three contexts.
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
    TemplatePathProvider? templatePathProvider,
    AnsiTerminal? terminal,
    UserMessages? userMessages,
    VisualStudio? visualStudio,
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

    late final ToolDependencies toolDependencies;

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

    final TemplatePathProvider finalTemplatePathProvider =
        templatePathProvider ?? TemplatePathProvider(flutterRoot: finalFlutterRoot);

    // FeatureFlags depends on FlutterVersion, which depends on Cache, which
    // depends on FlutterProjectFactory. The project factory resolves feature
    // flags lazily to break this cycle.
    late final FeatureFlags finalFeatureFlags;

    late final PlistParser finalPlistParser =
        plistParser ??
        PlistParser(fileSystem: finalFS, processManager: finalProcessManager, logger: finalLogger);

    late final ToolContext finalToolContext;

    late final XcodeProjectInterpreter finalXcodeProjectInterpreter =
        xcodeProjectInterpreter ?? XcodeProjectInterpreter(context: toolDependencies);

    late final Xcode finalXcode = xcode ?? Xcode(context: toolDependencies);

    final FlutterProjectFactory finalProjectFactory =
        projectFactory ??
        FlutterProjectFactory(
          config: finalConfig,
          featureFlagsBuilder: () => finalFeatureFlags,
          fileSystem: finalFS,
          logger: finalLogger,
          plistParser: finalPlistParser,
          xcodeBuilder: () => finalXcode,
          xcodeProjectInterpreterBuilder: () => finalXcodeProjectInterpreter,
        );

    final finalOS = OperatingSystemUtils(
      fileSystem: finalFS,
      logger: finalLogger,
      platform: finalPlatform,
      processManager: finalProcessManager,
    );

    late final Artifacts finalArtifacts;
    late final Pub finalPub;

    final Cache finalCache =
        cache ??
        FlutterCache(
          flutterRoot: finalFlutterRoot,
          fileSystem: finalFS,
          isLocalEngineBuilder: () => finalArtifacts.localEngineInfo != null,
          logger: finalLogger,
          platform: finalPlatform,
          osUtils: finalOS,
          projectFactory: finalProjectFactory,
          pub: () => finalPub,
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

    finalToolContext = ToolContext(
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

    finalPub = pub ?? Pub(featureFlags: finalFeatureFlags, toolContext: finalToolContext);

    // 11. AppleContext Dependencies
    late final CocoaPods finalCocoaPods = cocoaPods ?? CocoaPods(context: toolDependencies);

    late final CocoaPodsValidator finalCocoapodsValidator =
        cocoapodsValidator ?? CocoaPodsValidator(finalCocoaPods, finalUserMessages);

    late final XCDevice finalXCDevice =
        xcdevice ??
        XCDevice(
          analytics: finalAnalytics,
          cocoaPods: finalCocoaPods,
          featureFlags: finalFeatureFlags,
          iproxy: IProxy(
            artifacts: finalArtifacts,
            logger: finalLogger,
            processManager: finalProcessManager,
            dyLdLibEntry: finalCache.dyLdLibEntry,
          ),
          mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
          plistParser: finalPlistParser,
          templatePathProvider: finalTemplatePathProvider,
          templateRenderer: templateRenderer,
          toolContext: finalToolContext,
          xcode: finalXcode,
          xcodeProjectInterpreter: finalXcodeProjectInterpreter,
        );

    late final IOSWorkflow finalIOSWorkflow =
        iosWorkflow ??
        IOSWorkflow(featureFlags: finalFeatureFlags, xcode: finalXcode, platform: finalPlatform);

    late final IOSSimulatorUtils finalIOSSimulatorUtils =
        iosSimulatorUtils ??
        IOSSimulatorUtils(
          analytics: finalAnalytics,
          cocoaPods: finalCocoaPods,
          featureFlags: finalFeatureFlags,
          mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
          plistParser: finalPlistParser,
          templateRenderer: templateRenderer,
          toolContext: finalToolContext,
          xcode: finalXcode,
          xcodeProjectInterpreter: finalXcodeProjectInterpreter,
        );

    // 12. AndroidContext Dependencies
    final AndroidSdk? Function() finalAndroidSdkBuilder = androidSdk != null
        ? () => androidSdk
        : () => AndroidSdk.locateAndroidSdk(context: toolDependencies);

    final AndroidStudio? Function() finalAndroidStudioBuilder = androidStudio != null
        ? () => androidStudio
        : () => AndroidStudio.latestValid(plistParser: finalPlistParser, context: toolDependencies);

    late final AndroidContext finalAndroidContext;

    final Java? Function() finalJavaBuilder = java != null
        ? () => java
        : () => Java.find(
            androidStudioBuilder: () => finalAndroidContext.androidStudio,
            config: finalConfig,
            fileSystem: finalFS,
            logger: finalLogger,
            platform: finalPlatform,
            processManager: finalProcessManager,
          );

    final GradleUtils Function() finalGradleUtilsBuilder = gradleUtils != null
        ? () => gradleUtils
        : () => GradleUtils(
            platform: finalPlatform,
            logger: finalLogger,
            cache: finalCache,
            operatingSystemUtils: finalOS,
          );

    finalAndroidContext = AndroidContext(
      androidSdkBuilder: finalAndroidSdkBuilder,
      androidStudioBuilder: finalAndroidStudioBuilder,
      gradleUtilsBuilder: finalGradleUtilsBuilder,
      javaBuilder: finalJavaBuilder,
    );

    // 13. EmulatorManager and DeviceManager Dependencies
    final finalAndroidWorkflow = AndroidWorkflow(
      androidSdkBuilder: () => finalAndroidContext.androidSdk,
      featureFlags: finalFeatureFlags,
    );

    late final finalEmulatorManager = EmulatorManager(
      androidWorkflow: finalAndroidWorkflow,
      iosWorkflow: finalIOSWorkflow,
      javaBuilder: () => finalAndroidContext.java,
      context: toolDependencies,
      xcode: finalXcode,
      androidSdkBuilder: () => finalAndroidContext.androidSdk,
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
      hostPlatform: finalOS.hostPlatform,
      logger: finalLogger,
    );
    finalShutdownHooks.addShutdownHook(extensionManager.dispose);

    final appleContext = AppleContext(
      cocoaPodsBuilder: () => finalCocoaPods,
      cocoapodsValidatorBuilder: () => finalCocoapodsValidator,
      iosSimulatorUtilsBuilder: () => finalIOSSimulatorUtils,
      iosWorkflowBuilder: () => finalIOSWorkflow,
      plistParserBuilder: () => finalPlistParser,
      xcdeviceBuilder: () => finalXCDevice,
      xcodeBuilder: () => finalXcode,
      xcodeProjectInterpreterBuilder: () => finalXcodeProjectInterpreter,
    );

    late final AndroidBuilder finalAndroidBuilder =
        androidBuilder ?? AndroidGradleBuilder(context: toolDependencies);

    late final ApplicationPackageFactory finalApplicationPackageFactory =
        applicationPackageFactory ??
        FlutterApplicationPackageFactory(
          androidSdkBuilder: () => finalAndroidContext.androidSdk,
          context: toolDependencies,
          plistParserBuilder: () => appleContext.plistParser,
          templatePathProvider: finalTemplatePathProvider,
        );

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

    late final DeviceManager finalDeviceManager =
        deviceManager ??
        FlutterDeviceManager(
          analytics: finalAnalytics,
          androidBuilder: finalAndroidBuilder,
          androidSdkBuilder: () => finalAndroidContext.androidSdk,
          androidWorkflow: finalAndroidWorkflow,
          appleContext: appleContext,
          applicationPackageFactory: finalApplicationPackageFactory,
          buildSystem: finalBuildSystem,
          buildTargets: finalBuildTargets,
          extensionBuildManager: extensionBuildManager,
          extensionManager: extensionManager,
          featureFlags: finalFeatureFlags,
          macOSWorkflow: finalMacOSWorkflow,
          mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
          templateRenderer: templateRenderer,
          toolContext: finalToolContext,
          windowsWorkflow: finalWindowsWorkflow,
        );

    // 14. Doctor
    final Doctor finalDoctor =
        doctor ??
        Doctor(
          analytics: finalAnalytics,
          cache: finalCache,
          clock: finalSystemClock,
          logger: finalLogger,
          validatorsProviderBuilder: ({ExtensionManager? extensionManager}) =>
              doctorValidatorsProvider ??
              DoctorValidatorsProvider.create(
                context: toolDependencies,
                deviceManager: finalDeviceManager,
                extensionManager: extensionManager,
                httpClientFactory: httpClientFactory,
              ),
        );

    return toolDependencies = ToolDependencies(
      analytics: finalAnalytics,
      androidBuilderBuilder: () => finalAndroidBuilder,
      androidContext: finalAndroidContext,
      androidWorkflow: finalAndroidWorkflow,
      appleContext: appleContext,
      applicationPackageFactoryBuilder: () => finalApplicationPackageFactory,
      assetBundleFactory: finalAssetBundleFactory,
      buildSystem: finalBuildSystem,
      buildTargets: finalBuildTargets,
      crashReporter: finalCrashReporter,
      deviceManagerBuilder: () => finalDeviceManager,
      devtoolsLauncher: finalDevtoolsLauncher,
      doctor: finalDoctor,
      emulatorManagerBuilder: () => finalEmulatorManager,
      extensionBuildManager: extensionBuildManager,
      extensionCleanManager: extensionCleanManager,
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      flutterHookRunner: flutterHookRunner,
      macOSWorkflow: finalMacOSWorkflow,
      mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
      pubBuilder: () => finalPub,
      templatePathProvider: finalTemplatePathProvider,
      templateRenderer: templateRenderer,
      toolContext: finalToolContext,
      visualStudioBuilder: visualStudio != null ? () => visualStudio : null,
      webRunnerFactory: webRunnerFactory,
      windowsWorkflow: finalWindowsWorkflow,
    );
  }
}
