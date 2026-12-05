// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../base/analyze_size.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../context/tool_context.dart';
import '../features.dart';
import '../runner/flutter_command.dart';
import '../windows/build_windows.dart';
import '../windows/visual_studio.dart';
import 'build.dart';

/// A command to build a windows desktop target through a build shell script.
class BuildWindowsCommand extends BuildSubCommand {
  BuildWindowsCommand({
    required this.buildSystem,
    required super.toolContext,
    required super.verboseHelp,
    required this._featureFlags,
    required this._visualStudio,
  }) : super(logger: toolContext.logger, outputPreferences: toolContext.outputPreferences) {
    final OperatingSystemUtils os = toolContext.os;
    final TargetPlatform defaultTargetPlatform = switch (os.hostPlatform) {
      HostPlatform.windows_arm64 => TargetPlatform.windows_arm64,
      _ => TargetPlatform.windows_x64,
    };
    _targetPlatformOption = DefaultedEnumOptionDescriptor<TargetPlatform>(
      name: 'target-platform',
      defaultsTo: defaultTargetPlatform,
      values: const <TargetPlatform>[
        TargetPlatform.windows_arm64,
        TargetPlatform.windows_x64,
      ],
      nameMapper: (TargetPlatform platform) => platform.getName(),
      valueParser: TargetPlatform.fromName,
      help: 'The target platform for which the app is compiled.',
    );
    registerOptionBundles(const <OptionBundle>[DesktopBuildOptionsBundle()]);
    argParser.addDescriptors(<OptionDescriptor<Object?>>[
      _targetPlatformOption,
    ], verboseHelp: verboseHelp);
  }

  late final DefaultedEnumOptionDescriptor<TargetPlatform> _targetPlatformOption;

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
    // The engine artifacts for the other architecture are only downloaded
    // when they are needed.
    if (_needCrossBuild) DevelopmentArtifact.desktopCrossArch,
  };

  @override
  String get description => 'Build a Windows desktop application.';

  final VisualStudio _visualStudio;

  bool get configOnly => getValue(DesktopBuildOptionsBundle.configOnly);

  /// Whether the target architecture differs from the host architecture.
  ///
  /// Unlike `build linux`, this is also needed by [requiredArtifacts], which
  /// downloads the engine artifacts for the other architecture.
  bool get _needCrossBuild =>
      toolContext.os.hostPlatform.cpuArch != getValue(_targetPlatformOption).cpuArch;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(
      :FileSystem fs,
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
    ) = toolContext;

    final BuildInfo buildInfo = await getBuildInfo();
    final TargetPlatform targetPlatform = getValue(_targetPlatformOption);
    final bool needCrossBuild = _needCrossBuild;

    if (!_featureFlags.isWindowsEnabled) {
      throwToolExit(
        '"build windows" is not currently supported. To enable, run "flutter config --enable-windows-desktop".',
      );
    }
    if (!platform.isWindows) {
      throwToolExit('"build windows" only supported on Windows hosts.');
    }

    if (needCrossBuild && !getDesktopCrossBuildTargets(os.hostPlatform).contains(targetPlatform)) {
      throwToolExit(
        'Building for ${targetPlatform.getName()} is not supported on '
        'windows-${os.hostPlatform.cpuArchName} hosts. '
        'Only Windows Arm64 hosts can build for another architecture (windows-x64).',
      );
    }
    if (needCrossBuild && !_featureFlags.isWindowsCrossBuildEnabled) {
      throwToolExit(
        'Building for ${targetPlatform.getName()} on a '
        'windows-${os.hostPlatform.cpuArchName} host is an experimental feature '
        'that is only available on the master channel. To enable it there, run '
        '"flutter config --enable-windows-cross-build".',
      );
    }

    await buildWindows(
      project.windows,
      buildInfo,
      targetPlatform,
      analytics: analytics,
      featureFlags: _featureFlags,
      target: targetFile,
      toolContext: toolContext,
      visualStudioOverride: _visualStudio,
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
