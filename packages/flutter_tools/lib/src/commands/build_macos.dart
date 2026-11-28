// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/bot_detector.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../base/user_messages.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../cache.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../features.dart';
import '../ios/plist_parser.dart';
import '../ios/xcodeproj.dart';
import '../macos/build_macos.dart';
import '../macos/cocoapods.dart';
import '../macos/xcode.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;
import '../version.dart';
import 'build_subcommand.dart';

/// A command to build a macOS desktop target through a build shell script.
class BuildMacosCommand extends BuildSubCommand {
  BuildMacosCommand({
    required this.appleContext,
    required this.buildSystem,
    required this.featureFlags,
    required this.templateRenderer,
    required ToolContext super.toolContext,
    required super.verboseHelp,
  }) : super(logger: toolContext.logger, outputPreferences: toolContext.outputPreferences) {
    registerOptionBundles(const <OptionBundle>[
      CommonBuildOptionsBundle(),
      BuildModeOptionsBundle(),
      DartCompileOptionsBundle(),
      AppleBuildOptionsBundle(),
    ]);
    argParser.addDescriptor(AppleBuildOptionsBundle.configOnly, verboseHelp: verboseHelp);
  }

  /// Holds Apple-specific dependencies.
  final AppleContext appleContext;

  /// The build system used to execute targets.
  final BuildSystem buildSystem;

  /// Feature flags governing macOS desktop builds.
  @visibleForTesting
  final FeatureFlags featureFlags;

  /// Renderer used for template generation during pod processing.
  final TemplateRenderer templateRenderer;

  @override
  final name = 'macos';

  @override
  bool get hidden => !featureFlags.isMacOSEnabled || !toolContext.platform.isMacOS;

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => <DevelopmentArtifact>{
    DevelopmentArtifact.macOS,
  };

  @override
  String get description => 'Build a macOS desktop application.';

  @override
  bool get supported => toolContext.platform.isMacOS;

  bool get configOnly => getValue(AppleBuildOptionsBundle.configOnly);

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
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
      context: _LegacyBuildMacosContext(toolContext, appleContext),
      featureFlags: featureFlags,
      flutterProject: project,
      sizeAnalyzer: SizeAnalyzer(
        fileSystem: fs,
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

/// Transitional adapter bridging [ToolContext] and [AppleContext] to [BuildMacosContext].
class _LegacyBuildMacosContext implements BuildMacosContext {
  _LegacyBuildMacosContext(this._toolContext, this._appleContext);

  final ToolContext _toolContext;
  final AppleContext _appleContext;

  @override
  Artifacts get artifacts => _toolContext.artifacts;

  @override
  BotDetector get botDetector => _toolContext.botDetector;

  @override
  Cache get cache => _toolContext.cache;

  @override
  CocoaPods get cocoaPods => _appleContext.cocoaPods;

  @override
  Config get config => _toolContext.config;

  @override
  FileSystemUtils get fileSystemUtils => _toolContext.fileSystemUtils;

  @override
  FlutterVersion get flutterVersion => _toolContext.flutterVersion;

  @override
  FileSystem get fs => _toolContext.fs;

  @override
  Logger get logger => _toolContext.logger;

  @override
  OperatingSystemUtils get os => _toolContext.os;

  @override
  Platform get platform => _toolContext.platform;

  @override
  PlistParser get plistParser => _appleContext.plistParser;

  @override
  ProcessUtils get processUtils => _toolContext.processUtils;

  @override
  SystemClock get systemClock => _toolContext.systemClock;

  @override
  AnsiTerminal get terminal => _toolContext.terminal;

  @override
  UserMessages get userMessages => _toolContext.userMessages;

  @override
  Xcode get xcode => _appleContext.xcode;

  @override
  XcodeProjectInterpreter get xcodeProjectInterpreter => _appleContext.xcodeProjectInterpreter;
}
