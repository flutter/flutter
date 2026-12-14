// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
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
import '../experimental/extension_build_manager.dart';
import '../runner/flutter_command.dart';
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

  // Disable trailing options so unmatched subcommands with flags (e.g.
  // `flutter build <custom_target> --release`) reach `usageException` with
  // `argResults.rest` populated.
  @override
  ArgParser get argParser => _argParser ??= ArgParser(
    allowTrailingOptions: false,
    usageLineLength: context.outputPreferences.wrapText
        ? context.outputPreferences.wrapColumn
        : null,
  );
  ArgParser? _argParser;

  @override
  Never usageException(String message) {
    final List<String>? rest = argResults?.rest;
    if (rest != null && rest.isNotEmpty) {
      context.extensionBuildManager.throwIfStartupFailed(
        targetKind: 'build',
        targetName: rest.first,
      );
    }
    super.usageException(message);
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
    implements ArtifactsProvider, ExtensionBuildManagerProvider, PubAndToolingCommandContext {}

/// A dynamically registered `flutter build` subcommand backed by a tool extension.
class ExtensionBuildSubCommand extends BuildSubCommand<ExtensionBuildSubCommandContext> {
  ExtensionBuildSubCommand({
    required this.target,
    required super.context,
    required super.verboseHelp,
  }) {
    registerOptionBundle(const BuildModeOptionsBundle());
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.target,
      CommonOptions.pub,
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
      :ExtensionBuildManager extensionBuildManager,
      :FileSystem fs,
    ) = context;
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
      target: target,
    );

    final ExtensionBuildResult result = await extensionBuildManager.build(
      buildMode: buildInfo.mode,
      flutterRoot: fs.directory(cache.flutterRoot).uri,
      mainPath: targetFile,
      outputDir: outputDir.uri,
      projectRoot: projectDir.uri,
      resolvedArtifacts: resolvedArtifacts,
      targetName: target.name,
    );

    if (result.success) {
      return FlutterCommandResult.success();
    } else {
      final String? errorMessage = result.errorMessage;
      throwToolExit(
        errorMessage != null && errorMessage.isNotEmpty
            ? 'Build failed: $errorMessage'
            : 'Build failed.',
      );
    }
  }
}
