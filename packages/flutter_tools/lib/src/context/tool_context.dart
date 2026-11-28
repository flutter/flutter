// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport '../build_system/build_system.dart';
/// @docImport '../doctor.dart';
/// @docImport 'android_context.dart';
/// @docImport 'apple_context.dart';
/// @docImport 'tool_dependencies.dart';
library;

import 'package:process/process.dart';

import '../android/android_sdk.dart';
import '../android/android_studio.dart';
import '../android/application_package.dart';
import '../android/deferred_components_prebuild_validator.dart';
import '../android/gradle_errors.dart';
import '../artifacts.dart';
import '../base/bot_detector.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/signals.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../base/user_messages.dart';
import '../build_info.dart';
import '../bundle_builder.dart';
import '../cache.dart';
import '../commands/analyze_base.dart';
import '../commands/analyze_continuously.dart';
import '../commands/analyze_once.dart';
import '../commands/validate_project.dart';
import '../custom_devices/custom_devices_config.dart';
import '../dart/analysis.dart';
import '../dart/package_map.dart';
import '../desktop_device.dart';
import '../devfs.dart';
import '../emulator.dart';
import '../flutter_application_package.dart';
import '../flutter_plugins.dart';
import '../git.dart';
import '../ios/application_package.dart';
import '../ios/code_signing.dart';
import '../ios/core_devices.dart';
import '../ios/device_support.dart';
import '../ios/ios_deploy.dart';
import '../ios/ios_emulators.dart';
import '../ios/mac.dart';
import '../ios/xcode_build_settings.dart';
import '../macos/application_package.dart';
import '../macos/cocoapod_utils.dart';
import '../macos/swift_package_manager.dart';
import '../migrations/swift_package_manager_integration_migration.dart';
import '../native_assets.dart';
import '../persistent_tool_state.dart';
import '../pre_run_validator.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../runner/flutter_command.dart';
import '../runner/local_engine.dart';
import '../runner/target_devices.dart';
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
import '../version.dart';
import '../web/compile.dart';
import '../web/web_runner.dart';
import '../widget_preview/lsp_preview_detector.dart';
import '../windows/application_package.dart';
import '../windows/visual_studio.dart';

/// Holds the core, platform-independent services used throughout the tool.
///
/// This includes host I/O and environment wrappers (such as [FileSystem],
/// [Logger], [Platform], [ProcessManager], [Stdio], [AnsiTerminal], [Signals],
/// and [SystemClock]) and SDK configuration and state (such as [Artifacts],
/// [Cache], [Config], [FlutterVersion], and [FlutterProjectFactory]).
///
/// [ToolContext] is the lowest layer of the dependency graph and is what most
/// code should depend on: commands, builders, compilers, and test runners take
/// a [ToolContext] rather than [ToolDependencies]. It deliberately excludes the
/// platform toolchains ([AndroidContext], [AppleContext]) and the higher-level
/// services built on top of it (such as [BuildSystem] and [Doctor]), so
/// consumers stay decoupled from platform SDKs and unit tests can use a
/// lightweight fake without constructing the full object graph.
class ToolContext
    implements
        AnalysisServerContext,
        AnalyzeBaseContext,
        AnalyzeContinuouslyContext,
        AnalyzeOnceContext,
        AndroidApkContext,
        AndroidProjectToolingContext,
        AndroidSdkContext,
        AndroidStudioContext,
        ArtifactsProvider,
        BotDetectorProvider,
        BuildAssetsContext,
        BuildDirectoryContext,
        CacheProvider,
        CodeSigningContext,
        ConfigProvider,
        CoverageCollectorContext,
        CustomDevicesConfigProvider,
        DeferredComponentsPrebuildValidatorContext,
        DesktopDeviceContext,
        DevFSContext,
        DeviceSupportContext,
        EmulatorManagerContext,
        FileSystemProvider,
        FileSystemUtilsProvider,
        FlutterApplicationPackageFactoryContext,
        FlutterCommandContext,
        FlutterDeviceContext,
        FlutterPlatformContext,
        FlutterPluginsContext,
        FlutterProjectFactoryProvider,
        FlutterTestRunnerContext,
        FlutterTesterTestDeviceContext,
        FlutterVersionProvider,
        FlutterWebPlatformContext,
        FontConfigManagerContext,
        FuchsiaTesterContext,
        GitProvider,
        GradleErrorHandlerContext,
        IOSAppContext,
        IOSCoreDeviceControlContext,
        IOSCoreDeviceLauncherContext,
        IOSDeployContext,
        IOSEmulatorContext,
        IOSEmulatorsContext,
        IntegrationTestTestDeviceContext,
        IosProjectToolingContext,
        LocalEngineArtifactsContext,
        LocalEngineLocatorProvider,
        LoggerProvider,
        LspPreviewDetectorContext,
        MacOSAppContext,
        NativeAssetsBuilderProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        PackageConfigContext,
        PersistentToolStateProvider,
        PlatformProvider,
        PreRunValidatorProvider,
        ProcessInfoProvider,
        ProcessManagerProvider,
        ProcessPodsContext,
        ProcessUtilsProvider,
        ProjectToolingContext,
        RemoveExtendedAttributesContext,
        ShutdownHooksProvider,
        SignalsProvider,
        StdioProvider,
        SwiftPackageManagerContext,
        SwiftPackageManagerIntegrationMigrationContext,
        SystemClockProvider,
        TargetDevicesContext,
        TerminalProvider,
        TestCompilerContext,
        TestGoldenComparatorContext,
        UserMessagesProvider,
        ValidateProjectContext,
        VisualStudioContext,
        WebAssetServerContext,
        WebCompileContext,
        WebDevFSContext,
        WebTestCompilerContext,
        WindowsAppContext,
        WindowsBuildDirectoryContext,
        WriteBundleContext,
        XcodeBuildSettingsContext {
  ToolContext({
    required this.artifacts,
    required this.botDetector,
    required this.cache,
    required this.config,
    required this.customDevicesConfig,
    required this.flutterVersion,
    required this.fs,
    required this.git,
    required this.localEngineLocator,
    required this.logger,
    this.nativeAssetsBuilder,
    required this.os,
    required this.outputPreferences,
    required this.persistentToolState,
    required this.platform,
    required this.preRunValidator,
    required this.processInfo,
    required this.processManager,
    required this.processUtils,
    required this.projectFactory,
    required this.shutdownHooks,
    required this.signals,
    required this.stdio,
    required this.systemClock,
    required this.terminal,
    required this.userMessages,
  });

  /// Cached and host-specific binary artifacts.
  @override
  final Artifacts artifacts;

  /// Detects whether the tool is running in a CI or automated bot environment.
  @override
  final BotDetector botDetector;

  /// Manages cached SDK artifacts, binary downloads, and directory structures.
  @override
  final Cache cache;

  /// Reads and writes user and persistent global configuration settings.
  @override
  final Config config;

  /// Manages user-configured custom device definitions stored on disk.
  @override
  final CustomDevicesConfig customDevicesConfig;

  /// Provides version and git channel info for the current Flutter SDK.
  @override
  final FlutterVersion flutterVersion;

  /// Provides mockable file system operations across host and virtual environments.
  @override
  final FileSystem fs;

  /// Wraps host `git` operations, tracking repository state and branch revisions.
  @override
  final Git git;

  /// Locates local engine builds specified via command-line flags.
  @override
  final LocalEngineLocator localEngineLocator;

  /// Formats and emits console status, trace, warning, and error logs.
  @override
  final Logger logger;

  /// Builds and packages native C/C++ or Rust assets for compilation and tests.
  @override
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder;

  /// Operating system utilities and environment queries.
  @override
  final OperatingSystemUtils os;

  /// Manages formatting preferences for console output, such as line wrapping width.
  @override
  final OutputPreferences outputPreferences;

  /// Global tool internal state that persists across tool invocations.
  @override
  final PersistentToolState persistentToolState;

  /// Provides host operating system details and environment variables.
  @override
  final Platform platform;

  /// Validates environment prerequisites and file permissions before command execution.
  @override
  final PreRunValidator preRunValidator;

  /// Process resource and memory usage reporting.
  @override
  final ProcessInfo processInfo;

  /// Spawns and manages external host processes.
  @override
  final ProcessManager processManager;

  /// Utility helpers for executing processes, error handling, and stream capturing.
  @override
  final ProcessUtils processUtils;

  /// Instantiates and caches [FlutterProject] instances for project directories.
  @override
  final FlutterProjectFactory projectFactory;

  /// Manages lifecycle callbacks executed upon tool termination or interrupt signals.
  @override
  final ShutdownHooks shutdownHooks;

  /// Intercepts and dispatches process signals.
  @override
  final Signals signals;

  /// Provides standard I/O streams (`stdin`, `stdout`, `stderr`).
  @override
  final Stdio stdio;

  /// Provides mockable system time interfaces for timed operations.
  @override
  final SystemClock systemClock;

  /// Formats terminal text output, colorization, and ANSI terminal capabilities.
  @override
  final AnsiTerminal terminal;

  /// Centralized templates for user-facing status strings and error messages.
  @override
  final UserMessages userMessages;

  /// Common file system utilities.
  @override
  FileSystemUtils get fileSystemUtils => FileSystemUtils(fileSystem: fs, platform: platform);
}
