// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart' show AiAgent;

import 'runner.dart' as runner;
import 'src/android/android_workflow.dart';
import 'src/asset.dart';
import 'src/base/io.dart';
import 'src/base/logger.dart';
import 'src/base/net.dart';
import 'src/base/platform.dart';
import 'src/base/process.dart';
import 'src/base/signals.dart';
import 'src/base/terminal.dart';
import 'src/base/time.dart';
import 'src/build_info.dart';
import 'src/build_system/build_targets.dart';
import 'src/build_system/targets/hook_runner_native.dart' show FlutterHookRunnerNative;
import 'src/build_system/tools/shader_compiler.dart';
import 'src/commands/analyze.dart';
import 'src/commands/assemble.dart';
import 'src/commands/attach.dart';
import 'src/commands/build.dart';
import 'src/commands/channel.dart';
import 'src/commands/clean.dart';
import 'src/commands/config.dart';
import 'src/commands/create.dart';
import 'src/commands/custom_devices.dart';
import 'src/commands/daemon.dart';
import 'src/commands/debug_adapter.dart';
import 'src/commands/devices.dart';
import 'src/commands/doctor.dart';
import 'src/commands/downgrade.dart';
import 'src/commands/drive.dart';
import 'src/commands/emulators.dart';
import 'src/commands/generate.dart';
import 'src/commands/generate_localizations.dart';
import 'src/commands/ide_config.dart';
import 'src/commands/install.dart';
import 'src/commands/logs.dart';
import 'src/commands/packages.dart';
import 'src/commands/precache.dart';
import 'src/commands/run.dart';
import 'src/commands/screenshot.dart';
import 'src/commands/shell_completion.dart';
import 'src/commands/symbolize.dart';
import 'src/commands/test.dart';
import 'src/commands/update_packages.dart';
import 'src/commands/upgrade.dart';
import 'src/commands/widget_preview.dart';
import 'src/compile.dart';
import 'src/context/android_context.dart';
import 'src/context/apple_context.dart';
import 'src/context/tool_context.dart';
import 'src/context/tool_dependencies.dart';
import 'src/device.dart';
import 'src/experimental/extension_artifact_manager.dart';
import 'src/experimental/extension_build_manager.dart';
import 'src/experimental/extension_discovery.dart';
import 'src/features.dart';
import 'src/hook_runner.dart';
// Files in `isolated` are intentionally excluded from google3 tooling.
import 'src/isolated/build_targets.dart';
import 'src/isolated/mustache_template.dart';
import 'src/isolated/native_assets/test/native_assets.dart';
import 'src/isolated/web_flutter_device.dart';
import 'src/native_assets.dart';
import 'src/project.dart';
import 'src/project_validator.dart';
import 'src/resident_runner.dart';
import 'src/runner/flutter_command.dart';
import 'src/runner/flutter_command_runner.dart';
import 'src/web/web_debug_config.dart';

/// Dependencies required by [generateCommands].
abstract interface class GenerateCommandsContext
    implements
        AnalyzeCommandContext,
        AndroidContextProvider,
        AndroidWorkflowProvider,
        AppleContextProvider,
        AssetBundleFactoryProvider,
        BuildTargetsProvider,
        ChannelCommandContext,
        CleanCommandContext,
        ConfigCommandContext,
        CreateCommandContext,
        CustomDevicesCommandContext,
        DevicesCommandContext,
        DevtoolsLauncherProvider,
        DoctorCommandContext,
        DowngradeCommandContext,
        EmulatorsCommandContext,
        ExtensionArtifactManagerProvider,
        ExtensionBuildManagerProvider,
        FlutterHookRunnerProvider,
        GenerateLocalizationsCommandContext,
        InstallCommandContext,
        LogsCommandContext,
        NativeAssetsBuilderProvider,
        PackagesCommandContext,
        TargetDevicesCommandContext,
        UpdatePackagesCommandContext,
        UpgradeCommandContext {}

/// Composition root wrapper exposing the tool and command contexts required by
/// the `flutter` CLI entry point.
class ExecutableToolDependencies extends ToolDependencies
    implements GenerateCommandsContext, runner.RunToolContext {
  ExecutableToolDependencies(super.other) : super.from();
}

/// Main entry point for commands.
///
/// This function is intended to be used from the `flutter` command line tool.
Future<void> main(List<String> args) async {
  final bool veryVerbose = args.contains('-vv');
  final bool verbose = args.contains('-v') || args.contains('--verbose') || veryVerbose;
  final bool prefixedErrors = args.contains('--prefixed-errors');
  // Support universal help idioms.
  final int powershellHelpIndex = args.indexOf('-?');
  if (powershellHelpIndex != -1) {
    args[powershellHelpIndex] = '-h';
  }
  final int slashQuestionHelpIndex = args.indexOf('/?');
  if (slashQuestionHelpIndex != -1) {
    args[slashQuestionHelpIndex] = '-h';
  }

  final String? commandName = FlutterCommandRunner.findCommandName(args);
  final doctor = commandName == 'doctor';
  final bool help =
      args.contains('-h') ||
      args.contains('--help') ||
      commandName == 'help' ||
      (args.length == 1 && verbose);
  final bool muteCommandLogging = (help || doctor) && !veryVerbose;
  final bool verboseHelp = help && verbose;
  final daemon = commandName == 'daemon';
  final widgetPreviews = commandName == WidgetPreviewCommand.kWidgetPreview;
  final bool runMachine = args.contains('--machine');
  const Platform platform = LocalPlatform();
  final stdio = Stdio();
  final ShutdownHooks shutdownHooks = LocalSignals.instance.shutdownHooks;
  final terminal = AnsiTerminal(
    stdio: stdio,
    platform: platform,
    now: const SystemClock().now(),
    // So that we don't animate anything before calling applyFeatureFlags, default
    // the animations to disabled in real apps.
    defaultCliAnimationEnabled: false,
    shutdownHooks: shutdownHooks,
  );
  // Match FlutterCommandRunner.runCommand: don't wrap output for AI coding
  // agents, so early errors and subcommand help aren't wrapped either.
  final outputPreferences = OutputPreferences(
    wrapText: stdio.hasTerminal && AiAgent.detectAgentName(platform.environment) == null,
    showColor: platform.stdoutSupportsAnsi,
    stdio: stdio,
  );
  final Logger logger =
      LoggerFactory(
        outputPreferences: outputPreferences,
        terminal: terminal,
        stdio: stdio,
      ).createLogger(
        daemon: daemon,
        machine: runMachine,
        verbose: verbose && !muteCommandLogging,
        prefixedErrors: prefixedErrors,
        windows: platform.isWindows,
        widgetPreviews: widgetPreviews,
      );

  final toolDependencies = ExecutableToolDependencies(
    await ToolDependencies.bootstrap(
      buildTargets: const BuildTargetsImpl(),
      enablePreRunValidator: true,
      extensionEntryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
      flutterHookRunner: FlutterHookRunnerNative(),
      logger: logger,
      nativeAssetsBuilder: const TestCompilerNativeAssetsBuilderImpl(),
      outputPreferences: outputPreferences,
      platform: platform,
      shutdownHooks: shutdownHooks,
      stdio: stdio,
      templateRenderer: const MustacheTemplateRenderer(),
      terminal: terminal,
      // Web devices are not supported in google3 because WebFlutterDevice depends on dwds.
      webFlutterDeviceBuilder:
          (
            Device device, {
            required BuildInfo buildInfo,
            required DevelopmentShaderCompiler developmentShaderCompiler,
            required FlutterProject flutterProject,
            required ResidentCompiler? generator,
            required TargetPlatform targetPlatform,
            required ToolContext toolContext,
            Map<String, Object?> platformArgs = const <String, Object?>{},
            UrlTunneller? urlTunneller,
            String? userIdentifier,
            WebDebugConfig webConfig = const WebDebugConfig(),
          }) => WebFlutterDevice(
            device,
            buildInfo: buildInfo,
            developmentShaderCompiler: developmentShaderCompiler,
            flutterProject: flutterProject,
            generator: generator,
            targetPlatform: targetPlatform,
            templateRenderer: const MustacheTemplateRenderer(),
            toolContext: toolContext,
            platformArgs: platformArgs,
            urlTunneller: urlTunneller,
            userIdentifier: userIdentifier,
            webConfig: webConfig,
          ),
    ),
  );

  await runner.run(
    args,
    () => generateCommands(context: toolDependencies, verboseHelp: verboseHelp, verbose: verbose),
    muteCommandLogging: muteCommandLogging,
    context: toolDependencies,
    verbose: verbose,
    verboseHelp: verboseHelp,
  );
}

List<FlutterCommand> generateCommands({
  required GenerateCommandsContext context,
  required bool verbose,
  required bool verboseHelp,
}) {
  final GenerateCommandsContext(
    :FeatureFlags featureFlags,
    :Logger logger,
    :TestCompilerNativeAssetsBuilder? nativeAssetsBuilder,
    :ProcessManager processManager,
    :ToolContext toolContext,
  ) = context;
  return <FlutterCommand>[
    AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[
        GeneralInfoProjectValidator(
          androidContext: context.androidContext,
          logger: logger,
          processManager: processManager,
        ),
        VariableDumpMachineProjectValidator(featureFlags: featureFlags, toolContext: toolContext),
      ],
      context: context,
      suppressAnalytics: !context.analytics.okToSend,
      verboseHelp: verboseHelp,
    ),
    AssembleCommand(
      androidContext: context.androidContext,
      buildSystem: context.buildSystem,
      extensionArtifactManager: context.extensionArtifactManager,
      extensionBuildManager: context.extensionBuildManager,
      featureFlags: featureFlags,
      context: context,
      verboseHelp: verboseHelp,
      xcode: context.appleContext.xcode,
    ),
    AttachCommand(
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      buildSystem: context.buildSystem,
      buildTargets: context.buildTargets,
      devtoolsLauncher: context.devtoolsLauncher,
      flutterHookRunner: context.flutterHookRunner,
      context: context,
      xcode: context.appleContext.xcode,
      verboseHelp: verboseHelp,
    ),
    BuildCommand(
      androidBuilder: context.androidBuilder,
      androidContext: context.androidContext,
      appleContext: context.appleContext,
      buildSystem: context.buildSystem,
      extensionArtifactManager: context.extensionArtifactManager,
      extensionBuildManager: context.extensionBuildManager,
      featureFlags: featureFlags,
      templateLocator: context.templateLocator,
      templateRenderer: const MustacheTemplateRenderer(),
      context: context,
      verboseHelp: verboseHelp,
    ),
    ChannelCommand(verboseHelp: verboseHelp, context: context),
    CleanCommand(verbose: verbose, context: context),
    ConfigCommand(verboseHelp: verboseHelp, context: context),
    CustomDevicesCommand(context: context),
    CreateCommand(context: context, verboseHelp: verboseHelp),
    DaemonCommand(
      androidContext: context.androidContext,
      androidWorkflow: context.androidWorkflow,
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      buildSystem: context.buildSystem,
      buildTargets: context.buildTargets,
      deviceManager: context.deviceManager,
      devtoolsLauncher: context.devtoolsLauncher,
      emulatorManager: context.emulatorManager,
      flutterHookRunner: context.flutterHookRunner,
      hidden: !verboseHelp,
      context: context,
      xcode: context.appleContext.xcode,
    ),
    DebugAdapterCommand(context: context, verboseHelp: verboseHelp),
    DevicesCommand(context: context, verboseHelp: verboseHelp),
    DoctorCommand(context: context, verbose: verbose),
    DowngradeCommand(context: context, verboseHelp: verboseHelp),
    DriveCommand(
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      buildSystem: context.buildSystem,
      buildTargets: context.buildTargets,
      devtoolsLauncher: context.devtoolsLauncher,
      flutterHookRunner: context.flutterHookRunner,
      context: context,
      verboseHelp: verboseHelp,
    ),
    EmulatorsCommand(context: context, verboseHelp: verboseHelp),
    GenerateCommand(context: context),
    GenerateLocalizationsCommand(context: context),
    InstallCommand(context: context, verboseHelp: verboseHelp),
    LogsCommand(context: context),
    PackagesCommand(context: context, verboseHelp: verboseHelp),
    PrecacheCommand(
      context: context,
      extensionArtifactManager: context.extensionArtifactManager,
      verboseHelp: verboseHelp,
    ),
    RunCommand(
      appleContext: context.appleContext,
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      buildSystem: context.buildSystem,
      buildTargets: context.buildTargets,
      context: context,
      androidContext: context.androidContext,
      androidWorkflow: context.androidWorkflow,
      deviceManager: context.deviceManager,
      devtoolsLauncher: context.devtoolsLauncher,
      flutterHookRunner: context.flutterHookRunner,
      verboseHelp: verboseHelp,
    ),
    ScreenshotCommand(context: context),
    ShellCompletionCommand(context: context),
    TestCommand(
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      templateRenderer: const MustacheTemplateRenderer(),
      context: context,
      verboseHelp: verboseHelp,
      verbose: verbose,
      nativeAssetsBuilder: nativeAssetsBuilder,
    ),
    WidgetPreviewCommand(
      applicationPackages: context.applicationPackageFactory,
      assetBundleFactory: context.assetBundleFactory,
      buildSystem: context.buildSystem,
      buildTargets: context.buildTargets,
      deviceManager: context.deviceManager,
      flutterHookRunner: context.flutterHookRunner,
      pub: context.pub,
      templateLocator: context.templateLocator,
      context: context,
      verboseHelp: verboseHelp,
    ),
    UpgradeCommand(context: context, verboseHelp: verboseHelp),
    SymbolizeCommand(context: context),
    // Development-only commands. These are always hidden,
    IdeConfigCommand(context: context),
    UpdatePackagesCommand(context: context, verboseHelp: verboseHelp),
  ];
}

/// An abstraction for instantiation of the correct logger type.
///
/// Our logger class hierarchy and runtime requirements are overly complicated.
class LoggerFactory {
  LoggerFactory({
    required this._terminal,
    required this._stdio,
    required this._outputPreferences,
    this._stopwatchFactory = const StopwatchFactory(),
  });

  final Terminal _terminal;
  final Stdio _stdio;
  final StopwatchFactory _stopwatchFactory;
  final OutputPreferences _outputPreferences;

  /// Create the appropriate logger for the current platform and configuration.
  Logger createLogger({
    required bool verbose,
    required bool prefixedErrors,
    required bool machine,
    required bool daemon,
    required bool windows,
    required bool widgetPreviews,
  }) {
    Logger logger;
    if (windows) {
      logger = WindowsStdoutLogger(
        terminal: _terminal,
        stdio: _stdio,
        outputPreferences: _outputPreferences,
        stopwatchFactory: _stopwatchFactory,
      );
    } else {
      logger = StdoutLogger(
        terminal: _terminal,
        stdio: _stdio,
        outputPreferences: _outputPreferences,
        stopwatchFactory: _stopwatchFactory,
      );
    }
    if (verbose) {
      logger = VerboseLogger(logger, stopwatchFactory: _stopwatchFactory);
    }
    if (prefixedErrors) {
      logger = PrefixedErrorLogger(logger);
    }
    if (widgetPreviews) {
      return WidgetPreviewMachineAwareLogger(
        logger,
        machine: machine,
        verbose: verbose,
        stdio: _stdio,
      );
    }
    if (daemon) {
      return NotifyingLogger(verbose: verbose, parent: logger);
    }
    if (machine) {
      return MachineOutputLogger(parent: logger);
    }
    return logger;
  }
}
