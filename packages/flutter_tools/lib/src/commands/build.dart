// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;
import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android/android_builder.dart';
import '../android/android_sdk.dart';
import '../android/android_studio.dart';
import '../android/gradle.dart';
import '../android/gradle_utils.dart';
import '../android/java.dart';
import '../artifacts.dart';
import '../base/bot_detector.dart';
import '../base/common.dart' show throwToolExit;
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/signals.dart';
import '../base/template.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../base/user_messages.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../build_system/targets/extension.dart';
import '../cache.dart';
import '../context/android_context.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../experimental/extension_build_manager.dart';
import '../features.dart';
import '../ios/code_signing.dart';
import '../ios/plist_parser.dart';
import '../ios/xcodeproj.dart';
import '../isolated/build_targets.dart';
import '../macos/cocoapods.dart';
import '../macos/xcode.dart';
import '../pre_run_validator.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import '../template.dart';
import '../version.dart';
import '../windows/visual_studio.dart';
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

class BuildCommand extends FlutterCommand {
  BuildCommand({
    required AndroidContext androidContext,
    required AppleContext appleContext,
    required BuildSystem buildSystem,
    required FeatureFlags featureFlags,
    required TemplatePathProvider templatePathProvider,
    required TemplateRenderer templateRenderer,
    required ToolContext toolContext,
    AndroidBuilder? androidBuilder,
    this._extensionBuildManager,
    bool verboseHelp = false,
  }) : _appleContext = appleContext,
       super(toolContext: toolContext, verboseHelp: verboseHelp) {
    final codesign = DarwinAddToAppCodesigning(
      logger: toolContext.logger,
      xcodeCodeSigningSettings: XcodeCodeSigningSettings(
        context: toolContext,
        plistParser: appleContext.plistParser,
      ),
    );
    final AndroidBuilder resolvedAndroidBuilder =
        androidBuilder ??
        AndroidGradleBuilder(
          context: _BuildCommandAndroidGradleBuilderContext(
            analytics: analytics,
            androidContext: androidContext,
            toolContext: toolContext,
          ),
        );
    final subcommandContext = _BuildCommandSubcommandContext(
      androidBuilder: resolvedAndroidBuilder,
      androidContext: androidContext,
      appleContext: appleContext,
      buildSystem: buildSystem,
      featureFlags: featureFlags,
      getAnalytics: () => analytics,
      templatePathProvider: templatePathProvider,
      templateRenderer: templateRenderer,
      toolContext: toolContext,
    );
    _addSubcommand(BuildAarCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(BuildApkCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(BuildAppBundleCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(
      BuildIOSCommand(
        buildSystem: subcommandContext.buildSystem,
        context: subcommandContext,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildIOSFrameworkCommand(
        buildSystem: subcommandContext.buildSystem,
        codesign: codesign,
        context: subcommandContext,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildMacOSFrameworkCommand(
        buildSystem: subcommandContext.buildSystem,
        codesign: codesign,
        context: subcommandContext,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildSwiftPackage(
        analytics: analytics,
        buildSystem: subcommandContext.buildSystem,
        cocoaPods: subcommandContext.cocoaPods,
        codesign: codesign,
        context: subcommandContext,
        featureFlags: subcommandContext.featureFlags,
        templatePathProvider: subcommandContext.templatePathProvider,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
        xcode: subcommandContext.xcode,
      ),
    );

    _addSubcommand(
      BuildIOSArchiveCommand(
        buildSystem: subcommandContext.buildSystem,
        context: subcommandContext,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(BuildBundleCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(BuildWebCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(
      BuildMacosCommand(
        buildSystem: subcommandContext.buildSystem,
        context: subcommandContext,
        templateRenderer: subcommandContext.templateRenderer,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(BuildLinuxCommand(context: subcommandContext, verboseHelp: verboseHelp));
    _addSubcommand(BuildWindowsCommand(context: subcommandContext, verboseHelp: verboseHelp));
  }

  final ExtensionBuildManager? _extensionBuildManager;

  @override
  Future<void> initializeDynamicOptions() async {
    if (_extensionBuildManager case final extensionBuildManager?) {
      final List<ExtensionBuildTarget> targets = await extensionBuildManager.getBuildTargets();
      for (final target in targets) {
        if (!subcommands.containsKey(target.name)) {
          _addSubcommand(
            ExtensionBuildSubCommand(
              buildManager: extensionBuildManager,
              target: target,
              toolContext: toolContext,
              verboseHelp: verboseHelp,
            ),
          );
        } else {
          final String extensionName = extensionBuildManager.extensionNameForBuildTarget(
            target.name,
          );
          toolContext.logger.printWarning(
            'Skipping custom build target "${target.name}" from extension "$extensionName" because a subcommand with that name already exists.',
          );
        }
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

  final AppleContext _appleContext;

  /// The Apple-specific context dependencies, exposed for hermetic testing.
  @visibleForTesting
  AppleContext get appleContext => _appleContext;
}

/// A dynamically registered `flutter build` subcommand backed by a tool extension.
class ExtensionBuildSubCommand extends BuildSubCommand {
  ExtensionBuildSubCommand({
    required this._buildManager,
    required this.target,
    required ToolContext super.toolContext,
    required super.verboseHelp,
  }) : super(logger: toolContext.logger) {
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
    final ToolContext(:Artifacts artifacts, :Cache cache, :Config config, :FileSystem fs) =
        toolContext;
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

    final ExtensionBuildResult result = await _buildManager.build(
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

/// Transitional bridge adapting [ToolContext] and [AndroidContext] to [AndroidGradleBuilderContext].
class _BuildCommandAndroidGradleBuilderContext implements AndroidGradleBuilderContext {
  _BuildCommandAndroidGradleBuilderContext({
    required this.analytics,
    required this._androidContext,
    required this._toolContext,
  });

  @override
  final Analytics analytics;
  final AndroidContext _androidContext;
  final ToolContext _toolContext;

  @override
  AndroidSdk? get androidSdk => _androidContext.androidSdk;

  @override
  AndroidStudio? get androidStudio => _androidContext.androidStudio;

  @override
  Artifacts get artifacts => _toolContext.artifacts;

  @override
  BotDetector get botDetector => _toolContext.botDetector;

  @override
  Cache get cache => _toolContext.cache;

  @override
  FileSystemUtils get fileSystemUtils => _toolContext.fileSystemUtils;

  @override
  FileSystem get fs => _toolContext.fs;

  @override
  GradleUtils get gradleUtils => _androidContext.gradleUtils;

  @override
  Java? get java => _androidContext.java;

  @override
  Logger get logger => _toolContext.logger;

  @override
  Platform get platform => _toolContext.platform;

  @override
  ProcessUtils get processUtils => _toolContext.processUtils;
}

/// Transitional bridge adapting [BuildCommand] dependencies to build subcommand contexts.
class _BuildCommandSubcommandContext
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
        BuildWindowsCommandContext {
  _BuildCommandSubcommandContext({
    required this.androidBuilder,
    required this._androidContext,
    required this._appleContext,
    required this.buildSystem,
    required this.featureFlags,
    required this._getAnalytics,
    required this.templatePathProvider,
    required this.templateRenderer,
    required this._toolContext,
  });

  final AndroidContext _androidContext;
  final AppleContext _appleContext;
  final Analytics Function() _getAnalytics;
  final ToolContext _toolContext;

  @override
  Analytics get analytics => _getAnalytics();

  @override
  final AndroidBuilder androidBuilder;

  @override
  AndroidSdk? get androidSdk => _androidContext.androidSdk;

  @override
  Artifacts get artifacts => _toolContext.artifacts;

  @override
  BotDetector get botDetector => _toolContext.botDetector;

  @override
  final BuildSystem buildSystem;

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  Cache get cache => _toolContext.cache;

  @override
  CocoaPods get cocoaPods => _appleContext.cocoaPods;

  @override
  Config get config => _toolContext.config;

  @override
  final FeatureFlags featureFlags;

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
  OutputPreferences get outputPreferences => _toolContext.outputPreferences;

  @override
  Platform get platform => _toolContext.platform;

  @override
  PlistParser get plistParser => _appleContext.plistParser;

  @override
  PreRunValidator get preRunValidator => _toolContext.preRunValidator;

  @override
  ProcessInfo get processInfo => _toolContext.processInfo;

  @override
  ProcessManager get processManager => _toolContext.processManager;

  @override
  ProcessUtils get processUtils => _toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => _toolContext.projectFactory;

  @override
  Signals get signals => _toolContext.signals;

  @override
  Stdio get stdio => _toolContext.stdio;

  @override
  SystemClock get systemClock => _toolContext.systemClock;

  @override
  final TemplatePathProvider templatePathProvider;

  @override
  final TemplateRenderer templateRenderer;

  @override
  AnsiTerminal get terminal => _toolContext.terminal;

  @override
  UserMessages get userMessages => _toolContext.userMessages;

  @override
  late final VisualStudio visualStudio = VisualStudio(context: _toolContext);

  @override
  Xcode get xcode => _appleContext.xcode;

  @override
  XcodeProjectInterpreter get xcodeProjectInterpreter => _appleContext.xcodeProjectInterpreter;
}
