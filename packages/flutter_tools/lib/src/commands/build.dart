// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;

import '../base/common.dart' show throwToolExit;
import '../base/file_system.dart';
import '../build_info.dart';
import '../build_system/targets/extension.dart';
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
import 'build_subcommand.dart';
import 'build_swift_package.dart';
import 'build_web.dart';
import 'build_windows.dart';
import 'darwin_add_to_app.dart';

/// Dependencies required by [BuildCommand].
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
        DarwinAddToAppCodesigningContext,
        ExtensionBuildManagerProvider,
        FlutterCommandContext {}

class BuildCommand extends FlutterCommand<BuildCommandContext> {
  BuildCommand({required BuildCommandContext super.context, super.verboseHelp = false}) {
    final codesign = DarwinAddToAppCodesigning.fromContext(context: context);
    _addSubcommand(BuildAarCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildApkCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildAppBundleCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(
      BuildIOSCommand(
        buildSystem: context.buildSystem,
        context: context,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildIOSFrameworkCommand(
        buildSystem: context.buildSystem,
        codesign: codesign,
        context: context,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildMacOSFrameworkCommand(
        buildSystem: context.buildSystem,
        codesign: codesign,
        context: context,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildSwiftPackage(
        analytics: context.analytics,
        buildSystem: context.buildSystem,
        cocoaPods: context.cocoaPods,
        codesign: codesign,
        context: context,
        featureFlags: context.featureFlags,
        templatePathProvider: context.templatePathProvider,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
        xcode: context.xcode,
      ),
    );
    _addSubcommand(
      BuildIOSArchiveCommand(
        buildSystem: context.buildSystem,
        context: context,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(BuildBundleCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildWebCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(
      BuildMacosCommand(
        buildSystem: context.buildSystem,
        context: context,
        templateRenderer: context.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(BuildLinuxCommand(context: context, verboseHelp: verboseHelp));
    _addSubcommand(BuildWindowsCommand(context: context, verboseHelp: verboseHelp));
  }

  @override
  Future<void> initializeDynamicOptions() async {
    final List<ExtensionBuildTarget> targets = await extensionBuildManager.getBuildTargets();
    for (final target in targets) {
      if (!subcommands.containsKey(target.name)) {
        _addSubcommand(
          ExtensionBuildSubCommand(
            buildManager: extensionBuildManager,
            context: context,
            target: target,
            verboseHelp: verboseHelp,
          ),
        );
      } else {
        final String extensionName = extensionBuildManager.extensionNameForBuildTarget(target.name);
        context.logger.printWarning(
          'Skipping custom build target "${target.name}" from extension "$extensionName" because a subcommand with that name already exists.',
        );
      }
    }
  }

  void _addSubcommand(BuildSubCommand command) {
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

/// A dynamically registered `flutter build` subcommand backed by a tool extension.
class ExtensionBuildSubCommand extends BuildSubCommand<FlutterCommandContext> {
  ExtensionBuildSubCommand({
    required this._buildManager,
    required FlutterCommandContext super.context,
    required this.target,
    required super.verboseHelp,
  }) : super(logger: context.logger) {
    registerOptionBundle(const BuildModeOptionsBundle());
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.target,
      CommonOptions.pub,
    ], verboseHelp: verboseHelp);
  }

  final ExtensionBuildManager _buildManager;

  /// The custom build target definition provided by the tool extension.
  final ExtensionBuildTarget target;

  @override
  String get name => target.name;

  @override
  String get description => target.description;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final Directory projectDir = fs.currentDirectory;
    final BuildInfo buildInfo = await getBuildInfo();
    final Directory outputDir = resolveExtensionOutputDir(
      buildMode: buildInfo.mode,
      buildOutputDir: projectDir.childDirectory(getBuildDirectory(context.config, fs)),
      fileSystem: fs,
      projectDir: projectDir,
      target: target,
    );
    final Map<String, String> resolvedArtifacts = resolveExtensionBuildTargetArtifacts(
      artifacts: context.artifacts,
      buildMode: buildInfo.mode,
      target: target,
    );

    final ExtensionBuildResult result = await _buildManager.build(
      buildMode: buildInfo.mode,
      flutterRoot: fs.directory(context.cache.flutterRoot).uri,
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
