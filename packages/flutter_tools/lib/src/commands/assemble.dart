// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart'
    show
        ExtensionAssembleTarget,
        ExtensionBuildContext,
        ExtensionBuildTarget,
        ExtensionNativeAssetsConfig,
        ToolExtensionException;
import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android/android_sdk.dart';
import '../artifacts.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/depfile.dart';
import '../build_system/targets/android.dart';
import '../build_system/targets/assets.dart';
import '../build_system/targets/common.dart';
import '../build_system/targets/deferred_components.dart';
import '../build_system/targets/extension.dart';
import '../build_system/targets/ios.dart';
import '../build_system/targets/linux.dart';
import '../build_system/targets/macos.dart';
import '../build_system/targets/native_assets.dart';
import '../build_system/targets/windows.dart';
import '../cache.dart';
import '../convert.dart';
import '../experimental/extension_artifact_manager.dart';
import '../experimental/extension_build_manager.dart';
import '../macos/xcode.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import '../version.dart';
import '../windows/visual_studio.dart';

/// All currently implemented targets.
var _kDefaultTargets = <Target>[
  // Shared targets
  const CopyAssets(),
  const InstallCodeAssets(),
  const KernelSnapshot(),
  const AotElfProfile(TargetPlatform.android_arm),
  const AotElfRelease(TargetPlatform.android_arm),
  const AotAssemblyProfile(),
  const AotAssemblyRelease(),
  // macOS targets
  const DebugMacOSFramework(),
  const DebugMacOSBundleFlutterAssets(),
  const ProfileMacOSBundleFlutterAssets(),
  const ReleaseMacOSBundleFlutterAssets(),
  const DebugUnpackMacOS(),
  const ProfileUnpackMacOS(),
  const ReleaseUnpackMacOS(),
  const UnpackMacOSVmService(),
  // Linux targets
  const DebugBundleLinuxAssets(TargetPlatform.linux_x64),
  const DebugBundleLinuxAssets(TargetPlatform.linux_arm64),
  const DebugBundleLinuxAssets(TargetPlatform.linux_riscv64),
  const ProfileBundleLinuxAssets(TargetPlatform.linux_x64),
  const ProfileBundleLinuxAssets(TargetPlatform.linux_arm64),
  const ProfileBundleLinuxAssets(TargetPlatform.linux_riscv64),
  const ReleaseBundleLinuxAssets(TargetPlatform.linux_x64),
  const ReleaseBundleLinuxAssets(TargetPlatform.linux_arm64),
  const ReleaseBundleLinuxAssets(TargetPlatform.linux_riscv64),
  const ReleaseAndroidApplication(),
  // This is a one-off rule for bundle and aot compat.
  const CopyFlutterBundle(),
  // Android targets,
  const DebugAndroidApplication(),
  const ProfileAndroidApplication(),
  // Android ABI specific AOT rules.
  androidArmProfileBundle,
  androidArm64ProfileBundle,
  androidx64ProfileBundle,
  androidArmReleaseBundle,
  androidArm64ReleaseBundle,
  androidx64ReleaseBundle,
  // Deferred component enabled AOT rules
  androidArmProfileDeferredComponentsBundle,
  androidArm64ProfileDeferredComponentsBundle,
  androidx64ProfileDeferredComponentsBundle,
  androidArmReleaseDeferredComponentsBundle,
  androidArm64ReleaseDeferredComponentsBundle,
  androidx64ReleaseDeferredComponentsBundle,
  // iOS targets
  const DebugIosApplicationBundle(),
  const ProfileIosApplicationBundle(),
  const ReleaseIosApplicationBundle(),
  const DebugUnpackIOS(),
  const ProfileUnpackIOS(),
  const ReleaseUnpackIOS(),
  const UnpackIosVmService(),
  // Windows targets
  const UnpackWindows(TargetPlatform.windows_x64),
  const UnpackWindows(TargetPlatform.windows_arm64),
  const DebugBundleWindowsAssets(TargetPlatform.windows_x64),
  const DebugBundleWindowsAssets(TargetPlatform.windows_arm64),
  const ProfileBundleWindowsAssets(TargetPlatform.windows_x64),
  const ProfileBundleWindowsAssets(TargetPlatform.windows_arm64),
  const ReleaseBundleWindowsAssets(TargetPlatform.windows_x64),
  const ReleaseBundleWindowsAssets(TargetPlatform.windows_arm64),
];

/// Dependencies required by [AssembleCommand].
abstract interface class AssembleCommandContext
    implements
        AndroidSdkLocatorProvider,
        ArtifactsProvider,
        BuildSystemProvider,
        ExtensionArtifactManagerProvider,
        ExtensionBuildManagerProvider,
        FlutterCommandContext,
        ProcessManagerProvider,
        VisualStudioProvider,
        XcodeProvider {}

/// Assemble provides a low level API to interact with the flutter tool build
/// system.
class AssembleCommand extends FlutterCommand<AssembleCommandContext> {
  AssembleCommand({required super.context, super.verboseHelp = false}) {
    requiresPubspecYaml();
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      _define,
      CommonOptions.dartDefines,
      CommonOptions.dartDefineFromFile,
      BuildInfoOptions.performanceMeasurementFile,
      _input,
      _depfile,
      _buildInputs,
      _buildOutputs,
      _output,
      BuildInfoOptions.extraFrontEndOptions,
      BuildInfoOptions.extraGenSnapshotOptions,
      _resourcePoolSize,
    ], verboseHelp: verboseHelp);
  }

  static const _define = MultiOptionDescriptor(
    name: 'define',
    abbr: 'd',
    valueHelp: 'target=key=value',
    verboseOnly: true,
    help:
        'DEPRECATED. Use "--dart-define" or "-D" instead for consistency.\n'
        '\n'
        'Allows passing configuration to a target, as in "--define=target=key=value".',
  );

  static const _input = MultiOptionDescriptor(
    name: 'input',
    abbr: 'i',
    help:
        'Allows passing additional inputs with "--input=key=value". Unlike '
        'defines, additional inputs do not generate a new configuration; instead '
        'they are treated as dependencies of the targets that use them.',
  );

  static const _depfile = StringOptionDescriptor(
    name: 'depfile',
    help:
        'A file path where a depfile will be written. '
        'This contains all build inputs and outputs in a Make-style syntax.',
  );

  static const _buildInputs = StringOptionDescriptor(
    name: 'build-inputs',
    help:
        'A file path where a newline-separated '
        'file containing all inputs used will be written after a build. '
        'This file is not included as a build input or output. This file is not '
        'written if the build fails for any reason.',
  );

  static const _buildOutputs = StringOptionDescriptor(
    name: 'build-outputs',
    help:
        'A file path where a newline-separated '
        'file containing all outputs created will be written after a build. '
        'This file is not included as a build input or output. This file is not '
        'written if the build fails for any reason.',
  );

  static const _output = StringOptionDescriptor(
    name: 'output',
    abbr: 'o',
    help:
        'A directory where output '
        'files will be written. Must be either absolute or relative from the '
        'root of the current Flutter project.',
  );

  static const _resourcePoolSize = StringOptionDescriptor(
    name: 'resource-pool-size',
    help: 'The maximum number of concurrent tasks the build system will run.',
  );

  @override
  bool get hidden => !verboseHelp;

  @override
  String get description => 'Assemble and build Flutter resources.';

  @override
  String get name => 'assemble';

  @override
  String get category => FlutterCommandCategory.project;

  @override
  Future<Event> unifiedAnalyticsUsageValues(String commandPath) async {
    final Map<String, String> defines = await _assembleDefines;
    return Event.commandUsageValues(
      workflow: commandPath,
      commandHasTerminal: hasTerminal,
      buildBundleTargetPlatform: defines[kTargetPlatform],
      buildBundleIsModule: project.isModule,
    );
  }

  late final Future<Map<String, String>> _assembleDefines = _resolveAssembleDefines();

  Future<Map<String, String>> _resolveAssembleDefines() async {
    if (hasExtensionPlatformDefines(_cliDefines) && !context.featureFlags.isToolExtensionsEnabled) {
      throwToolExit(
        'Extension platform defines ("$kExtensionBuildTarget", "$kExtensionNativeAssetsConfigs", '
        '"$kExtensionPluginPlatformKey") require the tool extensions feature to be enabled '
        '(set FLUTTER_TOOL_EXTENSIONS=true or run "flutter config --enable-tool-extensions").',
      );
    }
    // Validate early so malformed plugin keys fail even on non-kernel targets
    // like copy_assets.
    resolveCustomPluginPlatformKey(_cliDefines);
    final String? buildTargetName = _cliDefines[kExtensionBuildTarget]?.trim();
    if (buildTargetName == null || buildTargetName.isEmpty) {
      return _cliDefines;
    }
    final Map<String, String> extensionDefines = await context.extensionBuildManager
        .resolveAssembleEnvironmentDefines(buildTargetName, _cliDefines);
    return <String, String>{..._cliDefines, ...extensionDefines};
  }

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async {
    final Map<String, String> defines = await _assembleDefines;
    final String? platform = defines[kTargetPlatform]?.trim();
    if (platform == null || platform.isEmpty) {
      return super.requiredArtifacts;
    }

    final TargetPlatform? targetPlatform = context.featureFlags.isToolExtensionsEnabled
        ? tryResolveTargetPlatform(platform)
        : TargetPlatform.fromName(platform);
    if (targetPlatform == null) {
      return super.requiredArtifacts;
    }
    final DevelopmentArtifact? artifact = artifactFromTargetPlatform(
      targetPlatform,
      context.featureFlags,
    );
    if (artifact != null) {
      return <DevelopmentArtifact>{artifact};
    }
    return super.requiredArtifacts;
  }

  /// The target(s) we are building.
  Future<List<Target>> createTargets() async {
    final ArgResults argumentResults = argResults!;
    if (argumentResults.rest.isEmpty) {
      throwToolExit('missing target name for flutter assemble.');
    }
    final String name = argumentResults.rest.first;
    final targetMap = <String, Target>{
      for (final Target target in _kDefaultTargets) target.name: target,
    };
    if (argumentResults.rest.any((String targetName) => !targetMap.containsKey(targetName))) {
      final ExtensionBuildManager extensionBuildManager = context.extensionBuildManager;
      final extensionTargets = <String, (ExtensionAssembleTarget, String)>{};
      for (final ExtensionAssembleTarget target
          in await extensionBuildManager.getAssembleTargets()) {
        final String extensionName = extensionBuildManager.extensionNameForAssembleTarget(
          target.name,
        );
        if (targetMap.containsKey(target.name)) {
          context.logger.printWarning(
            'Skipping custom assemble target "${target.name}" from extension "$extensionName" because a target with that name already exists.',
          );
          continue;
        }
        extensionTargets[target.name] = (target, extensionName);
      }

      final reachableNames = <String>{};
      final pending = <String>[...argumentResults.rest];
      while (pending.isNotEmpty) {
        final String current = pending.removeLast();
        if (extensionTargets[current] case (final ExtensionAssembleTarget target, _)
            when reachableNames.add(current)) {
          pending.addAll(target.dependencies);
        }
      }

      final String? cliTargetPlatform = (await _assembleDefines)[kTargetPlatform];
      final ExtensionArtifactManager? artifactManager = context.extensionArtifactManager;
      for (final targetName in reachableNames) {
        final (ExtensionAssembleTarget target, String extensionName) =
            extensionTargets[targetName]!;
        final (
          :Set<String> artifactNames,
          :Set<String>? targetPlatforms,
        ) = customArtifactRequestsForAssembleTarget(
          target,
          targetPlatform: cliTargetPlatform ?? target.targetPlatform,
        );
        final Map<String, ResolvedExtensionArtifact> extensionArtifacts =
            artifactManager != null && artifactNames.isNotEmpty
            ? await artifactManager.ensureArtifactsDownloaded(
                artifactNames: artifactNames,
                extensionName: extensionName,
                targetPlatforms: targetPlatforms,
              )
            : const <String, ResolvedExtensionArtifact>{};
        targetMap[target.name] = ExtensionTarget(
          assembleTarget: target,
          buildManager: extensionBuildManager,
          dependencyResolver: (String dependencyName) {
            final Target? dependency = targetMap[dependencyName];
            if (dependency == null) {
              throwToolExit(
                'Target "$dependencyName" required by "${target.name}" from extension "$extensionName" not found. It might not be registered.',
              );
            }
            return dependency;
          },
          extensionArtifacts: extensionArtifacts,
        );
      }
    }
    final results = <Target>[
      for (final String targetName in argumentResults.rest)
        if (targetMap.containsKey(targetName)) targetMap[targetName]!,
    ];
    if (results.isEmpty) {
      throwToolExit('No target named "$name" defined.');
    }
    return results;
  }

  bool isDeferredComponentsTargets() {
    for (final String targetName in argResults!.rest) {
      if (deferredComponentsTargets.contains(targetName)) {
        return true;
      }
    }
    return false;
  }

  bool isDebug() {
    for (final String targetName in argResults!.rest) {
      if (targetName.contains('debug')) {
        return true;
      }
    }
    return false;
  }

  late final Map<String, String> _cliDefines = _parseCliDefines();

  Map<String, String> _parseCliDefines() {
    List<String> decodedDefines;
    try {
      decodedDefines = decodeDartDefines(<String, String>{
        'dart-define': getValue(CommonOptions.dartDefines).join(','),
      }, 'dart-define');
    } on FormatException {
      throwToolExit(
        'Error parsing assemble command: The -Pdart-defines argument contains non-base64 encoded data. '
        'Check your build command and try again.',
      );
    }
    final Map<String, String> defines = _parseDefines(<String>[
      ...getValue(_define),
      ...decodedDefines,
    ]);
    if (defines.containsKey(kExtensionConfigDefines)) {
      throwToolExit(
        '"$kExtensionConfigDefines" is reserved by the Flutter tool and cannot be set via '
        '--define.',
      );
    }
    return defines;
  }

  Directory _resolveOutputDirectory() {
    final FileSystem fs = context.fs;
    String? output = getValue(_output);
    if (output == null) {
      throwToolExit('--output directory is required for assemble.');
    }
    // If path is relative, make it absolute from flutter project.
    if (fs.path.isRelative(output)) {
      output = fs.path.join(project.directory.path, output);
    }
    return fs.directory(output);
  }

  bool _hasNativeAssetsTarget(List<Target> targets) {
    final visited = <String>{};
    final queue = List<Target>.of(targets);
    while (queue.isNotEmpty) {
      final Target current = queue.removeLast();
      if (!visited.add(current.name)) {
        continue;
      }
      if (current is BuildHooks) {
        return true;
      }
      queue.addAll(current.dependencies);
    }
    return false;
  }

  Future<Map<String, String>> _resolveNativeAssetsDefines({
    required Map<String, String> assembleDefines,
    required ExtensionBuildManager extensionBuildManager,
    required Directory outputDir,
    required List<Target> targets,
  }) async {
    final String? buildTargetName = assembleDefines[kExtensionBuildTarget]?.trim();
    if (!context.featureFlags.isNativeAssetsEnabled ||
        buildTargetName == null ||
        buildTargetName.isEmpty ||
        (assembleDefines[kExtensionNativeAssetsConfigs]?.trim().isNotEmpty ?? false) ||
        !_hasNativeAssetsTarget(targets)) {
      return const <String, String>{};
    }
    final ExtensionBuildTarget matchedTarget = (await extensionBuildManager.getBuildTargets())
        .firstWhere((ExtensionBuildTarget t) => t.name == buildTargetName);
    final AssembleCommandContext(
      :Artifacts artifacts,
      :Cache cache,
      :ExtensionArtifactManager? extensionArtifactManager,
      :FileSystem fs,
    ) = context;
    final ParsedAssembleContextDefines parsed = parseAssembleContextDefines(
      assembleDefines,
      fileSystem: fs,
      projectDir: project.directory,
    );
    final String? rawTargetPlatform = assembleDefines[kTargetPlatform]?.trim();
    final String? targetPlatform = (rawTargetPlatform != null && rawTargetPlatform.isNotEmpty)
        ? rawTargetPlatform
        : null;
    final Set<String> customArtifactNames = customArtifactNamesForBuildTarget(matchedTarget);
    final Map<String, ResolvedExtensionArtifact> extensionArtifacts =
        extensionArtifactManager != null && customArtifactNames.isNotEmpty
        ? await extensionArtifactManager.ensureArtifactsDownloaded(
            artifactNames: customArtifactNames,
            extensionName: extensionBuildManager.extensionNameForBuildTarget(matchedTarget.name),
            targetPlatforms: targetPlatform != null ? <String>{targetPlatform} : null,
          )
        : const <String, ResolvedExtensionArtifact>{};
    final List<ExtensionNativeAssetsConfig> configs = await extensionBuildManager
        .resolveNativeAssetsConfig(
          context: ExtensionBuildContext(
            buildMode: parsed.buildMode,
            buildName: parsed.buildName,
            buildNumber: parsed.buildNumber,
            codeSizeDirectory: parsed.codeSizeDirectory,
            dartDefines: parsed.dartDefines,
            dartObfuscation: parsed.dartObfuscation,
            extraFrontEndOptions: parsed.extraFrontEndOptions,
            extraGenSnapshotOptions: parsed.extraGenSnapshotOptions,
            flavor: parsed.flavor,
            flutterRoot: fs.directory(cache.flutterRoot).uri,
            mainPath: parsed.mainPath,
            outputDir: outputDir.uri,
            projectRoot: project.directory.uri,
            resolvedArtifacts: resolveExtensionBuildTargetArtifacts(
              artifacts: artifacts,
              buildMode: parsed.buildMode,
              extensionArtifacts: extensionArtifacts,
              target: matchedTarget,
              targetPlatform: targetPlatform,
            ),
            splitDebugInfo: parsed.splitDebugInfo,
            targetPlatform: targetPlatform,
            trackWidgetCreation: parsed.trackWidgetCreation,
            treeShakeIcons: parsed.treeShakeIcons,
          ),
          targetName: matchedTarget.name,
        );
    if (configs.isEmpty) {
      return const <String, String>{};
    }
    return <String, String>{
      kExtensionNativeAssetsConfigs: encodeExtensionNativeAssetsConfigs(configs),
    };
  }

  /// The environmental configuration for a build invocation.
  Environment _createEnvironment({
    required Map<String, String> defines,
    required Directory outputDir,
  }) {
    final AssembleCommandContext(
      :Artifacts artifacts,
      :Cache cache,
      :FileSystem fs,
      :FlutterVersion flutterVersion,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :FlutterProjectFactory projectFactory,
    ) = context;
    final FlutterProject project = this.project;

    return Environment(
      outputDir: outputDir,
      buildDir: project.directory.childDirectory('.dart_tool').childDirectory('flutter_build'),
      projectDir: project.directory,
      packageConfigPath: packageConfigPath(),
      defines: defines,
      inputs: _parseDefines(getValue(_input)),
      cacheDir: cache.getRoot(),
      flutterRootDir: fs.directory(cache.flutterRoot),
      artifacts: artifacts,
      fileSystem: fs,
      logger: logger,
      processManager: processManager,
      analytics: analytics,
      androidSdkBuilder: () => context.androidSdkLocator.androidSdk,
      featureFlags: context.featureFlags,
      platform: platform,
      projectFactory: projectFactory,
      visualStudio: context.visualStudio,
      xcode: context.xcode,
      engineVersion: artifacts.usesLocalArtifacts ? null : flutterVersion.engineRevision,
      generateDartPluginRegistry: true,
    );
  }

  Map<String, String> _parseDefines(List<String> values) {
    final results = <String, String>{};
    for (final chunk in values) {
      if (chunk.isEmpty) {
        continue;
      }
      final int indexEquals = chunk.indexOf('=');
      if (indexEquals == -1) {
        throwToolExit('Improperly formatted define flag: $chunk');
      }
      final String key = chunk.substring(0, indexEquals);
      final String value = chunk.substring(indexEquals + 1);
      results[key] = value;
    }
    if (wasParsed(BuildInfoOptions.extraGenSnapshotOptions)) {
      results[kExtraGenSnapshotOptions] = getValue(BuildInfoOptions.extraGenSnapshotOptions)
          .join(',');
    }

    final Map<String, Object?> defineConfigJsonMap = extractDartDefineConfigJsonMap();
    final List<String> dartDefines = extractDartDefines(defineConfigJsonMap: defineConfigJsonMap);
    if (dartDefines.isNotEmpty) {
      results[kDartDefines] = dartDefines.join(',');
    }

    results[kDeferredComponents] = 'false';
    if (project.manifest.deferredComponents != null &&
        isDeferredComponentsTargets() &&
        !isDebug()) {
      results[kDeferredComponents] = 'true';
    }
    if (wasParsed(BuildInfoOptions.extraFrontEndOptions)) {
      results[kExtraFrontEndOptions] = getValue(BuildInfoOptions.extraFrontEndOptions).join(',');
    }
    return results;
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final AssembleCommandContext(
      :ExtensionBuildManager extensionBuildManager,
      :FileSystem fs,
      :Logger logger,
    ) = context;
    final Map<String, String> assembleDefines = await _assembleDefines;
    final List<Target> targets = await createTargets();
    final Directory outputDir = _resolveOutputDirectory();
    final extraDefines = <String, String>{};
    final Iterable<String> extensionTargetNames = targets.whereType<ExtensionTarget>().map(
      (ExtensionTarget target) => target.name,
    );
    if (extensionTargetNames.isNotEmpty) {
      try {
        final Map<String, Map<String, Object?>> extensionConfigs = await extensionBuildManager
            .getAssembleConfigurations(extensionTargetNames);
        if (extensionConfigs.isNotEmpty) {
          extraDefines[kExtensionConfigDefines] = encodeExtensionConfigDefines(extensionConfigs);
        }
      } on ToolExtensionException catch (e) {
        throwToolExit(
          e.message.isNotEmpty
              ? 'Failed to resolve extension configuration: ${e.message}'
              : 'Failed to resolve extension configuration.',
        );
      }
    }
    extraDefines.addAll(
      await _resolveNativeAssetsDefines(
        assembleDefines: assembleDefines,
        extensionBuildManager: extensionBuildManager,
        outputDir: outputDir,
        targets: targets,
      ),
    );
    final Environment environment = _createEnvironment(
      defines: <String, String>{...assembleDefines, ...extraDefines},
      outputDir: outputDir,
    );
    final nonDeferredTargets = <Target>[];
    final List<Target> deferredTargets = <AndroidAotDeferredComponentsBundle>[];
    for (final target in targets) {
      if (deferredComponentsTargets.contains(target.name)) {
        deferredTargets.add(target);
      } else {
        nonDeferredTargets.add(target);
      }
    }
    Target? target;
    if (deferredTargets.isNotEmpty) {
      // Record to analytics that DeferredComponents is being used.
      analytics.send(
        Event.flutterBuildInfo(
          label: 'assemble-deferred-components',
          buildType: 'android',
          settings: deferredTargets.map((Target t) => t.name).join(','),
        ),
      );
    }
    if (project.manifest.deferredComponents != null &&
        environment.defines['validate-deferred-components'] == 'true' &&
        deferredTargets.isNotEmpty &&
        !isDebug()) {
      // Add deferred components validation target that require loading units.
      target = DeferredComponentsGenSnapshotValidatorTarget(
        deferredComponentsDependencies: deferredTargets.cast<AndroidAotDeferredComponentsBundle>(),
        nonDeferredComponentsDependencies: nonDeferredTargets,
        title: 'Deferred components gen_snapshot validation',
      );
    } else if (targets.length > 1) {
      target = CompositeTarget(targets);
    } else if (targets.isNotEmpty) {
      target = targets.single;
    }
    final BuildResult result = await context.buildSystem.build(
      target!,
      environment,
      buildSystemConfig: BuildSystemConfig(
        resourcePoolSize: wasParsed(_resourcePoolSize)
            ? int.tryParse(getValue(_resourcePoolSize)!)
            : null,
      ),
    );
    if (!result.success) {
      for (final ExceptionMeasurement measurement in result.exceptions.values) {
        if (measurement.fatal || logger.isVerbose) {
          logger.printError(
            'Target ${measurement.target} failed: ${measurement.exception}',
            stackTrace: logger.isVerbose ? measurement.stackTrace : null,
          );
        }
      }
      throwToolExit('');
    }
    logger.printTrace('build succeeded.');

    if (wasParsed(_buildInputs)) {
      writeListIfChanged(result.inputFiles, getValue(_buildInputs)!, fs: fs);
    }
    if (wasParsed(_buildOutputs)) {
      writeListIfChanged(result.outputFiles, getValue(_buildOutputs)!, fs: fs);
    }
    if (wasParsed(BuildInfoOptions.performanceMeasurementFile)) {
      final File outFile = fs.file(getValue(BuildInfoOptions.performanceMeasurementFile));
      writePerformanceData(result.performance.values, outFile);
    }
    if (wasParsed(_depfile)) {
      final File depfileFile = fs.file(getValue(_depfile));
      final depfile = Depfile(result.inputFiles, result.outputFiles);
      environment.depFileService.writeToFile(depfile, depfileFile);
    }
    return FlutterCommandResult.success();
  }
}

@visibleForTesting
void writeListIfChanged(List<File> files, String path, {required FileSystem fs}) {
  final File file = fs.file(path);
  final buffer = StringBuffer();
  // These files are already sorted.
  for (final file in files) {
    buffer.writeln(file.path);
  }
  final newContents = buffer.toString();
  if (!file.existsSync()) {
    file.writeAsStringSync(newContents);
  }
  final String currentContents = file.readAsStringSync();
  if (currentContents != newContents) {
    file.writeAsStringSync(newContents);
  }
}

/// Output performance measurement data in [outFile].
@visibleForTesting
void writePerformanceData(Iterable<PerformanceMeasurement> measurements, File outFile) {
  final jsonData = <String, Object>{
    'targets': <Object>[
      for (final PerformanceMeasurement measurement in measurements)
        <String, Object>{
          'name': measurement.analyticsName,
          'skipped': measurement.skipped,
          'succeeded': measurement.succeeded,
          'elapsedMilliseconds': measurement.elapsedMilliseconds,
        },
    ],
  };
  if (!outFile.parent.existsSync()) {
    outFile.parent.createSync(recursive: true);
  }
  outFile.writeAsStringSync(json.encode(jsonData));
}
