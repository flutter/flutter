// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';

import '../base/bot_detector.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/process.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart';
import '../web/web_options.dart';
import '../widget_preview/analytics.dart';
import '../widget_preview/dtd_types.dart';
import '../widget_preview/preview_session_client.dart';
import '../widget_preview/utils.dart';

/// Shared base class for all `flutter widget-preview` subcommands.
abstract base class WidgetPreviewSubCommandBase extends FlutterCommand {
  WidgetPreviewSubCommandBase({required super.toolContext, super.applicationPackages});

  FileSystem get fs => toolContext.fs;
  Logger get logger => toolContext.logger;
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;

  /// Resolves the Flutter workspace root project (and optional positional
  /// directory argument, when [allowPositionalDirectory] is `true`).
  ({Directory? explicitProjectDirectory, FlutterProject rootProject}) resolveRootProject({
    bool allowPositionalDirectory = true,
  }) {
    Directory? explicitProjectDirectory;
    final Directory projectDir;
    if (allowPositionalDirectory) {
      final ArgResults results = argResults!;
      if (results.rest case <String>[final String directory]) {
        projectDir = fs.directory(directory);
        if (!projectDir.existsSync()) {
          throwToolExit('Could not find ${projectDir.path}.');
        }
        explicitProjectDirectory = projectDir;
      } else if (results.rest.length > 1) {
        throwToolExit('Only one directory should be provided.');
      } else {
        projectDir = fs.currentDirectory;
      }
    } else {
      projectDir = fs.currentDirectory;
    }
    final FlutterProject project = validateFlutterProjectForPreview(
      resolveDirectoryLinks(projectDir),
    );
    final FlutterProject? workspaceRoot = project.workspaceRoot;
    if (workspaceRoot != null) {
      logger.printTrace('Found workspace root at ${workspaceRoot.directory.path}');
      return (explicitProjectDirectory: explicitProjectDirectory, rootProject: workspaceRoot);
    }
    return (explicitProjectDirectory: explicitProjectDirectory, rootProject: project);
  }

  FlutterProject getRootProject() => resolveRootProject().rootProject;

  FlutterProject validateFlutterProjectForPreview(Directory directory) {
    logger.printTrace('Verifying that ${directory.path} is a Flutter project.');
    final FlutterProject flutterProject = projectFactory.fromDirectory(directory);
    if (!flutterProject.pubspecFile.existsSync()) {
      throwToolExit('${flutterProject.directory.path} is not a valid Flutter project.');
    }
    return flutterProject;
  }
}

abstract base class _WidgetPreviewCliSubCommand extends WidgetPreviewSubCommandBase {
  _WidgetPreviewCliSubCommand({
    required super.toolContext,
    @visibleForTesting this.sessionClientOverride,
  }) {
    argParser.addDescriptor(CommonOptions.machine, hide: false);
  }

  static const kSync = 'sync';

  static const _kCodeKey = 'code';
  static const _kDefaultCommandFailedMessage = 'Command failed.';
  static const _kErrorKey = 'error';
  static const _kPreviewIdKey = 'previewId';

  static const dtdUrlOption = StringOptionDescriptor(
    name: WidgetPreviewOptions.kDtdUrl,
    help:
        'The address of an existing Dart Tooling Daemon instance to connect to '
        '(for example, from a running headless daemon).',
  );

  static const syncOption = FlagOptionDescriptor(
    name: kSync,
    defaultsTo: true,
    help:
        'Synchronize on-disk edits and reload the previewer before querying '
        'previews.',
  );

  @visibleForTesting
  final WidgetPreviewSessionClient? sessionClientOverride;

  WidgetPreviewSessionClient _createOrGetClient() =>
      sessionClientOverride ?? WidgetPreviewSessionClient(toolContext: toolContext);

  String? get _machineErrorPreviewId => null;

  @override
  bool get shouldUpdateCache => false;

  @override
  Future<FlutterCommandResult> verifyThenRunCommand(String? commandPath) async {
    final bool machine = getValue(CommonOptions.machine);
    try {
      return await super.verifyThenRunCommand(commandPath);
    } on RpcException catch (error) {
      final String message = error.message.isNotEmpty ? error.message : error.toString();
      if (machine) {
        _writeMachineError(code: error.code, message: message, previewId: _machineErrorPreviewId);
        throw ProcessExit(1);
      }
      throwToolExit(message);
    } on ToolExit catch (error) {
      if (machine) {
        _writeMachineError(
          message: error.message ?? _kDefaultCommandFailedMessage,
          previewId: _machineErrorPreviewId,
        );
        throw ProcessExit(error.exitCode ?? 1);
      }
      rethrow;
    }
  }

  void _writeMachineError({required String message, int? code, String? previewId}) {
    toolContext.stdio.stdout.writeln(
      jsonEncode(<String, Object?>{
        _kErrorKey: message,
        _kCodeKey: ?code,
        _kPreviewIdKey: ?previewId,
      }),
    );
  }
}

/// Lists discovered widget previews in the current Flutter project.
final class WidgetPreviewListCommand extends _WidgetPreviewCliSubCommand {
  WidgetPreviewListCommand({
    required super.toolContext,
    @visibleForTesting super.sessionClientOverride,
    bool verbose = false,
  }) {
    argParser.addDescriptors(_listOptions, verboseHelp: verbose);
  }

  /// Subcommand name for `flutter widget-preview list`.
  static const kList = 'list';

  static const _kFile = 'file';

  static const _fileOption = StringOptionDescriptor(
    name: _kFile,
    help:
        'Filter listed widget previews to those defined in the specified file '
        'path or package URI.',
  );

  static const _listOptions = <OptionDescriptor<Object?>>[
    _fileOption,
    _WidgetPreviewCliSubCommand.dtdUrlOption,
    _WidgetPreviewCliSubCommand.syncOption,
  ];

  @override
  String get description => 'Lists widget previews in the current project.';

  @override
  String get name => kList;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(:Logger logger, :Stdio stdio) = toolContext;
    final WidgetPreviewSessionClient client = _createOrGetClient();
    final stopwatch = Stopwatch()..start();
    final (:Directory? explicitProjectDirectory, :FlutterProject rootProject) =
        resolveRootProject();
    final String? fileUri = client.resolveFileFilter(
      getValue(_fileOption),
      explicitProjectDirectory: explicitProjectDirectory,
    );
    final PreviewListResponse response = await client.listPreviewsForProject(
      analytics: analytics,
      dtdUrl: getValue(_WidgetPreviewCliSubCommand.dtdUrlOption),
      fileUri: fileUri,
      rootProject: rootProject,
      sync: getValue(_WidgetPreviewCliSubCommand.syncOption),
    );
    WidgetPreviewAnalytics(analytics: analytics).reportListCompleted(
      elapsedMilliseconds: stopwatch.elapsedMilliseconds,
      previewCount: response.previews.length,
    );

    if (getValue(CommonOptions.machine)) {
      stdio.stdout.writeln(jsonEncode(response.toJson()));
    } else {
      _printHumanPreviewList(logger, response);
    }
    return FlutterCommandResult.success();
  }

  static void _printHumanPreviewList(Logger logger, PreviewListResponse response) {
    final List<PreviewEntry> previews = response.previews;
    if (previews.isEmpty) {
      logger.printStatus('No widget previews found.');
      return;
    }
    logger.printStatus('Found ${previews.length} widget preview(s):');
    for (final entry in previews) {
      final namePart = entry.name != null ? ' "${entry.name}"' : '';
      final sizePart = (entry.width != null || entry.height != null)
          ? ' (${entry.width ?? '?'}x${entry.height ?? '?'})'
          : '';
      final statusPart = entry.hasError ? ' [ERROR: ${entry.errorMessage ?? 'invalid'}]' : '';
      logger.printStatus('  - ${entry.id} [${entry.group}]$namePart$sizePart$statusPart');
    }
  }
}

/// Captures an off-screen rendered snapshot and structured diagnostics for a
/// single widget preview.
final class WidgetPreviewSnapshotCommand extends _WidgetPreviewCliSubCommand {
  WidgetPreviewSnapshotCommand({
    required super.toolContext,
    @visibleForTesting super.sessionClientOverride,
    bool verbose = false,
  }) {
    argParser.addDescriptors(_snapshotOptions, verboseHelp: verbose);
  }

  /// Subcommand name for `flutter widget-preview snapshot`.
  static const kSnapshot = 'snapshot';

  static const _kBrightness = 'brightness';
  static const _kDaemon = 'daemon';
  static const _kDarkBrightness = 'dark';
  static const _kHeight = 'height';
  static const _kImage = 'image';
  static const _kLightBrightness = 'light';
  static const _kMaxPumpMs = 2000;
  static const _kOutput = 'output';
  static const _kPixelRatio = 'pixel-ratio';
  static const _kPumpMs = 'pump-ms';
  static const _kTextScaleFactor = 'text-scale-factor';
  static const _kWidth = 'width';

  static const _widthOption = StringOptionDescriptor(
    name: _kWidth,
    help: 'Override the width of the preview in logical pixels.',
  );

  static const _heightOption = StringOptionDescriptor(
    name: _kHeight,
    help: 'Override the height of the preview in logical pixels.',
  );

  static const _brightnessOption = StringOptionDescriptor(
    name: _kBrightness,
    help: 'Override the theme brightness ("light" or "dark").',
  );

  static const _pixelRatioOption = StringOptionDescriptor(
    name: _kPixelRatio,
    help: 'Override the device pixel ratio used when rendering the snapshot.',
  );

  static const _pumpMsOption = StringOptionDescriptor(
    name: _kPumpMs,
    help: 'Optional settle delay in milliseconds (0-2000) before capturing the snapshot.',
  );

  static const _textScaleFactorOption = StringOptionDescriptor(
    name: _kTextScaleFactor,
    help: 'Override the text scale factor used when rendering the preview.',
  );

  static const _imageOption = FlagOptionDescriptor(
    name: _kImage,
    defaultsTo: true,
    help: 'Whether to include the rendered PNG image in the output.',
  );

  static const _outputOption = StringOptionDescriptor(
    name: _kOutput,
    abbr: 'o',
    help: 'Write the captured PNG image to the specified file path.',
  );

  static const _daemonOption = NullableFlagOptionDescriptor(
    name: _kDaemon,
    help:
        'Reuse or start a background headless daemon for faster subsequent '
        'snapshots (defaults to on locally and off on CI).',
  );

  static const _snapshotOptions = <OptionDescriptor<Object?>>[
    _WidgetPreviewCliSubCommand.dtdUrlOption,
    _daemonOption,
    _widthOption,
    _heightOption,
    _brightnessOption,
    _pixelRatioOption,
    _pumpMsOption,
    _textScaleFactorOption,
    _imageOption,
    _WidgetPreviewCliSubCommand.syncOption,
    _outputOption,
    WidgetPreviewOptions.buildHooksOption,
    WebOptions.webBrowserFlags,
  ];

  @override
  String? get _machineErrorPreviewId =>
      argResults?.rest.length == 1 ? argResults!.rest.single : null;

  @override
  String get description =>
      'Captures a snapshot and diagnostics for a widget preview.\n\n'
      'Automatically reuses or starts a warm per-project headless daemon locally '
      '(shuts down after 15 minutes of inactivity; defaults to one-shot on CI '
      'unless --$_kDaemon is passed). Pass '
      '--no-$_kDaemon for a one-shot session, '
      '--${WidgetPreviewOptions.kDtdUrl} to target a running DTD instance, '
      'or run "flutter widget-preview stop" to stop the daemon.';

  @override
  String get invocation => '${super.invocation} <preview-id-or-name>';

  @override
  String get name => kSnapshot;

  double? _parsePositiveDoubleOption(StringOptionDescriptor descriptor) {
    final String? raw = getValue(descriptor);
    if (raw == null) {
      return null;
    }
    final double? parsed = double.tryParse(raw);
    if (parsed == null || !parsed.isFinite || parsed <= 0) {
      throwToolExit(
        'Invalid value for "--${descriptor.name}": "$raw". '
        'Must be a positive finite number.',
      );
    }
    return parsed;
  }

  int? _parsePumpMsOption() {
    final String? raw = getValue(_pumpMsOption);
    if (raw == null) {
      return null;
    }
    final int? parsed = int.tryParse(raw);
    if (parsed == null || parsed < 0 || parsed > _kMaxPumpMs) {
      throwToolExit(
        'Invalid value for "--$_kPumpMs": "$raw". '
        'Must be an integer between 0 and $_kMaxPumpMs.',
      );
    }
    return parsed;
  }

  String? _parseBrightnessOption() {
    final String? raw = getValue(_brightnessOption);
    if (raw == null) {
      return null;
    }
    if (raw != _kLightBrightness && raw != _kDarkBrightness) {
      throwToolExit(
        'Invalid value for "--$_kBrightness": "$raw". '
        'Allowed values are "$_kLightBrightness" and "$_kDarkBrightness".',
      );
    }
    return raw;
  }

  List<String> _collectLocalEngineGlobalArgs() {
    final ArgResults? global = globalResults;
    if (global == null) {
      return const <String>[];
    }
    const localEngineOptions = <String>[
      FlutterGlobalOptions.kLocalEngineSrcPathOption,
      FlutterGlobalOptions.kLocalEngineOption,
      FlutterGlobalOptions.kLocalEngineHostOption,
      FlutterGlobalOptions.kLocalWebSDKOption,
    ];
    return <String>[
      for (final String option in localEngineOptions)
        if (global.options.contains(option) && global[option] is String)
          '--$option=${global[option] as String}',
    ];
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(:BotDetector botDetector, :FileSystem fs, :Logger logger, :Stdio stdio) =
        toolContext;
    final String previewId = switch (argResults?.rest) {
      <String>[final String id] => id,
      <String>[_, _, ...] => throwToolExit('Only one preview ID should be provided.'),
      _ => throwToolExit('A preview ID or name must be provided.'),
    };
    final WidgetPreviewSessionClient client = _createOrGetClient();
    final stopwatch = Stopwatch()..start();
    final double? width = _parsePositiveDoubleOption(_widthOption);
    final double? height = _parsePositiveDoubleOption(_heightOption);
    final double? pixelRatio = _parsePositiveDoubleOption(_pixelRatioOption);
    final int? pumpMs = _parsePumpMsOption();
    final double? textScaleFactor = _parsePositiveDoubleOption(_textScaleFactorOption);
    final String? brightness = _parseBrightnessOption();
    final bool reuseDaemon = getValue(_daemonOption) ?? !botDetector.isRunningOnBot;
    final bool includeImageInStdout = getValue(_imageOption);
    final String? outputPath = getValue(_outputOption);
    if (outputPath != null && outputPath.trim().isEmpty) {
      throwToolExit('Invalid value for "--$_kOutput": must be a non-empty file path.');
    }
    final hasOutputFile = outputPath != null;

    final (explicitProjectDirectory: _, :FlutterProject rootProject) = resolveRootProject(
      allowPositionalDirectory: false,
    );

    final CapturePreviewResponse response = await client.withSession(
      buildHooks: getValue(WidgetPreviewOptions.buildHooksOption),
      dtdUrl: getValue(_WidgetPreviewCliSubCommand.dtdUrlOption),
      globalFlutterArgs: _collectLocalEngineGlobalArgs(),
      reuseDaemon: reuseDaemon,
      rootProject: rootProject,
      webBrowserFlags: getValue(WebOptions.webBrowserFlags),
      action: (WidgetPreviewActiveSession session) => client.capturePreview(
        brightness: brightness,
        height: height,
        includeImage: includeImageInStdout || hasOutputFile,
        pixelRatio: pixelRatio,
        previewId: previewId,
        pumpMs: pumpMs,
        session: session,
        sync: getValue(_WidgetPreviewCliSubCommand.syncOption),
        textScaleFactor: textScaleFactor,
        width: width,
      ),
    );

    if (hasOutputFile && response.imageBase64 != null) {
      final File outputFile = fs.file(outputPath);
      outputFile.parent.createSync(recursive: true);
      outputFile.writeAsBytesSync(base64.decode(response.imageBase64!));
    }

    final CapturePreviewResponse outputResponse = includeImageInStdout
        ? response
        : response.withoutImage();

    if (getValue(CommonOptions.machine)) {
      stdio.stdout.writeln(jsonEncode(outputResponse.toJson()));
    } else {
      _printHumanSnapshot(
        logger,
        outputPath: hasOutputFile && response.imageBase64 != null ? outputPath : null,
        response: outputResponse,
      );
    }

    WidgetPreviewAnalytics(analytics: analytics).reportSnapshotCompleted(
      elapsedMilliseconds: stopwatch.elapsedMilliseconds,
      hasErrors: outputResponse.hasErrors,
    );

    if (outputResponse.hasErrors) {
      throw ProcessExit(1);
    }
    return FlutterCommandResult.success();
  }

  static void _printHumanSnapshot(
    Logger logger, {
    required CapturePreviewResponse response,
    String? outputPath,
  }) {
    final nameSuffix = response.name != null ? ' (${response.name})' : '';
    logger.printStatus(
      'Captured preview ${response.previewId}$nameSuffix '
      '(${response.renderedWidth}x${response.renderedHeight} @ '
      '${response.pixelRatio}x).',
    );
    if (outputPath != null) {
      logger.printStatus('Saved snapshot to $outputPath.');
    }
    for (final PreviewDiagnostic diagnostic in response.diagnostics) {
      logger.printError(
        '[${diagnostic.phase.name}/${diagnostic.kind.wireValue}] '
        '${diagnostic.summary}',
      );
    }
  }
}

/// Stops the running per-project widget preview daemon.
final class WidgetPreviewStopCommand extends _WidgetPreviewCliSubCommand {
  WidgetPreviewStopCommand({
    required super.toolContext,
    @visibleForTesting super.sessionClientOverride,
    bool verbose = false,
  }) {
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      _WidgetPreviewCliSubCommand.dtdUrlOption,
    ], verboseHelp: verbose);
  }

  /// Subcommand name for `flutter widget-preview stop`.
  static const kStop = 'stop';

  static const _kStoppedKey = 'stopped';

  @override
  String get description => 'Stops the running widget preview daemon for the current project.';

  @override
  String get name => kStop;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(:Logger logger, :Stdio stdio) = toolContext;
    final WidgetPreviewSessionClient client = _createOrGetClient();
    final FlutterProject rootProject = getRootProject();
    final bool stopped = await client.stopSession(
      dtdUrl: getValue(_WidgetPreviewCliSubCommand.dtdUrlOption),
      rootProject: rootProject,
    );
    if (getValue(CommonOptions.machine)) {
      stdio.stdout.writeln(jsonEncode(<String, Object?>{_kStoppedKey: stopped}));
    } else if (stopped) {
      logger.printStatus('Stopped widget preview daemon.');
    } else {
      logger.printStatus('No active widget preview daemon found.');
    }
    return FlutterCommandResult.success();
  }
}
