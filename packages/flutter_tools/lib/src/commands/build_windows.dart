// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../features.dart';
import '../runner/flutter_command.dart';
import '../windows/build_windows.dart';
import '../windows/visual_studio.dart';
import 'build_subcommand.dart';

/// A command to build a windows desktop target through a build shell script.
class BuildWindowsCommand extends BuildSubCommand {
  BuildWindowsCommand({
    required this.buildSystem,
    required ToolContext super.toolContext,
    required super.verboseHelp,
    required this._featureFlags,
    required this._visualStudio,
  }) : super(logger: toolContext.logger, outputPreferences: toolContext.outputPreferences) {
    registerOptionBundles(const <OptionBundle>[DesktopBuildOptionsBundle()]);
  }

  final BuildSystem buildSystem;
  final FeatureFlags _featureFlags;

  @visibleForTesting
  FeatureFlags get featureFlags => _featureFlags;

  @override
  final name = 'windows';

  @override
  bool get hidden => !_featureFlags.isWindowsEnabled || !toolContext.platform.isWindows;

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => <DevelopmentArtifact>{
    DevelopmentArtifact.windows,
  };

  @override
  String get description => 'Build a Windows desktop application.';

  final VisualStudio _visualStudio;

  bool get configOnly => getValue(DesktopBuildOptionsBundle.configOnly);

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(
      :FileSystem fs,
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
    ) = toolContext;

    final BuildInfo buildInfo = await getBuildInfo();
    if (!_featureFlags.isWindowsEnabled) {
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
      context: _LegacyBuildWindowsContext(
        analytics: analytics,
        featureFlags: _featureFlags,
        toolContext: toolContext,
        visualStudio: _visualStudio,
      ),
      target: targetFile,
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

/// Transitional bridge adapting [ToolContext] to [BuildWindowsContext].
class _LegacyBuildWindowsContext implements BuildWindowsContext {
  _LegacyBuildWindowsContext({
    required this.analytics,
    required this.featureFlags,
    required this._toolContext,
    required this.visualStudio,
  });

  @override
  final Analytics analytics;
  @override
  final FeatureFlags featureFlags;
  final ToolContext _toolContext;
  @override
  final VisualStudio visualStudio;

  @override
  Artifacts get artifacts => _toolContext.artifacts;
  @override
  Cache get cache => _toolContext.cache;
  @override
  Config get config => _toolContext.config;
  @override
  FileSystemUtils get fileSystemUtils => _toolContext.fileSystemUtils;
  @override
  FileSystem get fs => _toolContext.fs;
  @override
  Logger get logger => _toolContext.logger;
  @override
  OperatingSystemUtils get os => _toolContext.os;
  @override
  Platform get platform => _toolContext.platform;
  @override
  ProcessUtils get processUtils => _toolContext.processUtils;
}
