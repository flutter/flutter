// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart' show Option;
import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;
import 'package:meta/meta.dart';

import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/common.dart' show throwToolExit;
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../build_info.dart';
import '../build_system/targets/extension.dart';
import '../cache.dart';
import '../convert.dart';
import '../experimental/extension_artifact_manager.dart';
import '../experimental/extension_build_manager.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;
import '../web/web_options.dart';
import 'build_aar.dart';
import 'build_apk.dart';
import 'build_appbundle.dart';
import 'build_bundle.dart';
import 'build_ios.dart';
import 'build_ios_framework.dart';
import 'build_linux.dart';
import 'build_macos.dart';
import 'build_macos_framework.dart';
import 'build_swift_package.dart';
import 'build_web.dart';
import 'build_windows.dart';
import 'darwin_add_to_app.dart';

/// Dependencies required by [BuildCommand] and all of its subcommands.
abstract interface class BuildCommandContext
    implements
        BuildAarCommandContext,
        BuildApkCommandContext,
        BuildAppBundleCommandContext,
        BuildBundleCommandContext,
        BuildFrameworkCommandContext,
        BuildIOSCommandContext,
        BuildLinuxCommandContext,
        BuildMacosCommandContext,
        BuildSwiftPackageContext,
        BuildWebCommandContext,
        BuildWindowsCommandContext,
        ExtensionBuildSubCommandContext {}

class BuildCommand extends FlutterCommand<BuildCommandContext> {
  BuildCommand({required super.context, super.verboseHelp = false}) {
    final codesign = DarwinAddToAppCodesigning.fromContexts(
      appleContext: context.appleContext,
      toolContext: context.toolContext,
    );
    _addSubcommand(BuildAarCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildApkCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildAppBundleCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildIOSCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(
      BuildIOSFrameworkCommand(codesign: codesign, context: context, verboseHelp: verboseHelp),
    );
    _addSubcommand(
      BuildMacOSFrameworkCommand(codesign: codesign, context: context, verboseHelp: verboseHelp),
    );
    _addSubcommand(
      BuildSwiftPackage(codesign: codesign, context: context, verboseHelp: verboseHelp),
    );

    _addSubcommand(BuildIOSArchiveCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildBundleCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildWebCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildMacosCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildLinuxCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildWindowsCommand(context: context, verboseHelp: verboseHelp));
  }

  @override
  Future<void> initializeDynamicOptions() async {
    final ExtensionBuildManager extensionBuildManager = context.extensionBuildManager;
    final List<ExtensionBuildTarget> targets = await extensionBuildManager.getBuildTargets();
    for (final target in targets) {
      if (!subcommands.containsKey(target.name)) {
        _addSubcommand(
          ExtensionBuildSubCommand(target: target, context: context, verboseHelp: verboseHelp),
        );
      } else {
        final String extensionName = extensionBuildManager.extensionNameForBuildTarget(target.name);
        context.logger.printWarning(
          'Skipping custom build target "${target.name}" from extension "$extensionName" because a subcommand with that name already exists.',
        );
      }
    }
  }

  void _addSubcommand(BuildSubCommand<PubAndToolingCommandContext> command) {
    if (command.supported) {
      addSubcommand(command);
    }
  }

  @override
  final String name = 'build';

  @override
  final String description = 'Build an executable app or install bundle.';

  @override
  String get category => FlutterCommandCategory.project;

  @override
  Future<FlutterCommandResult> runCommand() async => FlutterCommandResult.fail();
}

abstract class BuildSubCommand<C extends PubAndToolingCommandContext> extends FlutterCommand<C>
    with PubAndToolingCommandMixin<C> {
  BuildSubCommand({required super.verboseHelp, super.outputPreferences, required super.context}) {
    requiresPubspecYaml();
    CommonOptions.fatalWarnings.addTo(argParser, verboseHelp: verboseHelp);
  }

  @protected
  Logger get logger => context.logger;

  /// Whether this command is supported and should be shown.
  bool get supported => true;
}

/// Dependencies required by [ExtensionBuildSubCommand].
abstract interface class ExtensionBuildSubCommandContext
    implements
        ArtifactsProvider,
        ExtensionArtifactManagerProvider,
        ExtensionBuildManagerProvider,
        PubAndToolingCommandContext {}

/// A dynamically registered `flutter build` subcommand backed by a tool extension.
class ExtensionBuildSubCommand extends BuildSubCommand<ExtensionBuildSubCommandContext> {
  ExtensionBuildSubCommand({
    required this.target,
    required super.context,
    required super.verboseHelp,
  }) {
    registerOptionBundle(BuildModeOptionsBundle.forModes(target.supportedBuildModes));
    registerOptionBundle(const CommonBuildOptionsBundle());
    registerOptionBundle(const DartCompileOptionsBundle());
    argParser.addDescriptors(<OptionDescriptor<Object?>>[
      if (target.supportsFlavors) BuildInfoOptions.flavor,
      BuildInfoOptions.splitDebugInfo,
      BuildInfoOptions.obfuscate,
      BuildInfoOptions.extraFrontEndOptions,
      BuildInfoOptions.extraGenSnapshotOptions,
      BuildInfoOptions.trackWidgetCreation,
      if (target.supportsSizeAnalysis) ...const <OptionDescriptor<Object?>>[
        BuildInfoOptions.analyzeSize,
        BuildInfoOptions.codeSizeDirectory,
      ],
    ], verboseHelp: verboseHelp);

    if (target.targetPlatforms.length > 1) {
      argParser.addOption(
        _targetPlatformOption,
        allowed: target.targetPlatforms,
        defaultsTo: target.targetPlatforms.first,
        help: 'The target platform for which the app is compiled.',
      );
    }

    final String extensionName = context.extensionBuildManager.extensionNameForBuildTarget(
      target.name,
    );
    for (final ExtensionFlag flag in target.flags) {
      if (_registerCustomOption(
        extensionName: extensionName,
        isNegatableFlag: flag.negatable,
        kind: 'flag',
        name: flag.name,
        register: () => argParser.addFlag(
          flag.name,
          defaultsTo: flag.defaultsTo,
          help: flag.help,
          hide: !verboseHelp && (flag.hide || flag.deprecated != null),
          negatable: flag.negatable,
        ),
      )) {
        _registeredFlags.add(flag);
      }
    }

    for (final ExtensionOption option in target.options) {
      if (_registerCustomOption(
        extensionName: extensionName,
        isNegatableFlag: false,
        kind: 'option',
        name: option.name,
        register: () => argParser.addOption(
          option.name,
          allowed: option.allowed,
          allowedHelp: option.allowedHelp,
          defaultsTo: option.defaultsTo,
          help: option.help,
          hide: !verboseHelp && (option.hide || option.deprecated != null),
          mandatory: option.mandatory,
          valueHelp: option.valueHelp,
        ),
      )) {
        _registeredOptions.add(option);
      }
    }
  }

  static const String _targetPlatformOption = 'target-platform';

  // Built-in option names read via OptionDescriptor.getValue/wasParsed/hasOption
  // in FlutterCommand.{verifyThenRunCommand,getBuildMode,getBuildInfo,
  // _updateCacheAndValidate} even when omitted from argParser for a specific
  // target capability profile.
  static final _reservedBuiltInOptions = <String>{
    BuildInfoOptions.analyzeSize.name,
    BuildInfoOptions.androidGradleDaemon.name,
    BuildInfoOptions.androidProjectArg.name,
    BuildInfoOptions.androidProjectCacheDir.name,
    BuildInfoOptions.androidSkipBuildDependencyValidation.name,
    BuildInfoOptions.assumeInitializeFromDillUpToDate.name,
    BuildInfoOptions.codeSizeDirectory.name,
    BuildInfoOptions.fileSystemRoot.name,
    BuildInfoOptions.fileSystemScheme.name,
    BuildInfoOptions.flavor.name,
    BuildInfoOptions.frontendServerStarterPath.name,
    BuildInfoOptions.initializeFromDill.name,
    BuildInfoOptions.performanceMeasurementFile.name,
    CommonOptions.debugMode.name,
    CommonOptions.deviceConnection.name,
    CommonOptions.deviceTimeout.name,
    CommonOptions.jitReleaseMode.name,
    CommonOptions.localWebSdk.name,
    CommonOptions.machine.name,
    CommonOptions.offline.name,
    CommonOptions.profileMode.name,
    CommonOptions.releaseMode.name,
    DebuggingOptionDescriptors.enableHcpp.name,
    DebuggingOptionDescriptors.enableImpeller.name,
    WebOptions.deprecatedJsInterop.name,
    WebOptions.webResourcesCdn.name,
  };

  final _registeredFlags = <ExtensionFlag>[];
  final _registeredOptions = <ExtensionOption>[];

  /// The custom build target definition provided by the tool extension.
  final ExtensionBuildTarget target;

  @override
  String get name => target.name;

  @override
  String get description => target.description;

  bool _registerCustomOption({
    required String extensionName,
    required bool isNegatableFlag,
    required String kind,
    required String name,
    required void Function() register,
  }) {
    final bool collidesWithExisting =
        _reservedBuiltInOptions.contains(name) || argParser.findByNameOrAlias(name) != null;
    var collidesWithNegated = false;
    if (name.startsWith('no-')) {
      final String baseName = name.substring(3);
      final Option? existing = argParser.findByNameOrAlias(baseName);
      collidesWithNegated =
          _reservedBuiltInOptions.contains(baseName) ||
          (existing != null && existing.isFlag && (existing.negatable ?? false));
    }
    final bool collidesWithNoPrefix =
        isNegatableFlag && argParser.findByNameOrAlias('no-$name') != null;
    if (collidesWithExisting || collidesWithNegated || collidesWithNoPrefix) {
      logger.printWarning(
        'Skipping custom build $kind "--$name" on build target "${target.name}" '
        'from extension "$extensionName" because an option with that name already exists.',
      );
      return false;
    }
    try {
      register();
    } on ArgumentError catch (e) {
      logger.printWarning(
        'Skipping invalid custom build $kind "--$name" on build target "${target.name}" '
        'from extension "$extensionName": ${e.message}',
      );
      return false;
    }
    return true;
  }

  @override
  Future<void> validateCommand() async {
    for (final ExtensionOption option in _registeredOptions) {
      if (option.mandatory && !argResults!.wasParsed(option.name)) {
        usageException('Option "--${option.name}" is mandatory.');
      }
    }
    await super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ExtensionBuildSubCommandContext(
      :Artifacts artifacts,
      :Cache cache,
      :Config config,
      :ExtensionArtifactManager? extensionArtifactManager,
      :ExtensionBuildManager extensionBuildManager,
      :FileSystem fs,
    ) = context;

    for (final (String name, String? deprecated) in <(String, String?)>[
      for (final ExtensionFlag flag in _registeredFlags) (flag.name, flag.deprecated),
      for (final ExtensionOption option in _registeredOptions) (option.name, option.deprecated),
    ]) {
      if (deprecated != null && argResults!.wasParsed(name)) {
        logger.printWarning('Warning: "--$name" is deprecated: $deprecated');
      }
    }
    final String? selectedTargetPlatform = target.targetPlatforms.length > 1
        ? stringArg(_targetPlatformOption)
        : target.targetPlatforms.firstOrNull;
    final Map<String, ResolvedExtensionArtifact> extensionArtifacts =
        extensionArtifactManager != null
        ? await extensionArtifactManager.ensureArtifactsDownloaded(
            artifactNames: customArtifactNamesForBuildTarget(target),
            extensionName: extensionBuildManager.extensionNameForBuildTarget(target.name),
            targetPlatforms: selectedTargetPlatform != null
                ? <String>{selectedTargetPlatform}
                : null,
          )
        : const <String, ResolvedExtensionArtifact>{};
    final Directory projectDir = fs.currentDirectory;
    final BuildInfo buildInfo = await getBuildInfo();
    final Directory outputDir = resolveExtensionOutputDir(
      buildMode: buildInfo.mode,
      buildOutputDir: projectDir.childDirectory(getBuildDirectory(config, fs)),
      fileSystem: fs,
      projectDir: projectDir,
      target: target,
      targetPlatform: selectedTargetPlatform,
    );
    final Map<String, String> resolvedArtifacts = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: buildInfo.mode,
      extensionArtifacts: extensionArtifacts,
      target: target,
      targetPlatform: selectedTargetPlatform,
    );

    final buildFlags = <String, bool>{
      for (final ExtensionFlag(:String name) in _registeredFlags) name: boolArg(name),
    };
    final buildOptions = <String, String>{
      for (final ExtensionOption(:String name) in _registeredOptions)
        if (stringArg(name) case final String value) name: value,
    };
    final String? targetDeviceId = switch (globalResults?[FlutterGlobalOptions.kDeviceIdOption]) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };
    final ExtensionBuildContext buildContext = createExtensionBuildContext(
      buildFlags: buildFlags,
      buildInfo: buildInfo,
      buildOptions: buildOptions,
      defaultBuildName: project.manifest.buildName,
      defaultBuildNumber: project.manifest.buildNumber,
      fileSystem: fs,
      flutterRoot: fs.directory(cache.flutterRoot).uri,
      includeFlavor: target.supportsFlavors,
      mainPath: fs.file(targetFile).absolute.path,
      outputDir: outputDir,
      projectDir: projectDir,
      resolvedArtifacts: resolvedArtifacts,
      targetDeviceId: targetDeviceId,
      targetPlatform: selectedTargetPlatform,
    );

    final ExtensionBuildResult result;
    try {
      result = await extensionBuildManager.build(context: buildContext, targetName: target.name);
    } on ToolExtensionException catch (e) {
      throwToolExit(e.message.isNotEmpty ? 'Build failed: ${e.message}' : 'Build failed.');
    }

    if (buildContext.codeSizeDirectory case final Uri codeSizeDirectory) {
      await _writeCodeSizeAnalysis(
        codeSizeDirectory: codeSizeDirectory,
        result: result,
        targetPlatform: selectedTargetPlatform!,
      );
    }

    return FlutterCommandResult.success();
  }

  Future<void> _writeCodeSizeAnalysis({
    required Uri codeSizeDirectory,
    required ExtensionBuildResult result,
    required String targetPlatform,
  }) async {
    final ExtensionBuildSubCommandContext(:FileSystem fs, :FileSystemUtils fileSystemUtils) =
        context;
    final Uri? bundleDirectoryUri = result.bundleDirectoryUri;
    if (bundleDirectoryUri == null) {
      throwToolExit(
        'Code size analysis failed for "${target.name}": build did not return a '
        'bundleDirectoryUri.',
      );
    }

    final Directory codeSizeDir = fs.directory(codeSizeDirectory);
    final File codeSizeFile = codeSizeDir.childFile('snapshot.$targetPlatform.json');
    final File precompilerTrace = codeSizeDir.childFile('trace.$targetPlatform.json');
    if (!codeSizeFile.existsSync() || !precompilerTrace.existsSync()) {
      throwToolExit(
        'Code size analysis failed for "${target.name}": expected '
        '"${codeSizeFile.basename}" and "${precompilerTrace.basename}" in '
        '"${codeSizeDir.path}".',
      );
    }

    final Directory bundleDir = fs.directory(bundleDirectoryUri);
    final bool hasAotSnapshot =
        bundleDir.existsSync() &&
        bundleDir
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .any((File file) => file.basename == result.aotSnapshotFileName);
    if (!hasAotSnapshot) {
      throwToolExit(
        'Code size analysis failed for "${target.name}": could not find AOT snapshot '
        '"${result.aotSnapshotFileName}" in bundle directory "${bundleDir.path}".',
      );
    }

    final sizeAnalyzer = SizeAnalyzer(
      fileSystem: fs,
      logger: logger,
      analytics: analytics,
      appFilenamePattern: result.aotSnapshotFileName,
    );
    final Map<String, Object?> output = await sizeAnalyzer.analyzeAotSnapshot(
      aotSnapshot: codeSizeFile,
      outputDirectory: bundleDir,
      precompilerTrace: precompilerTrace,
      type: target.name,
    );

    final File outputFile = fileSystemUtils.getUniqueFile(
      fs.directory(fileSystemUtils.homeDirPath).childDirectory('.flutter-devtools'),
      '$targetPlatform-code-size-analysis',
      'json',
    )..writeAsStringSync(jsonEncode(output));
    logger.printStatus(
      'A summary of your ${target.name} bundle analysis can be found at: ${outputFile.path}',
    );
    logger.printStatus(
      '\nTo analyze your app size in Dart DevTools, run the following command:\n'
      'dart devtools --appSizeBase=${outputFile.path}',
    );
  }
}
