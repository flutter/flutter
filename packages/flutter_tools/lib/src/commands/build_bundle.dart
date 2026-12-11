// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:unified_analytics/unified_analytics.dart';

import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../bundle_builder.dart';
import '../context/android_context.dart';
import '../context/tool_context.dart';
import '../features.dart';
import '../isolated/build_targets.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import 'build.dart';

class BuildBundleCommand extends BuildSubCommand<FlutterCommandContext> {
  BuildBundleCommand({
    required this._androidContext,
    required this.buildSystem,
    required this.featureFlags,
    required super.context,
    required super.verboseHelp,
    this._bundleBuilder,
  }) : super(logger: context.logger) {
    final FlutterCommandContext(:Config config, :FileSystem fs) = context;
    registerOptionBundles(const <OptionBundle>[
      FilesystemOptionsBundle(),
      BuildModeOptionsBundle(defaultToRelease: false),
    ]);
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.target,
      CommonOptions.buildNumber,
      CommonOptions.dartDefines,
      CommonOptions.dartDefineFromFile,
      BuildInfoOptions.extraFrontEndOptions,
      BuildInfoOptions.extraGenSnapshotOptions,
      CommonOptions.pub,
      BuildInfoOptions.trackWidgetCreation,
    ], verboseHelp: verboseHelp);
    argParser
      ..addOption(
        'depfile',
        defaultsTo: fs.path.join(getBuildDirectory(config, fs), 'snapshot_blob.bin.d'),
        help:
            'A file path where a depfile will be written. '
            'This contains all build inputs and outputs in a Make-style syntax.',
      )
      ..addOption(
        'target-platform',
        defaultsTo: 'android-arm',
        allowed: const <String>[
          'android-arm',
          'android-arm64',
          'android-x64',
          'ios',
          'darwin',
          'linux-x64',
          'linux-arm64',
          'linux-riscv64',
          'windows-x64',
          'windows-arm64',
        ],
        help: 'The architecture for which to build the application.',
      )
      ..addOption(
        'asset-dir',
        defaultsTo: getAssetBuildDirectory(config, fs),
        help:
            'The output directory for the kernel_blob.bin file, the native snapshot, the assets, etc. '
            'Can be used to redirect the output when driving the Flutter toolchain from another build system.',
      )
      ..addFlag(
        'tree-shake-icons',
        hide: !verboseHelp,
        help: '(deprecated) Icon font tree shaking is not supported by this command.',
      );
  }

  final AndroidContext _androidContext;
  final BuildSystem buildSystem;
  final BundleBuilder? _bundleBuilder;
  final FeatureFlags featureFlags;

  @override
  final name = 'bundle';

  @override
  final description = 'Build the Flutter assets directory from your app.';

  @override
  final usageFooter =
      'The Flutter assets directory contains your '
      'application code and resources; they are used by some Flutter Android and'
      ' iOS runtimes.';

  @override
  Future<Event> unifiedAnalyticsUsageValues(String commandPath) async {
    final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
    final String projectDir = fs.file(targetFile).parent.parent.path;
    final FlutterProject flutterProject = projectFactory.fromDirectory(fs.directory(projectDir));
    return Event.commandUsageValues(
      workflow: commandPath,
      commandHasTerminal: hasTerminal,
      buildBundleTargetPlatform: stringArg('target-platform'),
      buildBundleIsModule: flutterProject.isModule,
    );
  }

  @override
  Future<void> validateCommand() async {
    if (boolArg('tree-shake-icons')) {
      throwToolExit(
        'The "--tree-shake-icons" flag is deprecated for "build bundle" and will be removed in a future version of Flutter.',
      );
    }
    return super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final String targetPlatform = stringArg('target-platform')!;
    final platform = TargetPlatform.fromName(targetPlatform);
    // Check for target platforms that are only allowed via feature flags.
    switch (platform.os) {
      case .macos:
        if (!featureFlags.isMacOSEnabled) {
          throwToolExit('macOS is not a supported target platform.');
        }
      case .windows:
        if (!featureFlags.isWindowsEnabled) {
          throwToolExit('Windows is not a supported target platform.');
        }
      case .linux:
        if (!featureFlags.isLinuxEnabled) {
          throwToolExit('Linux is not a supported target platform.');
        }
      case .android || .fuchsia || .ios || .tester || .web:
        break;
      case .unsupported:
        TargetPlatform.throwUnsupportedTarget();
    }

    final BuildInfo buildInfo = await getBuildInfo();
    final BundleBuilder bundleBuilder =
        _bundleBuilder ??
        BundleBuilder(
          analytics: analytics,
          androidSdkBuilder: () => _androidContext.androidSdk,
          buildSystem: buildSystem,
          buildTargets: const BuildTargetsImpl(),
          featureFlags: featureFlags,
          toolContext: toolContext,
        );

    await bundleBuilder.build(
      buildInfo: buildInfo,
      platform: platform,
      assetDirPath: stringArg('asset-dir'),
      buildSystem: buildSystem,
      depfilePath: stringArg('depfile'),
      mainPath: targetFile,
    );
    return FlutterCommandResult.success();
  }
}
