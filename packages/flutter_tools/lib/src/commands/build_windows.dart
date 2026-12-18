// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../features.dart';
import '../runner/flutter_command.dart';
import '../windows/build_windows.dart';
import '../windows/visual_studio.dart';
import 'build.dart';

/// Dependencies required by [BuildWindowsCommand].
abstract interface class BuildWindowsCommandContext
    implements
        ArtifactsProvider,
        BuildSystemProvider,
        ProcessUtilsProvider,
        PubAndToolingCommandContext,
        VisualStudioProvider {}

/// A command to build a windows desktop target through a build shell script.
class BuildWindowsCommand extends BuildSubCommand<BuildWindowsCommandContext> {
  BuildWindowsCommand({required super.context, required super.verboseHelp}) {
    registerOptionBundles(const <OptionBundle>[DesktopBuildOptionsBundle()]);
  }

  @override
  final name = 'windows';

  @override
  bool get hidden => !context.featureFlags.isWindowsEnabled || !context.platform.isWindows;

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => <DevelopmentArtifact>{
    DevelopmentArtifact.windows,
  };

  @override
  String get description => 'Build a Windows desktop application.';

  bool get configOnly => getValue(DesktopBuildOptionsBundle.configOnly);

  @override
  Future<FlutterCommandResult> runCommand() async {
    final BuildWindowsCommandContext(
      :FeatureFlags featureFlags,
      :FileSystem fs,
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
    ) = context;

    final BuildInfo buildInfo = await getBuildInfo();
    if (!featureFlags.isWindowsEnabled) {
      throwToolExit(
        '"build windows" is not currently supported. To enable, run "flutter config --enable-windows-desktop".',
      );
    }
    if (!platform.isWindows) {
      throwToolExit('"build windows" only supported on Windows hosts.');
    }

    final defaultTargetPlatform = (os.hostPlatform == HostPlatform.windows_arm64)
        ? 'windows-arm64'
        : 'windows-x64';
    final targetPlatform = TargetPlatform.fromName(defaultTargetPlatform);

    await buildWindows(
      project.windows,
      buildInfo,
      targetPlatform,
      analytics: analytics,
      featureFlags: featureFlags,
      target: targetFile,
      toolContext: context.toolContext,
      visualStudioOverride: context.visualStudio,
      sizeAnalyzer: SizeAnalyzer(
        fileSystem: fs,
        logger: logger,
        appFilenamePattern: 'app.so',
        analytics: analytics,
      ),
      configOnly: configOnly,
    );
    return FlutterCommandResult.success();
  }
}
