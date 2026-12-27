// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/bot_detector.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/process.dart';
import '../base/terminal.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../context/apple_context.dart';
import '../darwin/build_artifact_sharing.dart';
import '../features.dart';
import '../ios/xcodeproj.dart';
import '../macos/build_macos.dart';
import '../macos/xcode.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;
import 'build.dart';

/// Dependencies required by [BuildMacosCommand].
abstract interface class BuildMacosCommandContext
    implements
        AppleContextProvider,
        ArtifactsProvider,
        BotDetectorProvider,
        BuildSystemProvider,
        ProcessManagerProvider,
        ProcessUtilsProvider,
        PubAndToolingCommandContext,
        TerminalProvider,
        XcodeProjectInterpreterProvider,
        XcodeProvider {}

/// A command to build a macOS desktop target through a build shell script.
class BuildMacosCommand extends BuildSubCommand<BuildMacosCommandContext> {
  BuildMacosCommand({required super.context, required super.verboseHelp}) {
    registerOptionBundles(const <OptionBundle>[
      CommonBuildOptionsBundle(),
      BuildModeOptionsBundle(),
      DartCompileOptionsBundle(),
      AppleBuildOptionsBundle(),
    ]);
    argParser.addDescriptor(AppleBuildOptionsBundle.configOnly, verboseHelp: verboseHelp);
    argParser.addDescriptor(BuildSubCommand.shareArtifacts, verboseHelp: verboseHelp);
  }

  @override
  final name = 'macos';

  @override
  bool get hidden => !context.featureFlags.isMacOSEnabled || !context.platform.isMacOS;

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => <DevelopmentArtifact>{
    DevelopmentArtifact.macOS,
  };

  @override
  String get description => 'Build a macOS desktop application.';

  @override
  bool get supported => context.platform.isMacOS;

  bool get configOnly => getValue(AppleBuildOptionsBundle.configOnly);

  @override
  Future<FlutterCommandResult> runCommand() async {
    final BuildMacosCommandContext(:FeatureFlags featureFlags, :FileSystem fs, :Logger logger) =
        context;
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
      appleContext: context.appleContext,
      buildInfo: buildInfo,
      configOnly: configOnly,
      featureFlags: featureFlags,
      flutterProject: project,
      sizeAnalyzer: SizeAnalyzer(
        fileSystem: fs,
        logger: logger,
        appFilenamePattern: 'App',
        analytics: analytics,
      ),
      targetOverride: targetFile,
      templateRenderer: context.templateRenderer,
      toolContext: context.toolContext,
      usingCISystem: usingCISystem,
      verboseLogging: logger.isVerbose || globalResults?[FlutterGlobalOptions.kVerboseFlag] == true,
    );
    if (!configOnly) {
      await shareDebugArtifacts(SharingTarget.macos, buildInfo);
    }
    return FlutterCommandResult.success();
  }
}
