// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';

import 'runner.dart' as runner;
import 'src/base/io.dart';
import 'src/base/logger.dart';
import 'src/base/platform.dart';
import 'src/base/process.dart';
import 'src/base/signals.dart';
import 'src/base/terminal.dart';
import 'src/base/time.dart';
import 'src/build_system/targets/hook_runner_native.dart' show FlutterHookRunnerNative;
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
import 'src/context/tool_dependencies.dart';
import 'src/experimental/extension_clean_manager.dart';
import 'src/experimental/extension_discovery.dart';
import 'src/experimental/extension_manager.dart';
import 'src/experimental/templates.dart';
// Files in `isolated` are intentionally excluded from google3 tooling.
import 'src/isolated/build_targets.dart';
import 'src/isolated/mustache_template.dart';
import 'src/isolated/native_assets/test/native_assets.dart';
import 'src/isolated/resident_web_runner.dart';
import 'src/project_validator.dart';
import 'src/runner/flutter_command.dart';
import 'src/runner/flutter_command_runner.dart';

/// Dependencies required by [generateCommands] to construct all CLI commands.
abstract interface class GenerateCommandsContext
    implements
        AnalyzeCommandContext,
        AssembleCommandContext,
        AttachCommandContext,
        BuildCommandContext,
        ChannelCommandContext,
        CleanCommandContext,
        ConfigCommandContext,
        CreateCommandContext,
        CustomDevicesCommandContext,
        DaemonCommandContext,
        DoctorCommandContext,
        DowngradeCommandContext,
        DriveCommandContext,
        EmulatorsCommandContext,
        ExtensionCleanManagerProvider,
        ExtensionManagerProvider,
        PackagesCommandContext,
        ProjectValidatorContext,
        RunCommandContext,
        TestCommandContext,
        UpdatePackagesCommandContext,
        UpgradeCommandContext,
        WidgetPreviewCommandContext {}

/// Composition-root dependencies for the `flutter` CLI, exposing
/// [ToolDependencies] as a [GenerateCommandsContext] and [runner.RunToolContext]
/// without importing `commands/` or `runner.dart` into
/// `lib/src/context/tool_dependencies.dart`.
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

  final executableDependencies = ExecutableToolDependencies(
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
      final templateManager = ExtensionTemplateManager(
        extensionManager: executableDependencies.extensionManager,
        featureFlags: executableDependencies.featureFlags,
        fileSystem: executableDependencies.fs,
        flutterRoot: executableDependencies.cache.flutterRoot,
        logger: executableDependencies.logger,
      );
      return generateCommands(
        context: executableDependencies,
        verboseHelp: verboseHelp,
        verbose: verbose,
        extensionTemplateManager: templateManager,
      );
    },
    context: executableDependencies,
    muteCommandLogging: muteCommandLogging,
    verbose: verbose,
    verboseHelp: verboseHelp,
  );
}

List<FlutterCommand> generateCommands({
  required GenerateCommandsContext context,
  required bool verbose,
  required bool verboseHelp,
  ExtensionTemplateManager? extensionTemplateManager,
}) {
  return <FlutterCommand>[
    AnalyzeCommand(
      allProjectValidators: <ProjectValidator>[
        GeneralInfoProjectValidator(context: context),
        VariableDumpMachineProjectValidator(context: context),
      ],
      androidBuilder: context.androidBuilder,
      context: context,
      suppressAnalytics: !context.analytics.okToSend,
      verboseHelp: verboseHelp,
    ),
    AssembleCommand(
      context: context,
      extensionBuildManager: context.extensionBuildManager,
      verboseHelp: verboseHelp,
    ),
    AttachCommand(context: context, verboseHelp: verboseHelp),
    BuildCommand(context: context, verboseHelp: verboseHelp),
    ChannelCommand(context: context, verboseHelp: verboseHelp),
    CleanCommand(
      context: context,
      extensionCleanManager: context.extensionCleanManager,
      verbose: verbose,
    ),
    ConfigCommand(
      context: context,
      extensionManager: context.extensionManager,
      verboseHelp: verboseHelp,
    ),
    CustomDevicesCommand(context: context),
    CreateCommand(
      context: context,
      extensionTemplateManager: extensionTemplateManager,
      verboseHelp: verboseHelp,
    ),
    DaemonCommand(context: context, hidden: !verboseHelp),
    DebugAdapterCommand(context: context, verboseHelp: verboseHelp),
    DevicesCommand(
      deviceManager: context.deviceManager,
      doctor: context.doctor,
      context: context,
      verboseHelp: verboseHelp,
    ),
    DoctorCommand(context: context, extensionManager: context.extensionManager, verbose: verbose),
    DowngradeCommand(context: context, verboseHelp: verboseHelp),
    DriveCommand(context: context, verboseHelp: verboseHelp),
    EmulatorsCommand(context: context, verboseHelp: verboseHelp),
    GenerateCommand(context: context),
    GenerateLocalizationsCommand(context: context),
    InstallCommand(
      applicationPackages: context.applicationPackageFactory,
      context: context,
      verboseHelp: verboseHelp,
    ),
    LogsCommand(applicationPackageFactory: context.applicationPackageFactory, context: context),
    PackagesCommand(context: context, verboseHelp: verboseHelp),
    PrecacheCommand(verboseHelp: verboseHelp, featureFlags: context.featureFlags, context: context),
    RunCommand(context: context, verboseHelp: verboseHelp),
    ScreenshotCommand(context: context),
    ShellCompletionCommand(context: context),
    TestCommand(context: context, verboseHelp: verboseHelp, verbose: verbose),
    WidgetPreviewCommand(context: context, verboseHelp: verboseHelp),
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
