// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart' show Option;
import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode;
import 'package:meta/meta.dart';

import '../android/android_builder.dart';
import '../android/gradle.dart';
import '../artifacts.dart';
import '../base/analyze_size.dart';
import '../base/common.dart' show throwToolExit;
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/template.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/targets/extension.dart';
import '../cache.dart';
import '../context/android_context.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../experimental/extension_build_manager.dart';
import '../features.dart';
import '../macos/xcode.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;
import '../template.dart';
import '../web/web_options.dart';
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
    final Xcode xcode = appleContext.xcode;

    final codesign = DarwinAddToAppCodesigning.fromContexts(
      appleContext: appleContext,
      toolContext: toolContext,
    );
    final AndroidBuilder resolvedAndroidBuilder =
        androidBuilder ??
        AndroidGradleBuilder.fromContexts(
          analytics: analytics,
          androidContext: androidContext,
          toolContext: toolContext,
        );
    _addSubcommand(
      BuildAarCommand(
        androidBuilder: resolvedAndroidBuilder,
        androidContext: androidContext,
        buildSystem: buildSystem,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildApkCommand(
        androidBuilder: resolvedAndroidBuilder,
        androidContext: androidContext,
        buildSystem: buildSystem,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildAppBundleCommand(
        androidBuilder: resolvedAndroidBuilder,
        androidContext: androidContext,
        buildSystem: buildSystem,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildIOSCommand(
        appleContext: appleContext,
        buildSystem: buildSystem,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildIOSFrameworkCommand(
        appleContext: appleContext,
        buildSystem: buildSystem,
        codesign: codesign,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildMacOSFrameworkCommand(
        appleContext: appleContext,
        buildSystem: buildSystem,
        codesign: codesign,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildSwiftPackage(
        analytics: analytics,
        buildSystem: buildSystem,
        cocoaPods: appleContext.cocoaPods,
        codesign: codesign,
        featureFlags: featureFlags,
        templatePathProvider: templatePathProvider,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
        xcode: xcode,
      ),
    );

    _addSubcommand(
      BuildIOSArchiveCommand(
        appleContext: appleContext,
        buildSystem: buildSystem,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildBundleCommand(
        androidContext: androidContext,
        buildSystem: buildSystem,
        featureFlags: featureFlags,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildWebCommand(
        buildSystem: buildSystem,
        featureFlags: featureFlags,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildMacosCommand(
        appleContext: appleContext,
        buildSystem: buildSystem,
        featureFlags: featureFlags,
        templateRenderer: templateRenderer,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildLinuxCommand(
        buildSystem: buildSystem,
        featureFlags: featureFlags,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
      ),
    );
    _addSubcommand(
      BuildWindowsCommand(
        buildSystem: buildSystem,
        featureFlags: featureFlags,
        toolContext: toolContext,
        verboseHelp: verboseHelp,
        visualStudio: VisualStudio(toolContext: toolContext),
      ),
    );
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

abstract class BuildSubCommand extends FlutterCommand with PubAndToolingCommandMixin {
  BuildSubCommand({
    required this.logger,
    required super.verboseHelp,
    super.outputPreferences,
    required super.toolContext,
  }) {
    requiresPubspecYaml();
    CommonOptions.fatalWarnings.addTo(argParser, verboseHelp: verboseHelp);
  }

  @protected
  final Logger logger;

  /// Whether this command is supported and should be shown.
  bool get supported => true;
}

/// A dynamically registered `flutter build` subcommand backed by a tool extension.
class ExtensionBuildSubCommand extends BuildSubCommand {
  ExtensionBuildSubCommand({
    required this._buildManager,
    required this.target,
    required super.toolContext,
    required super.verboseHelp,
  }) : super(logger: toolContext.logger) {
    final Set<BuildMode> supportedModes = target.supportedBuildModes;
    defaultBuildMode = const <BuildMode>[
      .release,
      .debug,
      .profile,
    ].firstWhere(supportedModes.contains, orElse: () => supportedModes.first);
    registerOptionBundle(const CommonBuildOptionsBundle());
    registerOptionBundle(const DartCompileOptionsBundle());
    argParser.addDescriptors(<OptionDescriptor<Object?>>[
      if (supportedModes.contains(BuildMode.debug)) CommonOptions.debugMode,
      if (supportedModes.contains(BuildMode.profile)) CommonOptions.profileMode,
      if (supportedModes.contains(BuildMode.release)) CommonOptions.releaseMode,
      if (supportedModes.contains(BuildMode.jitRelease)) CommonOptions.jitReleaseMode,
      if (target.supportsFlavors) BuildInfoOptions.flavor,
      BuildInfoOptions.splitDebugInfo,
      BuildInfoOptions.obfuscate,
      BuildInfoOptions.extraFrontEndOptions,
      BuildInfoOptions.extraGenSnapshotOptions,
      BuildInfoOptions.trackWidgetCreation,
      if (target.supportsSizeAnalysis) ...const <OptionDescriptor<Object?>>[
        BuildInfoOptions.analyzeSize,
        BuildInfoOptions.codeSizeDirectory,
      ],
    ], verboseHelp: verboseHelp);

    if (target.targetPlatforms.length > 1) {
      argParser.addOption(
        _targetPlatformOption,
        allowed: target.targetPlatforms,
        defaultsTo: target.targetPlatforms.first,
        help: 'The target platform for which the app is compiled.',
      );
    }

    final String extensionName = _buildManager.extensionNameForBuildTarget(target.name);
    for (final ExtensionFlag flag in target.flags) {
      if (_registerCustomOption(
        extensionName: extensionName,
        isNegatableFlag: flag.negatable,
        kind: 'flag',
        name: flag.name,
        register: () => argParser.addFlag(
          flag.name,
          defaultsTo: flag.defaultsTo,
          help: flag.help,
          hide: !verboseHelp && (flag.hide || flag.deprecated != null),
          negatable: flag.negatable,
        ),
      )) {
        _registeredFlags.add(flag);
      }
    }

    for (final ExtensionOption option in target.options) {
      if (_registerCustomOption(
        extensionName: extensionName,
        isNegatableFlag: false,
        kind: 'option',
        name: option.name,
        register: () => argParser.addOption(
          option.name,
          allowed: option.allowed,
          allowedHelp: option.allowedHelp,
          defaultsTo: option.defaultsTo,
          help: option.help,
          hide: !verboseHelp && !option.mandatory && (option.hide || option.deprecated != null),
          mandatory: option.mandatory,
          valueHelp: option.valueHelp,
        ),
      )) {
        _registeredOptions.add(option);
      }
    }
  }

  static const String _targetPlatformOption = 'target-platform';

  // Built-in option names read via OptionDescriptor.getValue/hasOption in
  // FlutterCommand.{getBuildMode,getBuildInfo,_updateCacheAndValidate} even
  // when omitted from argParser for a specific target capability profile.
  static final _reservedBuiltInOptions = <String>{
    BuildInfoOptions.analyzeSize.name,
    BuildInfoOptions.androidGradleDaemon.name,
    BuildInfoOptions.androidProjectArg.name,
    BuildInfoOptions.androidProjectCacheDir.name,
    BuildInfoOptions.androidSkipBuildDependencyValidation.name,
    BuildInfoOptions.assumeInitializeFromDillUpToDate.name,
    BuildInfoOptions.codeSizeDirectory.name,
    BuildInfoOptions.flavor.name,
    BuildInfoOptions.frontendServerStarterPath.name,
    BuildInfoOptions.initializeFromDill.name,
    BuildInfoOptions.performanceMeasurementFile.name,
    CommonOptions.debugMode.name,
    CommonOptions.deviceConnection.name,
    CommonOptions.deviceTimeout.name,
    CommonOptions.jitReleaseMode.name,
    CommonOptions.localWebSdk.name,
    CommonOptions.machine.name,
    CommonOptions.offline.name,
    CommonOptions.profileMode.name,
    CommonOptions.releaseMode.name,
    DebuggingOptionDescriptors.enableHcpp.name,
    WebOptions.deprecatedJsInterop.name,
    WebOptions.webResourcesCdn.name,
  };

  final ExtensionBuildManager _buildManager;
  final _registeredFlags = <ExtensionFlag>[];
  final _registeredOptions = <ExtensionOption>[];

  /// The custom build target definition provided by the tool extension.
  final ExtensionBuildTarget target;

  @override
  String get name => target.name;

  @override
  String get description => target.description;

  bool _registerCustomOption({
    required String extensionName,
    required bool isNegatableFlag,
    required String kind,
    required String name,
    required void Function() register,
  }) {
    final bool collidesWithExisting =
        _reservedBuiltInOptions.contains(name) || argParser.findByNameOrAlias(name) != null;
    var collidesWithNegated = false;
    if (name.startsWith('no-')) {
      final String baseName = name.substring(3);
      final Option? existing = argParser.findByNameOrAlias(baseName);
      collidesWithNegated =
          _reservedBuiltInOptions.contains(baseName) ||
          (existing != null && existing.isFlag && (existing.negatable ?? false));
    }
    final bool collidesWithNoPrefix =
        isNegatableFlag &&
        (_reservedBuiltInOptions.contains('no-$name') ||
            argParser.findByNameOrAlias('no-$name') != null);
    if (collidesWithExisting || collidesWithNegated || collidesWithNoPrefix) {
      logger.printWarning(
        'Skipping custom build $kind "--$name" on build target "${target.name}" '
        'from extension "$extensionName" because an option with that name already exists.',
      );
      return false;
    }
    try {
      register();
    } on ArgumentError catch (e) {
      logger.printWarning(
        'Skipping invalid custom build $kind "--$name" on build target "${target.name}" '
        'from extension "$extensionName": ${e.message}',
      );
      return false;
    }
    return true;
  }

  @override
  Future<void> validateCommand() async {
    for (final ExtensionOption option in _registeredOptions) {
      if (option.mandatory && !argResults!.wasParsed(option.name)) {
        usageException('Option "--${option.name}" is mandatory.');
      }
    }
    await super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(
      :Artifacts artifacts,
      :Cache cache,
      :Config config,
      :FileSystem fs,
      :FileSystemUtils fileSystemUtils,
    ) = toolContext;

    for (final ExtensionFlag(:String? deprecated, :String name) in _registeredFlags) {
      if (deprecated != null && argResults!.wasParsed(name)) {
        logger.printWarning('Warning: "--$name" is deprecated: $deprecated');
      }
    }
    for (final ExtensionOption(:String? deprecated, :String name) in _registeredOptions) {
      if (deprecated != null && argResults!.wasParsed(name)) {
        logger.printWarning('Warning: "--$name" is deprecated: $deprecated');
      }
    }

    final Directory projectDir = fs.currentDirectory;
    final FlutterProject flutterProject = project;
    final BuildInfo buildInfo = await getBuildInfo();
    final String? selectedTargetPlatform = target.targetPlatforms.length > 1
        ? stringArg(_targetPlatformOption)
        : target.targetPlatforms.firstOrNull;
    final Directory outputDir = resolveExtensionOutputDir(
      buildMode: buildInfo.mode,
      buildOutputDir: projectDir.childDirectory(getBuildDirectory(config, fs)),
      fileSystem: fs,
      projectDir: projectDir,
      target: target,
      targetPlatform: selectedTargetPlatform,
    );
    final Map<String, String> resolvedArtifacts = resolveExtensionBuildTargetArtifacts(
      artifacts: artifacts,
      buildMode: buildInfo.mode,
      target: target,
      targetPlatform: selectedTargetPlatform,
    );
    final List<ExtensionPlugin> plugins = await resolveExtensionBuildTargetPlugins(
      logger: logger,
      project: flutterProject,
      releaseMode: buildInfo.mode.isRelease,
      target: target,
    );

    final buildFlags = <String, bool>{
      for (final ExtensionFlag(:String name) in _registeredFlags) name: boolArg(name),
    };
    final buildOptions = <String, String>{
      for (final ExtensionOption(:String name) in _registeredOptions)
        if (stringArg(name) case final String value) name: value,
    };
    final String? targetDeviceId = switch (globalResults?[FlutterGlobalOptions.kDeviceIdOption]) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };
    final Uri? splitDebugInfo = resolveOptionalDirectoryUri(
      buildInfo.splitDebugInfoPath,
      baseDir: projectDir,
      fileSystem: fs,
    );
    final Uri? codeSizeDirectory = resolveOptionalDirectoryUri(
      buildInfo.codeSizeDirectory,
      baseDir: projectDir,
      fileSystem: fs,
    );
    final Map<String, String> dartDefines = parseExtensionDartDefines(buildInfo.dartDefines);
    if (!target.supportsFlavors) {
      dartDefines.remove(kAppFlavor);
    }

    final ExtensionBuildResult result;
    try {
      result = await _buildManager.build(
        context: ExtensionBuildContext(
          buildFlags: buildFlags,
          buildMode: buildInfo.mode,
          buildName: buildInfo.buildName ?? flutterProject.manifest.buildName,
          buildNumber: buildInfo.buildNumber ?? flutterProject.manifest.buildNumber,
          buildOptions: buildOptions,
          codeSizeDirectory: codeSizeDirectory,
          dartDefines: dartDefines,
          dartObfuscation: buildInfo.dartObfuscation,
          extraFrontEndOptions: buildInfo.extraFrontEndOptions,
          extraGenSnapshotOptions: buildInfo.extraGenSnapshotOptions,
          flavor: target.supportsFlavors ? buildInfo.flavor : null,
          flutterRoot: fs.directory(cache.flutterRoot).uri,
          mainPath: fs.file(targetFile).absolute.path,
          outputDir: outputDir.uri,
          plugins: plugins,
          projectRoot: projectDir.uri,
          resolvedArtifacts: resolvedArtifacts,
          splitDebugInfo: splitDebugInfo,
          targetDeviceId: targetDeviceId,
          targetPlatform: selectedTargetPlatform,
          trackWidgetCreation: buildInfo.mode == BuildMode.debug && buildInfo.trackWidgetCreation,
          treeShakeIcons: buildInfo.treeShakeIcons,
        ),
        targetName: target.name,
      );
    } on ToolExtensionException catch (e) {
      throwToolExit(e.message.isNotEmpty ? 'Build failed: ${e.message}' : 'Build failed.');
    }

    final Uri? bundleDirectoryUri = result.bundleDirectoryUri;
    if (codeSizeDirectory != null && bundleDirectoryUri != null) {
      final String analysisPlatform = selectedTargetPlatform ?? target.name;
      final Directory codeSizeDir = fs.directory(codeSizeDirectory);
      final File codeSizeFile = codeSizeDir.childFile('snapshot.$analysisPlatform.json');
      final File precompilerTrace = codeSizeDir.childFile('trace.$analysisPlatform.json');
      if (!codeSizeFile.existsSync() || !precompilerTrace.existsSync()) {
        throwToolExit(
          'Code size analysis failed for "${target.name}": expected '
          '"${codeSizeFile.basename}" and "${precompilerTrace.basename}" in '
          '"${codeSizeDir.path}".',
        );
      }
      final Directory bundleDir = fs.directory(bundleDirectoryUri);
      if (!_containsFileNamed(bundleDir, result.aotSnapshotFileName)) {
        throwToolExit(
          'Code size analysis failed for "${target.name}": could not find AOT snapshot '
          '"${result.aotSnapshotFileName}" in bundle directory "${bundleDir.path}".',
        );
      }
      final sizeAnalyzer = SizeAnalyzer(
        fileSystem: fs,
        logger: logger,
        analytics: analytics,
        appFilenamePattern: result.aotSnapshotFileName,
      );
      final Map<String, Object?> output = await sizeAnalyzer.analyzeAotSnapshot(
        aotSnapshot: codeSizeFile,
        outputDirectory: bundleDir,
        precompilerTrace: precompilerTrace,
        type: target.name,
      );
      final File outputFile = fileSystemUtils.getUniqueFile(
        fs.directory(fileSystemUtils.homeDirPath).childDirectory('.flutter-devtools'),
        '$analysisPlatform-code-size-analysis',
        'json',
      )..writeAsStringSync(jsonEncode(output));
      logger.printStatus(
        'A summary of your ${target.name} bundle analysis can be found at: ${outputFile.path}',
      );
      logger.printStatus(
        '\nTo analyze your app size in Dart DevTools, run the following command:\n'
        'dart devtools --appSizeBase=${outputFile.path}',
      );
    }

    return FlutterCommandResult.success();
  }

  static bool _containsFileNamed(Directory directory, String fileName) {
    if (!directory.existsSync()) {
      return false;
    }
    for (final FileSystemEntity entity in directory.listSync(recursive: true, followLinks: false)) {
      if (entity is File && entity.basename == fileName) {
        return true;
      }
    }
    return false;
  }
}
