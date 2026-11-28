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
import '../drive/drive_service.dart';
import '../drive/web_driver_service.dart';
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

/// The root of the Flutter tool's dependency graph.
///
/// [ToolDependencies.bootstrap] is called once per tool invocation, before any
/// command runs, and constructs the tool's long-lived services in dependency
/// order.
///
/// [ToolDependencies] implements the narrow service `*Context` and `*Provider`
/// interfaces used across `lib/src/`, and is only passed at the composition
/// root: [generateCommands] (via [ExecutableToolDependencies]) passes each
/// command only the narrow command context it requires. Passing
/// [ToolDependencies] itself into commands or services would expose the whole
/// graph to every component and turn it into a service locator.
class ToolDependencies
    implements
        AnalysisServerContext,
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
        AssetBundleFactoryProvider,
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
        DriverServiceContext,
        EmulatorManagerContext,
        EmulatorManagerProvider,
        ExtensionBuildManagerProvider,
        ExtensionCleanManagerProvider,
        ExtensionManagerProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FileSystemUtilsProvider,
        FlutterApplicationPackageFactoryContext,
        FlutterCommandContext,
        FlutterCommandRunnerContext,
        FlutterDeviceContext,
        FlutterDeviceManagerContext,
        FlutterDriverServiceContext,
        FlutterHookRunnerProvider,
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
        IOSSimulatorUtilsContext,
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
        MacOSWorkflowProvider,
        NativeAssetsBuilderProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        PackageConfigContext,
        PersistentToolStateProvider,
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
        PubServiceContext,
        RemoveExtendedAttributesContext,
        ResidentRunnerContext,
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
        TestCompilerNativeAssetsContext,
        TestGoldenComparatorContext,
        UserMessagesProvider,
        VisualStudioContext,
        VisualStudioProvider,
        WebAssetServerContext,
        WebCompileContext,
        WebDevFSContext,
        WebDriverServiceContext,
        WebRunnerContext,
        WebRunnerFactoryProvider,
        WebTestCompilerContext,
        WindowsAppContext,
        WindowsBuildDirectoryContext,
        WindowsDeviceContext,
        WindowsWorkflowProvider,
        WriteBundleContext,
        XCDeviceContext,
        XCDeviceProvider,
        XcodeBuildSettingsContext,
        XcodeContext,
        XcodeProjectInterpreterContext,
        XcodeProjectInterpreterProvider,
        XcodeProvider {
  ToolDependencies({
    required this.analytics,
    required this._androidBuilderBuilder,
    required this._androidSdkBuilder,
    required this._androidStudioBuilder,
    required this.androidWorkflow,
    required this._applicationPackageFactoryBuilder,
    required this.artifacts,
    required this.assetBundleFactory,
    required this.botDetector,
    required this.buildSystem,
    required this.buildTargets,
    required this.cache,
    required this._cocoaPodsBuilder,
    required this._cocoapodsValidatorBuilder,
    required this.config,
    required this.crashReporter,
    required this.customDevicesConfig,
    required this._deviceManagerBuilder,
    required this.devtoolsLauncher,
    required this.doctor,
    required this._emulatorManagerBuilder,
    required this.extensionBuildManager,
    required this.extensionCleanManager,
    required this.extensionManager,
    required this.featureFlags,
    required this.flutterVersion,
    required this.fs,
    required this.git,
    required this._gradleUtilsBuilder,
    required this._iosSimulatorUtilsBuilder,
    required this._iosWorkflowBuilder,
    required this._javaBuilder,
    required this.localEngineLocator,
    required this.logger,
    required this.macOSWorkflow,
    required this.mdnsVmServiceDiscovery,
    required this.os,
    required this.outputPreferences,
    required this.persistentToolState,
    required this.platform,
    required this._plistParserBuilder,
    required this.preRunValidator,
    required this.processInfo,
    required this.processManager,
    required this.processUtils,
    required this.projectFactory,
    required this._pubBuilder,
    required this.shutdownHooks,
    required this.signals,
    required this.stdio,
    required this.systemClock,
    required this.templatePathProvider,
    required this.templateRenderer,
    required this.terminal,
    required this.userMessages,
    required this.windowsWorkflow,
    required this._xcdeviceBuilder,
    required this._xcodeBuilder,
    required this._xcodeProjectInterpreterBuilder,
    this.flutterHookRunner,
    this.nativeAssetsBuilder,
    this._visualStudioBuilder,
    this.webRunnerFactory,
  });

  /// Creates a [ToolDependencies] view delegating all fields and lazy getters
  /// to [other] without eagerly evaluating any lazy services.
  @protected
  ToolDependencies.from(ToolDependencies other)
    : analytics = other.analytics,
      _androidBuilderBuilder = (() => other.androidBuilder),
      _androidSdkBuilder = (() => other.androidSdk),
      _androidStudioBuilder = (() => other.androidStudio),
      androidWorkflow = other.androidWorkflow,
      _applicationPackageFactoryBuilder = (() => other.applicationPackageFactory),
      artifacts = other.artifacts,
      assetBundleFactory = other.assetBundleFactory,
      botDetector = other.botDetector,
      buildSystem = other.buildSystem,
      buildTargets = other.buildTargets,
      cache = other.cache,
      _cocoaPodsBuilder = (() => other.cocoaPods),
      _cocoapodsValidatorBuilder = (() => other.cocoapodsValidator),
      config = other.config,
      crashReporter = other.crashReporter,
      customDevicesConfig = other.customDevicesConfig,
      _deviceManagerBuilder = (() => other.deviceManager),
      devtoolsLauncher = other.devtoolsLauncher,
      doctor = other.doctor,
      _emulatorManagerBuilder = (() => other.emulatorManager),
      extensionBuildManager = other.extensionBuildManager,
      extensionCleanManager = other.extensionCleanManager,
      extensionManager = other.extensionManager,
      featureFlags = other.featureFlags,
      flutterHookRunner = other.flutterHookRunner,
      flutterVersion = other.flutterVersion,
      fs = other.fs,
      git = other.git,
      _gradleUtilsBuilder = (() => other.gradleUtils),
      _iosSimulatorUtilsBuilder = (() => other.iosSimulatorUtils),
      _iosWorkflowBuilder = (() => other.iosWorkflow),
      _javaBuilder = (() => other.java),
      localEngineLocator = other.localEngineLocator,
      logger = other.logger,
      macOSWorkflow = other.macOSWorkflow,
      mdnsVmServiceDiscovery = other.mdnsVmServiceDiscovery,
      nativeAssetsBuilder = other.nativeAssetsBuilder,
      os = other.os,
      outputPreferences = other.outputPreferences,
      persistentToolState = other.persistentToolState,
      platform = other.platform,
      _plistParserBuilder = (() => other.plistParser),
      preRunValidator = other.preRunValidator,
      processInfo = other.processInfo,
      processManager = other.processManager,
      processUtils = other.processUtils,
      projectFactory = other.projectFactory,
      _pubBuilder = (() => other.pub),
      shutdownHooks = other.shutdownHooks,
      signals = other.signals,
      stdio = other.stdio,
      systemClock = other.systemClock,
      templatePathProvider = other.templatePathProvider,
      templateRenderer = other.templateRenderer,
      terminal = other.terminal,
      userMessages = other.userMessages,
      _visualStudioBuilder = (() => other.visualStudio),
      webRunnerFactory = other.webRunnerFactory,
      windowsWorkflow = other.windowsWorkflow,
      _xcdeviceBuilder = (() => other.xcdevice),
      _xcodeBuilder = (() => other.xcode),
      _xcodeProjectInterpreterBuilder = (() => other.xcodeProjectInterpreter);

  final AndroidBuilder Function() _androidBuilderBuilder;
  final AndroidSdk? Function() _androidSdkBuilder;
  final AndroidStudio? Function() _androidStudioBuilder;
  final ApplicationPackageFactory Function() _applicationPackageFactoryBuilder;
  final CocoaPods Function() _cocoaPodsBuilder;
  final CocoaPodsValidator Function() _cocoapodsValidatorBuilder;
  final DeviceManager Function() _deviceManagerBuilder;
  final EmulatorManager Function() _emulatorManagerBuilder;
  final GradleUtils Function() _gradleUtilsBuilder;
  final IOSSimulatorUtils Function() _iosSimulatorUtilsBuilder;
  final IOSWorkflow Function() _iosWorkflowBuilder;
  final Java? Function() _javaBuilder;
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

  /// Discovers and interacts with the local Android SDK installation.
  @override
  late final AndroidSdk? androidSdk = _androidSdkBuilder();

  /// Discovers and inspects local Android Studio installations.
  @override
  late final AndroidStudio? androidStudio = _androidStudioBuilder();

  /// Evaluates host readiness and toolchain requirements for Android workflows.
  @override
  final AndroidWorkflow androidWorkflow;

  /// Factory for creating target-platform [ApplicationPackage] instances.
  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactoryBuilder();

  /// Locates engine and SDK build artifacts.
  @override
  final Artifacts artifacts;

  /// Factory for creating [AssetBundle] instances.
  @override
  final AssetBundleFactory assetBundleFactory;

  /// Detects whether the tool is running in a CI/bot environment.
  @override
  final BotDetector botDetector;

  /// High-performance compilation and build pipeline orchestrator.
  @override
  final BuildSystem buildSystem;

  /// Factory interface for constructing compile and bundle build targets.
  @override
  final BuildTargets buildTargets;

  /// Manages downloaded engine artifacts and SDK caches.
  @override
  final Cache cache;

  /// Wrapper for invoking CocoaPods on macOS hosts.
  @override
  late final CocoaPods cocoaPods = _cocoaPodsBuilder();

  /// Validates the local CocoaPods installation for `flutter doctor`.
  @override
  late final CocoaPodsValidator cocoapodsValidator = _cocoapodsValidatorBuilder();

  /// Persistent user configuration store for `flutter config`.
  @override
  final Config config;

  /// Captures and submits unhandled tool crash reports and stack traces.
  @override
  final CrashReporter crashReporter;

  /// Persistent configuration for user-defined custom devices.
  @override
  final CustomDevicesConfig customDevicesConfig;

  /// Manager for discovering and filtering connected target devices.
  @override
  late final DeviceManager deviceManager = _deviceManagerBuilder();

  /// Launcher for the Dart DevTools debugger and analysis server.
  @override
  final DevtoolsLauncher devtoolsLauncher;

  /// System health diagnostics and toolchain validator.
  @override
  final Doctor doctor;

  /// Manager for discovering, launching, and creating emulators.
  @override
  late final EmulatorManager emulatorManager = _emulatorManagerBuilder();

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

  /// Helper utilities for filesystem operations.
  @override
  FileSystemUtils get fileSystemUtils => FileSystemUtils(fileSystem: fs, platform: platform);

  /// Runner for Dart build and link hooks when supported by the embedder.
  @override
  final FlutterHookRunner? flutterHookRunner;

  /// Current Flutter SDK version and channel metadata.
  @override
  final FlutterVersion flutterVersion;

  /// Host filesystem abstraction.
  @override
  final FileSystem fs;

  /// Wrapper for invoking the local `git` executable.
  @override
  final Git git;

  /// Utilities for locating and invoking Gradle in Android projects.
  @override
  late final GradleUtils gradleUtils = _gradleUtilsBuilder();

  /// Discovers and manages iOS simulators.
  @override
  late final IOSSimulatorUtils iosSimulatorUtils = _iosSimulatorUtilsBuilder();

  /// Evaluates host readiness and toolchain requirements for iOS workflows.
  @override
  late final IOSWorkflow iosWorkflow = _iosWorkflowBuilder();

  /// Discovers and inspects the local Java JDK installation.
  @override
  late final Java? java = _javaBuilder();

  /// Locates local Flutter engine build outputs when `--local-engine` is used.
  @override
  final LocalEngineLocator localEngineLocator;

  /// Primary logger for CLI status, trace, and error output.
  @override
  final Logger logger;

  /// Evaluates host readiness and toolchain requirements for macOS workflows.
  @override
  final MacOSWorkflow macOSWorkflow;

  /// mDNS discovery service for locating Dart VM Service instances on local networks.
  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;

  /// Native assets builder for `flutter test` when supported by the embedder.
  @override
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder;

  /// Host operating system utilities.
  @override
  final OperatingSystemUtils os;

  /// Formatting preferences for CLI output (wrapping, color).
  @override
  final OutputPreferences outputPreferences;

  /// Persistent state stored across CLI invocations.
  @override
  final PersistentToolState persistentToolState;

  /// Host platform metadata and environment variables.
  @override
  final Platform platform;

  /// Parser for Apple property list (`.plist`) files.
  @override
  late final PlistParser plistParser = _plistParserBuilder();

  /// Validates the Flutter SDK installation before running commands.
  @override
  final PreRunValidator preRunValidator;

  /// Inspects host process memory and CPU metrics.
  @override
  final ProcessInfo processInfo;

  /// Spawns and manages host subprocesses.
  @override
  final ProcessManager processManager;

  /// High-level helper utilities wrapping [processManager].
  @override
  final ProcessUtils processUtils;

  /// Factory for loading [FlutterProject] instances from directories.
  @override
  final FlutterProjectFactory projectFactory;

  /// Interface for interacting with the `pub` package manager.
  @override
  late final Pub pub = _pubBuilder();

  /// Registry of cleanup callbacks executed before tool exit.
  @override
  final ShutdownHooks shutdownHooks;

  /// OS signal handler abstraction.
  @override
  final Signals signals;

  /// Standard I/O streams abstraction.
  @override
  final Stdio stdio;

  /// System clock for timestamps and timing measurements.
  @override
  final SystemClock systemClock;

  /// Resolves filesystem paths for Flutter project templates and template images.
  @override
  final TemplatePathProvider templatePathProvider;

  /// Renderer for mustache project and platform templates.
  @override
  final TemplateRenderer templateRenderer;

  /// Interactive ANSI terminal abstraction.
  @override
  final AnsiTerminal terminal;

  /// Localized/standardized user-facing diagnostic messages.
  @override
  final UserMessages userMessages;

  /// Discovers and inspects local Visual Studio installations on Windows.
  @override
  late final VisualStudio visualStudio =
      _visualStudioBuilder?.call() ?? VisualStudio(context: this);

  /// Factory for creating web resident runners when supported by the embedder.
  @override
  final WebRunnerFactory? webRunnerFactory;

  /// Evaluates host readiness and toolchain requirements for Windows workflows.
  @override
  final WindowsWorkflow windowsWorkflow;

  /// Wrapper for `xcrun xcdevice` to discover connected Apple devices.
  @override
  late final XCDevice xcdevice = _xcdeviceBuilder();

  /// Wrapper for interacting with the local Xcode installation.
  @override
  late final Xcode xcode = _xcodeBuilder();

  /// Inspects Xcode versions and build settings.
  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter = _xcodeProjectInterpreterBuilder();

  /// Returns a copy of these dependencies with [fs] and/or [logger] replaced.
  ToolDependencies copyWith({FileSystem? fs, Logger? logger}) {
    return ToolDependencies(
      analytics: analytics,
      androidBuilderBuilder: () => androidBuilder,
      androidSdkBuilder: () => androidSdk,
      androidStudioBuilder: () => androidStudio,
      androidWorkflow: androidWorkflow,
      applicationPackageFactoryBuilder: () => applicationPackageFactory,
      artifacts: artifacts,
      assetBundleFactory: assetBundleFactory,
      botDetector: botDetector,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      cache: cache,
      cocoaPodsBuilder: () => cocoaPods,
      cocoapodsValidatorBuilder: () => cocoapodsValidator,
      config: config,
      crashReporter: crashReporter,
      customDevicesConfig: customDevicesConfig,
      deviceManagerBuilder: () => deviceManager,
      devtoolsLauncher: devtoolsLauncher,
      doctor: doctor,
      emulatorManagerBuilder: () => emulatorManager,
      extensionBuildManager: extensionBuildManager,
      extensionCleanManager: extensionCleanManager,
      extensionManager: extensionManager,
      featureFlags: featureFlags,
      flutterHookRunner: flutterHookRunner,
      flutterVersion: flutterVersion,
      fs: fs ?? this.fs,
      git: git,
      gradleUtilsBuilder: () => gradleUtils,
      iosSimulatorUtilsBuilder: () => iosSimulatorUtils,
      iosWorkflowBuilder: () => iosWorkflow,
      javaBuilder: () => java,
      localEngineLocator: localEngineLocator,
      logger: logger ?? this.logger,
      macOSWorkflow: macOSWorkflow,
      mdnsVmServiceDiscovery: mdnsVmServiceDiscovery,
      nativeAssetsBuilder: nativeAssetsBuilder,
      os: os,
      outputPreferences: outputPreferences,
      persistentToolState: persistentToolState,
      platform: platform,
      plistParserBuilder: () => plistParser,
      preRunValidator: preRunValidator,
      processInfo: processInfo,
      processManager: processManager,
      processUtils: processUtils,
      projectFactory: projectFactory,
      pubBuilder: () => pub,
      shutdownHooks: shutdownHooks,
      signals: signals,
      stdio: stdio,
      systemClock: systemClock,
      templatePathProvider: templatePathProvider,
      templateRenderer: templateRenderer,
      terminal: terminal,
      userMessages: userMessages,
      visualStudioBuilder: _visualStudioBuilder,
      webRunnerFactory: webRunnerFactory,
      windowsWorkflow: windowsWorkflow,
      xcdeviceBuilder: () => xcdevice,
      xcodeBuilder: () => xcode,
      xcodeProjectInterpreterBuilder: () => xcodeProjectInterpreter,
    );
  }

  /// Bootstraps the dependency graph and constructs all tool services.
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

    late final ToolDependencies toolDependencies;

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
    late final Pub finalPub = pub ?? Pub(context: toolDependencies);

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

    // 11. AppleContext Dependencies
    late final CocoaPods finalCocoaPods = cocoaPods ?? CocoaPods(context: toolDependencies);

    late final CocoaPodsValidator finalCocoapodsValidator =
        cocoapodsValidator ?? CocoaPodsValidator(finalCocoaPods, finalUserMessages);

    late final XCDevice finalXCDevice =
        xcdevice ??
        XCDevice(
          analytics: finalAnalytics,
          cocoaPods: finalCocoaPods,
          context: toolDependencies,
          featureFlags: finalFeatureFlags,
          iproxy: IProxy(
            artifacts: finalArtifacts,
            logger: finalLogger,
            processManager: finalProcessManager,
            dyLdLibEntry: finalCache.dyLdLibEntry,
          ),
          mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
          templatePathProvider: finalTemplatePathProvider,
          templateRenderer: templateRenderer,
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
          context: toolDependencies,
          featureFlags: finalFeatureFlags,
          mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
          templateRenderer: templateRenderer,
          xcode: finalXcode,
          xcodeProjectInterpreter: finalXcodeProjectInterpreter,
        );

    // 12. Android Dependencies
    final AndroidSdk? Function() finalAndroidSdkBuilder = androidSdk != null
        ? () => androidSdk
        : () => AndroidSdk.locateAndroidSdk(context: toolDependencies);

    final AndroidStudio? Function() finalAndroidStudioBuilder = androidStudio != null
        ? () => androidStudio
        : () => AndroidStudio.latestValid(plistParser: finalPlistParser, context: toolDependencies);

    final Java? Function() finalJavaBuilder = java != null
        ? () => java
        : () => Java.find(
            androidStudioBuilder: () => toolDependencies.androidStudio,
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

    // 13. EmulatorManager and DeviceManager Dependencies
    final finalAndroidWorkflow = AndroidWorkflow(
      androidSdkBuilder: () => toolDependencies.androidSdk,
      featureFlags: finalFeatureFlags,
    );

    late final finalEmulatorManager = EmulatorManager(
      androidWorkflow: finalAndroidWorkflow,
      iosWorkflow: finalIOSWorkflow,
      javaBuilder: () => toolDependencies.java,
      context: toolDependencies,
      xcode: finalXcode,
      androidSdkBuilder: () => toolDependencies.androidSdk,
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

    late final AndroidBuilder finalAndroidBuilder =
        androidBuilder ?? AndroidGradleBuilder(context: toolDependencies);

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

    late final ApplicationPackageFactory finalApplicationPackageFactory =
        applicationPackageFactory ??
        FlutterApplicationPackageFactory(
          androidSdkBuilder: () => toolDependencies.androidSdk,
          context: toolDependencies,
          plistParserBuilder: () => toolDependencies.plistParser,
          templatePathProvider: finalTemplatePathProvider,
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
                deviceManager: toolDependencies.deviceManager,
                extensionManager: extensionManager,
                httpClientFactory: httpClientFactory,
              ),
        );

    toolDependencies = ToolDependencies(
      analytics: finalAnalytics,
      androidBuilderBuilder: () => finalAndroidBuilder,
      androidSdkBuilder: finalAndroidSdkBuilder,
      androidStudioBuilder: finalAndroidStudioBuilder,
      androidWorkflow: finalAndroidWorkflow,
      applicationPackageFactoryBuilder: () => finalApplicationPackageFactory,
      artifacts: finalArtifacts,
      assetBundleFactory: finalAssetBundleFactory,
      botDetector: finalBotDetector,
      buildSystem: finalBuildSystem,
      buildTargets: finalBuildTargets,
      cache: finalCache,
      cocoaPodsBuilder: () => finalCocoaPods,
      cocoapodsValidatorBuilder: () => finalCocoapodsValidator,
      config: finalConfig,
      crashReporter: finalCrashReporter,
      customDevicesConfig: finalCustomDevicesConfig,
      deviceManagerBuilder: () => deviceManager ?? FlutterDeviceManager(context: toolDependencies),
      devtoolsLauncher: finalDevtoolsLauncher,
      doctor: finalDoctor,
      emulatorManagerBuilder: () => finalEmulatorManager,
      extensionBuildManager: extensionBuildManager,
      extensionCleanManager: extensionCleanManager,
      extensionManager: extensionManager,
      featureFlags: finalFeatureFlags,
      flutterHookRunner: flutterHookRunner,
      flutterVersion: finalFlutterVersion,
      fs: finalFS,
      git: finalGit,
      gradleUtilsBuilder: finalGradleUtilsBuilder,
      iosSimulatorUtilsBuilder: () => finalIOSSimulatorUtils,
      iosWorkflowBuilder: () => finalIOSWorkflow,
      javaBuilder: finalJavaBuilder,
      localEngineLocator: finalLocalEngineLocator,
      logger: finalLogger,
      macOSWorkflow: finalMacOSWorkflow,
      mdnsVmServiceDiscovery: finalMDnsVmServiceDiscovery,
      nativeAssetsBuilder: finalNativeAssetsBuilder,
      os: finalOS,
      outputPreferences: finalOutputPreferences,
      persistentToolState: finalPersistentToolState,
      platform: finalPlatform,
      plistParserBuilder: () => finalPlistParser,
      preRunValidator: finalPreRunValidator,
      processInfo: finalProcessInfo,
      processManager: finalProcessManager,
      processUtils: finalProcessUtils,
      projectFactory: finalProjectFactory,
      pubBuilder: () => finalPub,
      shutdownHooks: finalShutdownHooks,
      signals: finalSignals,
      stdio: finalStdio,
      systemClock: finalSystemClock,
      templatePathProvider: finalTemplatePathProvider,
      templateRenderer: templateRenderer,
      terminal: finalTerminal,
      userMessages: finalUserMessages,
      visualStudioBuilder: visualStudio != null ? () => visualStudio : null,
      webRunnerFactory: webRunnerFactory,
      windowsWorkflow: finalWindowsWorkflow,
      xcdeviceBuilder: () => finalXCDevice,
      xcodeBuilder: () => finalXcode,
      xcodeProjectInterpreterBuilder: () => finalXcodeProjectInterpreter,
    );
    return toolDependencies;
  }
}
