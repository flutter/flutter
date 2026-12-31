// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;
import 'package:meta/meta.dart';

import '../artifacts.dart';
import '../base/common.dart' show throwToolExit;
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../build_info.dart';
import '../build_system/targets/extension.dart';
import '../cache.dart';
import '../darwin/build_artifact_lock.dart';
import '../darwin/build_artifact_sharing.dart';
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
    with PubAndToolingCommandMixin<C>, BuildArtifactLock<C> {
  BuildSubCommand({required super.verboseHelp, super.outputPreferences, required super.context}) {
    requiresPubspecYaml();
    CommonOptions.fatalWarnings.addTo(argParser, verboseHelp: verboseHelp);
  }

  static const shareArtifacts = FlagOptionDescriptor(
    name: 'share-build-artifacts',
    defaultsTo: true,
    help: 'Share identical debug artifacts across local builds on macOS using APFS clones.',
  );

  @protected
  Future<void> shareDebugArtifacts(SharingTarget target, BuildInfo info) async {
    if (!context.platform.isMacOS ||
        info.mode != BuildMode.debug ||
        info.flavor != null ||
        !getValue(shareArtifacts) ||
        usingCISystem ||
        context.toolContext.botDetector.isRunningOnBot ||
        !tryLockForSharing()) {
      return;
    }
    await shareBuildArtifacts(
      target: target,
      project: project.directory,
      buildDirectory: getBuildDirectory(context.config, context.fs),
      flutterRoot: context.cache.flutterRoot,
      platform: context.platform,
      processManager: context.toolContext.processManager,
      logger: logger,
    );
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
    registerOptionBundle(const BuildModeOptionsBundle());
    registerOptionBundle(const CommonBuildOptionsBundle());
    registerOptionBundle(const DartCompileOptionsBundle());
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      BuildInfoOptions.splitDebugInfo,
      BuildInfoOptions.obfuscate,
      BuildInfoOptions.extraFrontEndOptions,
      BuildInfoOptions.extraGenSnapshotOptions,
      BuildInfoOptions.trackWidgetCreation,
    ], verboseHelp: verboseHelp);
  }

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
    final String? targetPlatform = target.targetPlatform;
    final Map<String, ResolvedExtensionArtifact> extensionArtifacts =
        extensionArtifactManager != null
        ? await extensionArtifactManager.ensureArtifactsDownloaded(
            artifactNames: customArtifactNamesForBuildTarget(target),
            extensionName: extensionBuildManager.extensionNameForBuildTarget(target.name),
            targetPlatforms: targetPlatform != null ? <String>{targetPlatform} : null,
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
    );
    final Map<String, String> resolvedArtifacts = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: buildInfo.mode,
      extensionArtifacts: extensionArtifacts,
      target: target,
    );
    final String? targetDeviceId = switch (globalResults?[FlutterGlobalOptions.kDeviceIdOption]) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };

    try {
      await extensionBuildManager.build(
        context: createExtensionBuildContext(
          buildInfo: buildInfo,
          defaultBuildName: project.manifest.buildName,
          defaultBuildNumber: project.manifest.buildNumber,
          fileSystem: fs,
          flutterRoot: fs.directory(cache.flutterRoot).uri,
          mainPath: fs.file(targetFile).absolute.path,
          outputDir: outputDir,
          projectDir: projectDir,
          resolvedArtifacts: resolvedArtifacts,
          targetDeviceId: targetDeviceId,
          targetPlatform: target.targetPlatform,
        ),
        targetName: target.name,
      );
    } on ToolExtensionException catch (e) {
      throwToolExit(e.message.isNotEmpty ? 'Build failed: ${e.message}' : 'Build failed.');
    }

    return FlutterCommandResult.success();
  }
}
