// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:completion/completion.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android/gradle_utils.dart';
import '../application_package.dart';
import '../artifacts.dart';
import '../base/bot_detector.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../base/user_messages.dart';
import '../base/utils.dart';
import '../cache.dart';
import '../context/android_context.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../dart/pub.dart';
import '../device.dart';
import '../doctor.dart';
import '../experimental/extension_manager.dart';
import '../features.dart';
import '../ios/plist_parser.dart';
import '../macos/cocoapods.dart';
import '../reporting/analytics_provider.dart';
import '../resident_runner.dart';
import '../template.dart';
import '../tester/flutter_tester.dart';
import '../version.dart';
import '../web/web_device.dart';
import 'flutter_command.dart';
import 'local_engine.dart';

/// Dependencies required by [FlutterCommandRunner].
abstract interface class FlutterCommandRunnerContext
    implements
        AnalyticsProvider,
        AndroidContextProvider,
        ApplicationPackageFactoryProvider,
        ArtifactsProvider,
        BotDetectorProvider,
        CacheProvider,
        CocoaPodsProvider,
        DeviceManagerProvider,
        DevtoolsLauncherProvider,
        DoctorProvider,
        ExtensionManagerProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FlutterVersionProvider,
        GradleUtilsProvider,
        LocalEngineLocatorProvider,
        LoggerProvider,
        OperatingSystemUtilsProvider,
        OutputPreferencesProvider,
        PlatformProvider,
        PlistParserProvider,
        ProcessManagerProvider,
        PubProvider,
        ShutdownHooksProvider,
        StdioProvider,
        SystemClockProvider,
        TemplatePathProviderProvider,
        TemplateRendererProvider,
        ToolContextProvider,
        UserMessagesProvider {}

/// Common flutter command line options.
abstract final class FlutterGlobalOptions {
  static const kColorFlag = 'color';
  static const kContinuousIntegrationFlag = 'ci';
  static const kDeviceIdOption = 'device-id';
  static const kDisableAnalyticsFlag = 'disable-analytics';
  static const kEnableAnalyticsFlag = 'enable-analytics';
  static const kLocalEngineOption = 'local-engine';
  static const kLocalEngineSrcPathOption = 'local-engine-src-path';
  static const kLocalEngineHostOption = 'local-engine-host';
  static const kLocalWebSDKOption = 'local-web-sdk';
  static const kMachineFlag = 'machine';
  static const kPackagesOption = 'packages';
  static const kPrefixedErrorsFlag = 'prefixed-errors';
  static const kPrintDtd = 'print-dtd';
  static const kQuietFlag = 'quiet';
  static const kShowTestDeviceFlag = 'show-test-device';
  static const kShowWebServerDeviceFlag = 'show-web-server-device';
  static const kSuppressAnalyticsFlag = 'suppress-analytics';
  static const kVerboseFlag = 'verbose';
  static const kVersionCheckFlag = 'version-check';
  static const kVersionFlag = 'version';
  static const kWrapColumnOption = 'wrap-column';
  static const kWrapFlag = 'wrap';
  static const kDebugLogsDirectoryFlag = 'debug-logs-dir';
  static const kExtensionsFlag = 'extensions';
}

class FlutterCommandRunner extends CommandRunner<void> {
  FlutterCommandRunner({
    required this.analytics,
    required this._androidContext,
    required this.applicationPackageFactory,
    required this.cocoaPods,
    required this.deviceManager,
    required this.devtoolsLauncher,
    required this.doctor,
    required this._extensionManager,
    required this.featureFlags,
    required this.plistParser,
    required this.pub,
    required this.templatePathProvider,
    required this.templateRenderer,
    required this.toolContext,
    this._verboseHelp = false,
  }) : _argParser = _createInitialArgParser(toolContext.outputPreferences),
       super(
         'flutter',
         'Manage your Flutter app development.\n'
             '\n'
             'Common commands:\n'
             '\n'
             '  flutter create <output directory>\n'
             '    Create a new Flutter project in the specified directory.\n'
             '\n'
             '  flutter run [options]\n'
             '    Run your Flutter application on an attached device or in an emulator.',
       ) {
    _populateOptions(argParser, verboseHelp: _verboseHelp);
  }

  static ArgParser _createInitialArgParser(OutputPreferences outputPreferences) {
    return ArgParser(
      allowTrailingOptions: false,
      usageLineLength: outputPreferences.wrapText ? outputPreferences.wrapColumn : null,
    );
  }

  final bool _verboseHelp;

  @override
  ArgParser get argParser => _argParser;
  ArgParser _argParser;

  static ArgParser _createGlobalArgParser() {
    final parser = ArgParser(allowTrailingOptions: false)
      ..addFlag('help', abbr: 'h', negatable: false, help: 'Print this usage information.')
      ..addCommand('help');
    _populateOptions(parser, verboseHelp: false);
    return parser;
  }

  /// The name of the command in [args], or null if there isn't one.
  ///
  /// Global options can come before the command, so it can't be found by
  /// position. A throwaway parser walks past them instead: trailing options are
  /// disabled, so parsing stops at the command and leaves it at the head of
  /// [ArgResults.rest]. `help` is the exception, since the command runner
  /// registers it on the parser itself and so reports it as a parsed command.
  static String? findCommandName(List<String> args) =>
      findCommandAndSubcommandName(args).commandName;

  /// Returns the top-level command name and its immediate subcommand name (if
  /// any) in [args].
  static ({String? commandName, String? subcommandName}) findCommandAndSubcommandName(
    List<String> args,
  ) {
    final ArgResults results;
    try {
      results = _createGlobalArgParser().parse(args);
    } on ArgParserException {
      // The real parser will complain about these later.
      return (commandName: null, subcommandName: null);
    }
    if (results.command case final ArgResults command) {
      return (commandName: command.name, subcommandName: null);
    }
    final String? commandName = results.rest.firstOrNull;
    if (commandName == null) {
      return (commandName: null, subcommandName: null);
    }
    final subcommandParser = ArgParser(allowTrailingOptions: false)
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(FlutterGlobalOptions.kVerboseFlag, abbr: 'v', negatable: false);
    try {
      final ArgResults subResults = subcommandParser.parse(results.rest.skip(1));
      return (commandName: commandName, subcommandName: subResults.rest.firstOrNull);
    } on ArgParserException {
      return (commandName: commandName, subcommandName: null);
    }
  }

  static void _populateOptions(ArgParser argParser, {required bool verboseHelp}) {
    argParser.addFlag(
      FlutterGlobalOptions.kVerboseFlag,
      abbr: 'v',
      negatable: false,
      help:
          'Noisy logging, including all shell commands executed.\n'
          'If used with "--help", shows hidden options. '
          'If used with "flutter doctor", shows additional diagnostic information. '
          '(Use "-vv" to force verbose logging in those cases.)',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kPrefixedErrorsFlag,
      negatable: false,
      help: 'Causes lines sent to stderr to be prefixed with "ERROR:".',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      FlutterGlobalOptions.kQuietFlag,
      negatable: false,
      hide: !verboseHelp,
      help: 'Reduce the amount of output from some commands.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kWrapFlag,
      hide: !verboseHelp,
      help: 'Toggles output word wrapping, regardless of whether or not the output is a terminal.',
      defaultsTo: true,
    );
    argParser.addOption(
      FlutterGlobalOptions.kWrapColumnOption,
      hide: !verboseHelp,
      help:
          'Sets the output wrap column. If not set, uses the width of the terminal. No '
          'wrapping occurs if not writing to a terminal. Use "--no-wrap" to turn off wrapping '
          'when connected to a terminal.',
    );
    argParser.addOption(
      FlutterGlobalOptions.kDeviceIdOption,
      abbr: 'd',
      help: 'Target device id or name (prefixes allowed).',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kVersionFlag,
      negatable: false,
      help: 'Reports the version of this tool.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kMachineFlag,
      negatable: false,
      hide: !verboseHelp,
      help: 'When used with the "--version" flag, outputs the information using JSON.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kColorFlag,
      hide: !verboseHelp,
      help: 'Whether to use terminal colors (requires support for ANSI escape sequences).',
      defaultsTo: true,
    );
    argParser.addFlag(
      FlutterGlobalOptions.kVersionCheckFlag,
      defaultsTo: true,
      hide: !verboseHelp,
      help: 'Allow Flutter to check for updates when this command runs.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kEnableAnalyticsFlag,
      negatable: false,
      help:
          'Enable telemetry reporting each time a flutter or dart '
          'command runs.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kDisableAnalyticsFlag,
      negatable: false,
      help:
          'Disable telemetry reporting each time a flutter or dart '
          'command runs, until it is re-enabled.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kSuppressAnalyticsFlag,
      negatable: false,
      help: 'Suppress analytics reporting for the current CLI invocation.',
    );
    argParser.addDescriptor(CommonOptions.packages, verboseHelp: verboseHelp);
    argParser.addDescriptor(CommonOptions.printDtd, verboseHelp: verboseHelp);
    argParser.addFlag(
      FlutterGlobalOptions.kExtensionsFlag,
      defaultsTo: true,
      hide: !verboseHelp,
      help: 'Whether to load Flutter tool extensions (pass "--no-extensions" for safe mode).',
    );

    if (verboseHelp) {
      argParser.addSeparator('Local build selection options (not normally required):');
    }

    argParser.addOption(
      FlutterGlobalOptions.kLocalEngineSrcPathOption,
      hide: !verboseHelp,
      help:
          'Path to your engine src directory, if you are building Flutter locally.\n'
          'Defaults to \$$kFlutterEngineEnvironmentVariableName if set, otherwise defaults to '
          'the path given in your pubspec.yaml dependency_overrides for $kFlutterEnginePackageName, '
          'if any.',
    );

    argParser.addOption(
      FlutterGlobalOptions.kLocalEngineOption,
      hide: !verboseHelp,
      help:
          'Name of a build output within the engine out directory, if you are building Flutter locally.\n'
          'Use this to select a specific version of the engine if you have built multiple engine targets.\n'
          'This path is relative to "--local-engine-src-path" (see above).',
    );

    argParser.addOption(
      FlutterGlobalOptions.kLocalEngineHostOption,
      hide: !verboseHelp,
      help:
          'The host operating system for which engine artifacts should be selected, if you are building Flutter locally.\n'
          'This is only used when "--local-engine" is also specified.\n'
          'By default, the host is determined automatically, but you may need to specify this if you are building on one '
          'platform (e.g. MacOS ARM64) but intend to run Flutter on another (e.g. Android).',
    );

    argParser.addDescriptor(CommonOptions.localWebSdk, verboseHelp: verboseHelp);

    if (verboseHelp) {
      argParser.addSeparator('Options for testing the "flutter" tool itself:');
    }
    argParser.addFlag(
      FlutterGlobalOptions.kShowTestDeviceFlag,
      negatable: false,
      hide: !verboseHelp,
      help:
          'List the special "flutter-tester" device in device listings. '
          'This headless device is used to test Flutter tooling.',
    );
    argParser.addFlag(
      FlutterGlobalOptions.kShowWebServerDeviceFlag,
      negatable: false,
      hide: !verboseHelp,
      help: 'List the special "web-server" device in device listings.',
    );
    argParser.addDescriptor(CommonOptions.ci, verboseHelp: verboseHelp);
    argParser.addDescriptor(CommonOptions.debugLogsDir, verboseHelp: verboseHelp);
  }

  void _updateArgParser({required int? wrapColumn}) {
    _argParser = ArgParser(allowTrailingOptions: false, usageLineLength: wrapColumn);

    argParser.addFlag('help', abbr: 'h', negatable: false, help: 'Print this usage information.');

    _populateOptions(argParser, verboseHelp: _verboseHelp);

    for (final MapEntry(:String key, :Command<void> value) in commands.entries) {
      argParser.addCommand(key, value.argParser);
    }
  }

  @override
  String get usageFooter {
    final OutputPreferences outputPreferences = toolContext.outputPreferences;
    return wrapText(
      'Run "flutter help -v" for verbose help output, including less commonly used options.',
      columnWidth: outputPreferences.wrapColumn,
      shouldWrap: outputPreferences.wrapText,
    );
  }

  @override
  String get usage {
    final String usageWithoutDescription = super.usage.substring(description.length + 2);
    final OutputPreferences outputPreferences = toolContext.outputPreferences;
    final String prefix = wrapText(
      description,
      shouldWrap: outputPreferences.wrapText,
      columnWidth: outputPreferences.wrapColumn,
    );
    return '$prefix\n\n$usageWithoutDescription';
  }

  @override
  ArgResults parse(Iterable<String> args) {
    try {
      // This is where the CommandRunner would call argParser.parse(args). We
      // override this function so we can call tryArgsCompletion instead, so the
      // completion package can interrogate the argParser, and as part of that,
      // it calls argParser.parse(args) itself and returns the result.
      return tryArgsCompletion(args.toList(), argParser);
    } on ArgParserException catch (error) {
      if (error.commands.isEmpty) {
        usageException(error.message);
      }

      Command<void>? command = commands[error.commands.first];
      for (final String commandName in error.commands.skip(1)) {
        command = command?.subcommands[commandName];
      }

      command!.usageException(error.message);
    }
  }

  final AndroidContext _androidContext;
  final ExtensionManager _extensionManager;

  /// The [Analytics] instance.
  final Analytics analytics;

  /// The [ApplicationPackageFactory] instance.
  final ApplicationPackageFactory applicationPackageFactory;

  /// The [CocoaPods] instance.
  final CocoaPods cocoaPods;

  /// The [DeviceManager] instance.
  final DeviceManager deviceManager;

  /// The [DevtoolsLauncher] instance.
  final DevtoolsLauncher devtoolsLauncher;

  /// The [Doctor] instance.
  final Doctor doctor;

  /// The [GradleUtils] instance from [AndroidContext].
  GradleUtils get gradleUtils => _androidContext.gradleUtils;

  /// The [PlistParser] instance.
  final PlistParser plistParser;

  /// The [Pub] instance.
  final Pub pub;

  /// The [TemplatePathProvider] instance.
  final TemplatePathProvider templatePathProvider;

  /// The [TemplateRenderer] instance.
  final TemplateRenderer templateRenderer;

  /// The [ToolContext] instance.
  final ToolContext toolContext;

  /// The [FeatureFlags] instance.
  final FeatureFlags featureFlags;

  // See https://github.com/flutter/flutter/issues/145158.
  late bool _machineFlagPresentInAnyCliArg;

  @override
  Future<void> run(Iterable<String> args) async {
    var exitWithCodeOne = false;

    // Have invocations of 'build', 'custom-devices', and 'pub' print out
    // their sub-commands.
    // TODO(ianh): Move this to the Build command itself somehow.
    if (args.length == 1) {
      if (args.first == 'build') {
        args = <String>['build', '-h'];
        exitWithCodeOne = true;
      } else if (args.first == 'custom-devices') {
        args = <String>['custom-devices', '-h'];
      } else if (args.first == 'pub') {
        args = <String>['pub', '-h'];
      }
    }

    _machineFlagPresentInAnyCliArg = args.contains('--${FlutterGlobalOptions.kMachineFlag}');
    await _initializeDynamicOptions(args);
    await super.run(args);
    if (exitWithCodeOne) {
      // No need to print anything because the help was already printed.
      final ToolContext(:Logger logger, :ShutdownHooks shutdownHooks) = toolContext;
      await exitWithHooks(1, analytics: analytics, logger: logger, shutdownHooks: shutdownHooks);
    }
  }

  /// Traverses [args] to identify the target command being invoked and triggers
  /// dynamic option initialization (via [FlutterCommand.initializeDynamicOptions])
  /// before argument parsing begins.
  Future<void> _initializeDynamicOptions(Iterable<String> args) async {
    final (:Command<void>? command, :bool extensionsEnabled) = _findTargetCommand(args);
    if (!extensionsEnabled) {
      _extensionManager.disable();
      return;
    }
    if (!featureFlags.isToolExtensionsEnabled) {
      return;
    }
    var current = command;
    if (current?.name == 'help') {
      // If the top-level 'help' command was matched (e.g. `flutter help config` or `flutter help --verbose config`),
      // identify the target command whose help documentation is requested rather than the help command itself.
      current =
          _findTargetCommand(args.skipWhile((String arg) => arg == 'help' || arg.startsWith('-')))
              .command ??
          current;
    }
    var rebuiltAnyParser = false;
    while (current != null) {
      if (current case final FlutterCommand flutterCommand) {
        final ArgParser previousParser = flutterCommand.argParser;
        await flutterCommand.initializeDynamicOptions();
        if (!identical(previousParser, flutterCommand.argParser)) {
          rebuiltAnyParser = true;
        }
      }
      current = current.parent;
    }
    if (rebuiltAnyParser) {
      // `initializeDynamicOptions()` rebuilds `command.argParser` via `ExtensionArgParserMixin`,
      // so `_argParser` must re-register command parsers before `super.run(args)` parses CLI flags.
      final OutputPreferences outputPreferences = toolContext.outputPreferences;
      _updateArgParser(
        wrapColumn: outputPreferences.wrapText ? outputPreferences.wrapColumn : null,
      );
    }
  }

  /// Helper to find the target command from [args] and determine whether
  /// tool extensions are enabled (`--no-extensions` disables them).
  ///
  /// Skips global and command-level options and their values so that
  /// non-option arguments are matched against registered command and
  /// subcommand names. Stops scanning at `--`. If both `--extensions` and
  /// `--no-extensions` appear, the last one wins.
  ({Command<void>? command, bool extensionsEnabled}) _findTargetCommand(Iterable<String> args) {
    Map<String, Command<void>> commandsMap = commands;
    Command<void>? lastFoundCommand;
    ArgParser currentParser = argParser;
    final List<String> argsList = args.toList();
    var extensionsEnabled = true;
    var i = 0;
    while (i < argsList.length) {
      final String arg = argsList[i];
      if (arg == '--') {
        break;
      }
      // Options and flags start with '-'.
      if (arg.startsWith('-')) {
        if (arg == '--${FlutterGlobalOptions.kExtensionsFlag}') {
          extensionsEnabled = true;
        } else if (arg == '--no-${FlutterGlobalOptions.kExtensionsFlag}') {
          extensionsEnabled = false;
        }
        i += _optionTokenCount(currentParser, arg);
      } else {
        if (commandsMap[arg] case final matchedCommand?) {
          lastFoundCommand = matchedCommand;
          final Command<void>(
            subcommands: Map<String, Command<void>> nextCommands,
            argParser: ArgParser nextParser,
          ) = matchedCommand;
          commandsMap = nextCommands;
          currentParser = nextParser;
        }
        i++;
      }
    }
    return (command: lastFoundCommand, extensionsEnabled: extensionsEnabled);
  }

  /// Returns the number of argument tokens consumed by [arg] against [parser]
  /// (`2` for non-flag options with a separate value argument like `-d linux`,
  /// `1` otherwise).
  int _optionTokenCount(ArgParser parser, String arg) {
    var name = arg;
    while (name.startsWith('-')) {
      name = name.substring(1);
    }
    // Option with inline value (e.g., '--device-id=foo' or '-d=foo'): consumes 1 argument token.
    if (name.contains('=')) {
      return 1;
    }
    final Option? option =
        parser.findByNameOrAlias(name) ??
        parser.findByAbbreviation(name) ??
        argParser.findByNameOrAlias(name) ??
        argParser.findByAbbreviation(name);
    if (option != null) {
      return option.isFlag ? 1 : 2;
    }
    return 1;
  }

  /// Whether to perform a flutter version check, which prints a warning if old.
  ///
  /// This method should be narrowly used in the following manner:
  /// ```dart
  /// if (await _shouldCheckForUpdates(topLevelResult)) {
  ///   await flutterVersion.checkFlutterVersionFreshness();
  /// }
  /// ```
  Future<bool> _shouldCheckForUpdates(ArgResults topLevelResults) async {
    final ToolContext(:BotDetector botDetector, :Stdio stdio) = toolContext;
    // Check if the user has explicitly requested a version check.
    final bool versionCheckFlag =
        topLevelResults[FlutterGlobalOptions.kVersionCheckFlag] as bool? ?? false;
    final bool explicitVersionCheckPassed =
        topLevelResults.wasParsed(FlutterGlobalOptions.kVersionCheckFlag) && versionCheckFlag;
    if (explicitVersionCheckPassed) {
      return true;
    }

    // Running the "upgrade" command is already checking, don't check twice.
    // The "daemon" command is a non-interactive JSON-RPC server and should not
    // run git version checks unless explicitly requested.
    if (topLevelResults.command?.name case 'upgrade' || 'daemon') {
      return false;
    }

    // If the same flag appears in any subcommand, we don't want to check for updates.
    //
    // A better solution would be the flag not being in any specific subcommand, just
    // in the top level command, but that would require a more significant refactor
    // and deprecation of the current behaviors.
    //
    // See https://github.com/flutter/flutter/issues/145158.
    if (_machineFlagPresentInAnyCliArg) {
      return false;
    }

    // e.g. `flutter bash-completion` or `flutter zsh-completion`
    final bool isShellCompletionCommand =
        !stdio.hasTerminal && (topLevelResults.command?.name ?? '').endsWith('-completion');
    if (isShellCompletionCommand || botDetector.isRunningOnBot) {
      return false;
    }

    // Otherwise, check for updates based on the flag which is typically set by default.
    return versionCheckFlag;
  }

  @override
  Future<void> runCommand(ArgResults topLevelResults) async {
    final ToolContext(
      :Artifacts artifacts,
      :Cache cache,
      :FlutterVersion flutterVersion,
      :LocalEngineLocator localEngineLocator,
      :Logger logger,
      :OperatingSystemUtils os,
      :OutputPreferences outputPreferences,
      :Platform platform,
      :Stdio stdio,
      :SystemClock systemClock,
      :UserMessages userMessages,
    ) = toolContext;

    // If the flag for enabling or disabling telemetry is passed in,
    // we will return out
    if (topLevelResults.wasParsed(FlutterGlobalOptions.kDisableAnalyticsFlag) ||
        topLevelResults.wasParsed(FlutterGlobalOptions.kEnableAnalyticsFlag)) {
      return;
    }

    // Don't set wrapColumns unless the user said to: if it's set, then all
    // wrapping will occur at this width explicitly, and won't adapt if the
    // terminal size changes during a run.
    int? wrapColumn;
    if (topLevelResults.wasParsed(FlutterGlobalOptions.kWrapColumnOption)) {
      try {
        wrapColumn = int.parse(topLevelResults[FlutterGlobalOptions.kWrapColumnOption] as String);
        if (wrapColumn < 0) {
          throwToolExit(
            userMessages.runnerWrapColumnInvalid(
              topLevelResults[FlutterGlobalOptions.kWrapColumnOption],
            ),
          );
        }
      } on FormatException {
        throwToolExit(
          userMessages.runnerWrapColumnParseError(
            topLevelResults[FlutterGlobalOptions.kWrapColumnOption],
          ),
        );
      }
    }

    // If we're not writing to a terminal with a defined width, then don't wrap
    // anything, unless the user explicitly said to. AI coding agents often run
    // the tool in a pseudo-terminal, but read its output as a whole, so wrapping
    // only splits lines such as error messages; don't wrap for them either.
    final bool useWrapping = topLevelResults.wasParsed(FlutterGlobalOptions.kWrapFlag)
        ? topLevelResults[FlutterGlobalOptions.kWrapFlag] as bool
        : stdio.terminalColumns != null &&
              AiAgent.detectAgentName(platform.environment) == null &&
              topLevelResults[FlutterGlobalOptions.kWrapFlag] as bool;
    final showColor = topLevelResults[FlutterGlobalOptions.kColorFlag] as bool?;
    outputPreferences.configure(
      showColor: showColor,
      wrapColumn: wrapColumn,
      wrapText: useWrapping,
    );

    _updateArgParser(wrapColumn: useWrapping ? (wrapColumn ?? stdio.terminalColumns) : null);

    if (((topLevelResults[FlutterGlobalOptions.kShowTestDeviceFlag] as bool?) ?? false) ||
        topLevelResults[FlutterGlobalOptions.kDeviceIdOption] ==
            FlutterTesterDevices.kTesterDeviceId) {
      FlutterTesterDevices.showFlutterTesterDevice = true;
    }
    if (((topLevelResults[FlutterGlobalOptions.kShowWebServerDeviceFlag] as bool?) ?? false) ||
        topLevelResults[FlutterGlobalOptions.kDeviceIdOption] ==
            WebServerDevice.kWebServerDeviceId) {
      WebServerDevice.showWebServerDevice = true;
    }

    // Set up the tooling configuration.
    final EngineBuildPaths? engineBuildPaths = await localEngineLocator.findEnginePath(
      engineSourcePath: topLevelResults[FlutterGlobalOptions.kLocalEngineSrcPathOption] as String?,
      localEngine: topLevelResults[FlutterGlobalOptions.kLocalEngineOption] as String?,
      localHostEngine: topLevelResults[FlutterGlobalOptions.kLocalEngineHostOption] as String?,
      localWebSdk: topLevelResults[FlutterGlobalOptions.kLocalWebSDKOption] as String?,
      packagePath: topLevelResults[FlutterGlobalOptions.kPackagesOption] as String?,
    );
    if (engineBuildPaths != null) {
      final Artifacts localArtifacts = Artifacts.getLocalEngine(
        engineBuildPaths,
        toolContext: toolContext,
      );
      // Update the artifacts the commands were created with.
      if (artifacts is DeferredArtifacts) {
        artifacts.resolve(localArtifacts);
      }
    }

    logger.quiet = (topLevelResults[FlutterGlobalOptions.kQuietFlag] as bool?) ?? false;

    if (platform.environment['FLUTTER_ALREADY_LOCKED'] != 'true') {
      await cache.lock();
    }

    if ((topLevelResults[FlutterGlobalOptions.kSuppressAnalyticsFlag] as bool?) ?? false) {
      analytics.suppressTelemetry();
    }

    if (!((topLevelResults[FlutterGlobalOptions.kExtensionsFlag] as bool?) ?? true)) {
      _extensionManager.disable();
    }

    // Required to support `flutter --version` before artifacts are cached.
    await cache.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.informative});

    flutterVersion.ensureVersionFile();
    if (await _shouldCheckForUpdates(topLevelResults)) {
      await flutterVersion.checkFlutterVersionFreshness();
    }

    // See if the user specified a specific device.
    final specifiedDeviceId = topLevelResults[FlutterGlobalOptions.kDeviceIdOption] as String?;
    if (specifiedDeviceId != null) {
      deviceManager.specifiedDeviceId = specifiedDeviceId;
    }

    final bool topLevelMachineFlag =
        topLevelResults[FlutterGlobalOptions.kMachineFlag] as bool? ?? false;
    if ((topLevelResults[FlutterGlobalOptions.kVersionFlag] as bool?) ?? false) {
      analytics.send(
        Event.flutterCommandResult(
          commandPath: 'version',
          result: 'success',
          commandHasTerminal: stdio.hasTerminal,
          hostArch: os.hostPlatform.cliName,
        ),
      );
      final FlutterVersion version = flutterVersion.fetchTagsAndGetVersion(clock: systemClock);
      final String status;
      if (topLevelMachineFlag) {
        final Map<String, Object> jsonOut = version.toJson();
        jsonOut['flutterRoot'] = cache.flutterRoot;
        status = const JsonEncoder.withIndent('  ').convert(jsonOut);
      } else {
        status = version.toString();
      }
      logger.printStatus(status);
      return;
    }
    if (topLevelMachineFlag && topLevelResults.command?.name != 'analyze') {
      throwToolExit(
        'The "--machine" flag is only valid with the "--version" flag or the "analyze --suggestions" command.',
        exitCode: 2,
      );
    }

    // TODO(bkonyi): can this be removed and passed solely via DebuggingOptions?
    final bool shouldPrintDtdUri =
        topLevelResults[FlutterGlobalOptions.kPrintDtd] as bool? ?? false;
    if (shouldPrintDtdUri) {
      devtoolsLauncher.printDtdUri = shouldPrintDtdUri;
    }

    await super.runCommand(topLevelResults);
  }

  /// Get the root directories of the repo - the directories containing Dart packages.
  List<String> getRepoRoots() {
    final ToolContext(:Cache cache, :FileSystem fs) = toolContext;
    final String root = fs.path.absolute(cache.flutterRoot);
    // not bin, and not the root
    return <String>['dev', 'examples', 'packages'].map<String>((String item) {
      return fs.path.join(root, item);
    }).toList();
  }

  /// Get all pub packages in the Flutter repo.
  List<Directory> getRepoPackages() {
    final FileSystem fs = toolContext.fs;
    return getRepoRoots()
        .expand<String>((String root) => _gatherProjectPaths(fs, root))
        .map<Directory>((String dir) => fs.directory(dir))
        .toList();
  }

  /// Directory names to skip when scanning repository packages to avoid
  /// traversing build caches and generated artifacts.
  static const _ignoredDirectoryNames = <String>{'.dart_tool', 'build'};

  static List<String> _gatherProjectPaths(FileSystem fs, String rootPath) {
    if (fs.isFileSync(fs.path.join(rootPath, '.dartignore'))) {
      return <String>[];
    }
    final Directory directory = fs.directory(rootPath);
    if (!directory.existsSync()) {
      return <String>[];
    }

    final List<String> projectPaths = directory.listSync(followLinks: false).expand((
      FileSystemEntity entity,
    ) {
      if (entity is Directory && !_ignoredDirectoryNames.contains(fs.path.basename(entity.path))) {
        return _gatherProjectPaths(fs, entity.path);
      }
      return <String>[];
    }).toList();

    if (fs.isFileSync(fs.path.join(rootPath, 'pubspec.yaml'))) {
      projectPaths.add(rootPath);
    }

    return projectPaths;
  }
}
