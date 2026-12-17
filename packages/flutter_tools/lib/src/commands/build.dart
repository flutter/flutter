// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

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
  }

  static const String _targetPlatformOption = 'target-platform';

  /// The custom build target definition provided by the tool extension.
  final ExtensionBuildTarget target;

  @override
  String get name => target.name;

  @override
  String get description => target.description;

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
    final String? targetDeviceId = switch (globalResults?[FlutterGlobalOptions.kDeviceIdOption]) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };
    final ExtensionBuildContext buildContext = createExtensionBuildContext(
      buildInfo: buildInfo,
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

  /// Validates the extension's `--analyze-size` outputs, runs
  /// [SizeAnalyzer.analyzeAotSnapshot] for [targetPlatform], and writes the
  /// resulting JSON report to
  /// `~/.flutter-devtools/<targetPlatform>-code-size-analysis_NN.json`.
  ///
  /// [codeSizeDirectory] must contain `snapshot.<targetPlatform>.json` and
  /// `trace.<targetPlatform>.json`, and
  /// [ExtensionBuildResult.bundleDirectoryUri] must point to the unpacked
  /// bundle containing [ExtensionBuildResult.aotSnapshotFileName]. Missing
  /// outputs exit via [throwToolExit].
  ///
  /// Only called when [ExtensionBuildContext.codeSizeDirectory] is non-null.
  /// That requires [ExtensionBuildTarget.supportsSizeAnalysis] and a non-empty
  /// [ExtensionBuildTarget.targetPlatforms] set, so [targetPlatform] is always
  /// present.
  Future<void> _writeCodeSizeAnalysis({
    required Uri codeSizeDirectory,
    required ExtensionBuildResult result,
    required String targetPlatform,
  }) async {
    final ExtensionBuildSubCommandContext(:FileSystem fs, :FileSystemUtils fileSystemUtils) =
        context;
    // bundleDirectoryUri is optional on normal builds, but required when
    // --analyze-size is requested.
    final Uri? bundleDirectoryUri = result.bundleDirectoryUri;
    if (bundleDirectoryUri == null) {
      throwToolExit(
        'Code size analysis failed for "${target.name}": build did not return a '
        'bundleDirectoryUri.',
      );
    }

    // Extensions must write the snapshot profile and precompiler trace as
    // snapshot.<targetPlatform>.json and trace.<targetPlatform>.json. Check up
    // front so a missing file throws a ToolExit instead of a
    // FileSystemException from SizeAnalyzer.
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

    // Check that the bundle directory and AOT snapshot exist before calling
    // SizeAnalyzer. A missing directory throws FileSystemException, and a
    // missing snapshot only triggers an assert, leaving snapshot data attached
    // under the root node when asserts are disabled.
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

    // Pass result.aotSnapshotFileName as a literal Pattern for exact matching
    // when an extension does not use the default libapp.so name.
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

    // Write to a unique file under ~/.flutter-devtools matching built-in build
    // commands so repeated runs do not overwrite earlier reports, and print the
    // DevTools launch command.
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
