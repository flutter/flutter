// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';

import 'runner.dart' as runner;
import 'src/base/file_system.dart';
import 'src/base/io.dart';
import 'src/base/logger.dart';
import 'src/base/platform.dart';
import 'src/base/process.dart';
import 'src/base/signals.dart';
import 'src/base/terminal.dart';
import 'src/base/time.dart';
import 'src/build_system/targets/hook_runner_native.dart' show FlutterHookRunnerNative;
import 'src/cache.dart';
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
import 'src/context/tool_context.dart';
import 'src/context/tool_dependencies.dart';
import 'src/experimental/extension_discovery.dart';
import 'src/experimental/extension_manager.dart';
import 'src/experimental/templates.dart';
import 'src/features.dart';
// Files in `isolated` are intentionally excluded from google3 tooling.
import 'src/isolated/build_targets.dart';
import 'src/isolated/mustache_template.dart';
import 'src/isolated/native_assets/test/native_assets.dart';
import 'src/isolated/resident_web_runner.dart';
import 'src/native_assets.dart';
import 'src/project_validator.dart';
import 'src/runner/flutter_command.dart';
import 'src/runner/flutter_command_runner.dart';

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
  final outputPreferences = OutputPreferences(
    wrapText: stdio.hasTerminal,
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
      // The web runner is not supported in google3 because it depends on dwds.
      webRunnerFactory: DwdsWebRunnerFactory(),
    ),
  );

  await runner.run(
    args,
    () {
      final ToolDependencies(
        :ExtensionManager extensionManager,
        :FeatureFlags featureFlags,
        toolContext: ToolContext(:Cache cache, :FileSystem fs, :Logger logger),
      ) = toolDependencies;
      final templateManager = ExtensionTemplateManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
      );
      return generateCommands(
        toolDependencies: toolDependencies,
        verboseHelp: verboseHelp,
        verbose: verbose,
        extensionTemplateManager: templateManager,
      );
    },
    context: toolDependencies,
    muteCommandLogging: muteCommandLogging,
    verbose: verbose,
    verboseHelp: verboseHelp,
  );
}

/// The composition-root dependency graph augmented with command contexts.
class ExecutableToolDependencies extends ToolDependencies
    implements
        AnalyzeCommandContext,
        CleanCommandContext,
        ConfigCommandContext,
        CustomDevicesCommandContext,
        DoctorCommandContext,
        EmulatorsCommandContext {
  ExecutableToolDependencies(super.other) : super.from();
}

List<FlutterCommand> generateCommands({
  required ToolDependencies toolDependencies,
  required bool verbose,
  required bool verboseHelp,
  ExtensionTemplateManager? extensionTemplateManager,
}) {
  final ExecutableToolDependencies executableDependencies =
      toolDependencies is ExecutableToolDependencies
      ? toolDependencies
      : ExecutableToolDependencies(toolDependencies);
  final ToolDependencies(:FeatureFlags featureFlags, :ToolContext toolContext) =
      executableDependencies;
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder = toolContext.nativeAssetsBuilder;
  return <FlutterCommand>[
    AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[
        GeneralInfoProjectValidator(context: executableDependencies),
        VariableDumpMachineProjectValidator(context: executableDependencies),
      ],
      androidBuilder: executableDependencies.androidBuilder,
      context: executableDependencies,
      suppressAnalytics: !executableDependencies.analytics.okToSend,
      verboseHelp: verboseHelp,
    ),
    AssembleCommand(
      androidContext: toolDependencies.androidContext,
      buildSystem: toolDependencies.buildSystem,
      extensionBuildManager: toolDependencies.extensionBuildManager,
      featureFlags: featureFlags,
      toolContext: toolContext,
      verboseHelp: verboseHelp,
      xcode: toolDependencies.appleContext.xcode,
    ),
    AttachCommand(
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      buildSystem: toolDependencies.buildSystem,
      buildTargets: toolDependencies.buildTargets,
      devtoolsLauncher: toolDependencies.devtoolsLauncher,
      flutterHookRunner: toolDependencies.flutterHookRunner,
      toolContext: toolContext,
      xcode: toolDependencies.appleContext.xcode,
      verboseHelp: verboseHelp,
    ),
    BuildCommand(
      androidBuilder: toolDependencies.androidBuilder,
      androidContext: toolDependencies.androidContext,
      appleContext: toolDependencies.appleContext,
      buildSystem: toolDependencies.buildSystem,
      extensionBuildManager: toolDependencies.extensionBuildManager,
      featureFlags: featureFlags,
      templatePathProvider: toolDependencies.templatePathProvider,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: toolContext,
      verboseHelp: verboseHelp,
    ),
    ChannelCommand(verboseHelp: verboseHelp, toolContext: toolContext),
    CleanCommand(
      context: executableDependencies,
      extensionCleanManager: executableDependencies.extensionCleanManager,
      verbose: verbose,
    ),
    ConfigCommand(
      context: executableDependencies,
      extensionManager: executableDependencies.extensionManager,
      verboseHelp: verboseHelp,
    ),
    CustomDevicesCommand(context: executableDependencies),
    CreateCommand(
      androidContext: toolDependencies.androidContext,
      appleContext: toolDependencies.appleContext,
      featureFlags: featureFlags,
      pub: toolDependencies.pub,
      templatePathProvider: toolDependencies.templatePathProvider,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: toolContext,
      extensionTemplateManager: extensionTemplateManager,
      verboseHelp: verboseHelp,
    ),
    DaemonCommand(
      androidContext: toolDependencies.androidContext,
      androidWorkflow: toolDependencies.androidWorkflow,
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      buildSystem: toolDependencies.buildSystem,
      buildTargets: toolDependencies.buildTargets,
      deviceManager: toolDependencies.deviceManager,
      devtoolsLauncher: toolDependencies.devtoolsLauncher,
      flutterHookRunner: toolDependencies.flutterHookRunner,
      hidden: !verboseHelp,
      toolContext: toolContext,
      webRunnerFactory: toolDependencies.webRunnerFactory,
      xcode: toolDependencies.appleContext.xcode,
    ),
    DebugAdapterCommand(context: toolDependencies, verboseHelp: verboseHelp),
    DevicesCommand(
      deviceManager: toolDependencies.deviceManager,
      doctor: toolDependencies.doctor,
      context: toolDependencies,
      verboseHelp: verboseHelp,
    ),
    DoctorCommand(
      context: executableDependencies,
      extensionManager: executableDependencies.extensionManager,
      verbose: verbose,
    ),
    DowngradeCommand(toolContext: toolContext, verboseHelp: verboseHelp),
    DriveCommand(
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      buildSystem: toolDependencies.buildSystem,
      buildTargets: toolDependencies.buildTargets,
      devtoolsLauncher: toolDependencies.devtoolsLauncher,
      flutterHookRunner: toolDependencies.flutterHookRunner,
      toolContext: toolContext,
      verboseHelp: verboseHelp,
      webRunnerFactory: toolDependencies.webRunnerFactory,
    ),
    EmulatorsCommand(context: executableDependencies, verboseHelp: verboseHelp),
    GenerateCommand(context: toolDependencies),
    GenerateLocalizationsCommand(context: executableDependencies),
    InstallCommand(
      applicationPackages: toolDependencies.applicationPackageFactory,
      context: toolDependencies,
      verboseHelp: verboseHelp,
    ),
    LogsCommand(
      applicationPackageFactory: toolDependencies.applicationPackageFactory,
      context: toolDependencies,
    ),
    PackagesCommand(
      buildSystem: toolDependencies.buildSystem,
      toolContext: toolContext,
      verboseHelp: verboseHelp,
    ),
    PrecacheCommand(
      verboseHelp: verboseHelp,
      featureFlags: featureFlags,
      context: toolDependencies,
    ),
    RunCommand(
      appleContext: toolDependencies.appleContext,
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      buildSystem: toolDependencies.buildSystem,
      buildTargets: toolDependencies.buildTargets,
      toolContext: toolContext,
      androidContext: toolDependencies.androidContext,
      androidWorkflow: toolDependencies.androidWorkflow,
      deviceManager: toolDependencies.deviceManager,
      devtoolsLauncher: toolDependencies.devtoolsLauncher,
      flutterHookRunner: toolDependencies.flutterHookRunner,
      verboseHelp: verboseHelp,
      webRunnerFactory: toolDependencies.webRunnerFactory,
    ),
    ScreenshotCommand(context: toolDependencies),
    ShellCompletionCommand(context: toolDependencies),
    TestCommand(
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: toolContext,
      verboseHelp: verboseHelp,
      verbose: verbose,
      nativeAssetsBuilder: nativeAssetsBuilder,
    ),
    WidgetPreviewCommand(
      applicationPackages: toolDependencies.applicationPackageFactory,
      assetBundleFactory: toolDependencies.assetBundleFactory,
      buildSystem: toolDependencies.buildSystem,
      buildTargets: toolDependencies.buildTargets,
      deviceManager: toolDependencies.deviceManager,
      flutterHookRunner: toolDependencies.flutterHookRunner,
      pub: toolDependencies.pub,
      templatePathProvider: toolDependencies.templatePathProvider,
      toolContext: toolContext,
      verboseHelp: verboseHelp,
    ),
    UpgradeCommand(featureFlags: featureFlags, toolContext: toolContext, verboseHelp: verboseHelp),
    SymbolizeCommand(context: toolDependencies),
    // Development-only commands. These are always hidden,
    IdeConfigCommand(context: toolDependencies),
    UpdatePackagesCommand(toolContext: toolContext, verboseHelp: verboseHelp),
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
