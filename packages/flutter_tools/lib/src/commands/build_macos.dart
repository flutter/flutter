// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/analyze_size.dart';
import '../base/common.dart';
import '../base/platform.dart';
import '../base/template.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../features.dart';
import '../macos/build_macos.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;
import 'build_subcommand.dart';

/// Dependencies required by [BuildMacosCommand].
abstract interface class BuildMacosCommandContext
    implements BuildMacosContext, FeatureFlagsProvider, FlutterCommandContext {}

/// A command to build a macOS desktop target through a build shell script.
class BuildMacosCommand extends BuildSubCommand<BuildMacosCommandContext> {
  BuildMacosCommand({
    required this.buildSystem,
    required BuildMacosCommandContext super.context,
    required this.templateRenderer,
    required super.verboseHelp,
  }) {
    registerOptionBundles(const <OptionBundle>[
      CommonBuildOptionsBundle(),
      BuildModeOptionsBundle(),
      DartCompileOptionsBundle(),
      AppleBuildOptionsBundle(),
    ]);
    argParser.addDescriptor(AppleBuildOptionsBundle.configOnly, verboseHelp: verboseHelp);
  }

  /// The build system used to execute targets.
  final BuildSystem buildSystem;

  /// Renderer used for template generation during pod processing.
  final TemplateRenderer templateRenderer;

  @override
  final name = 'macos';

  @override
  bool get hidden => !featureFlags.isMacOSEnabled || !platform.isMacOS;

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => <DevelopmentArtifact>{
    DevelopmentArtifact.macOS,
  };

  @override
  String get description => 'Build a macOS desktop application.';

  @override
  bool get supported => platform.isMacOS;

  bool get configOnly => getValue(AppleBuildOptionsBundle.configOnly);

  @override
  Future<FlutterCommandResult> runCommand() async {
    final BuildInfo buildInfo = await getBuildInfo();
    if (!featureFlags.isMacOSEnabled) {
      throwToolExit(
        '"build macos" is not currently supported. To enable, run "flutter config --enable-macos-desktop".',
      );
    }
    if (!supported) {
      throwToolExit('"build macos" only supported on macOS hosts.');
    }

    await buildMacOS(
      analytics: analytics,
      buildInfo: buildInfo,
      configOnly: configOnly,
      context: context,
      featureFlags: featureFlags,
      flutterProject: project,
      sizeAnalyzer: SizeAnalyzer(
        fileSystem: context.fs,
        logger: logger,
        appFilenamePattern: 'App',
        analytics: analytics,
      ),
      targetOverride: targetFile,
      templateRenderer: templateRenderer,
      usingCISystem: usingCISystem,
      verboseLogging: logger.isVerbose || globalResults?[FlutterGlobalOptions.kVerboseFlag] == true,
    );
    return FlutterCommandResult.success();
  }
}
