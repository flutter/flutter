// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Convert invalid UTF-8 in CLI defines to FormatException rather than
// convert.dart's bug-report ToolExit.
import 'dart:convert' as cnv show Utf8Decoder; // flutter_ignore: dart_convert_import

import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode, Depfile;

import '../../artifacts.dart';
import '../../base/common.dart';
import '../../base/error_handling_io.dart';
import '../../base/file_system.dart';
import '../../base/logger.dart';
import '../../build_info.dart';
import '../../convert.dart';
import '../../experimental/extension_build_manager.dart';
import '../../flutter_plugins.dart';
import '../../plugins.dart';
import '../../project.dart';
import '../build_system.dart';
import '../depfile.dart';
import '../exceptions.dart';

/// The build define key used to hash an extension's owned `flutter config`
/// values into [Environment.defines] so configuration changes invalidate
/// cached `flutter assemble` outputs.
const kExtensionConfigDefines = 'ExtensionConfigDefines';

const _standardAssembleDefineKeys = <String>{
  kBuildMode,
  kBuildName,
  kBuildNumber,
  kCodeSizeDirectory,
  kDartDefines,
  kDartObfuscation,
  kDeferredComponents,
  kExtensionConfigDefines,
  kExtraFrontEndOptions,
  kExtraGenSnapshotOptions,
  kFileSystemRoots,
  kFileSystemScheme,
  kFlavor,
  kFrontendServerStarterPath,
  kIconTreeShakerFlag,
  kSplitDebugInfo,
  kTargetFile,
  kTargetPlatform,
  kTrackWidgetCreation,
  kUseLocalCanvasKitFlag,
};

/// Resolves an optional directory path (relative to [baseDir] or absolute)
/// into a normalized absolute trailing-slash directory [Uri], returning `null`
/// when [rawPath] is null or empty.
Uri? resolveOptionalDirectoryUri(
  String? rawPath, {
  required Directory baseDir,
  required FileSystem fileSystem,
}) {
  if (rawPath == null || rawPath.isEmpty) {
    return null;
  }
  final Directory resolved = fileSystem.path.isRelative(rawPath)
      ? baseDir.childDirectory(rawPath)
      : fileSystem.directory(rawPath);
  return fileSystem.directory(fileSystem.path.normalize(resolved.absolute.path)).uri;
}

/// Encodes per-target extension configurations deterministically (sorted by
/// target name and configuration key) into a JSON string suitable for
/// [Environment.defines].
String encodeExtensionConfigDefines(Map<String, Map<String, Object?>> targetConfigurations) {
  final List<String> sortedTargets = targetConfigurations.keys.toList()..sort();
  final sorted = <String, Map<String, Object?>>{};
  for (final targetName in sortedTargets) {
    final Map<String, Object?> config = targetConfigurations[targetName]!;
    final List<String> sortedKeys = config.keys.toList()..sort();
    sorted[targetName] = <String, Object?>{for (final String key in sortedKeys) key: config[key]};
  }
  return json.encode(sorted);
}

/// Decodes [targetName]'s configuration map from a per-target
/// [kExtensionConfigDefines] JSON string.
Map<String, Object?> decodeExtensionConfigDefines(String? encoded, {required String targetName}) {
  if (encoded == null || encoded.isEmpty) {
    return const <String, Object?>{};
  }
  try {
    if (json.decode(encoded) case final Map<String, Object?> map) {
      if (map[targetName] case final Map<String, Object?> targetMap) {
        return <String, Object?>{
          for (final MapEntry(:String key, :Object? value) in targetMap.entries)
            if (value is bool || value is String) key: value,
        };
      }
    }
  } on FormatException {
    // Ignore malformed JSON defines.
  }
  return const <String, Object?>{};
}

/// Resolves a build target dependency by its [dependency] name.
typedef DependencyResolverCallback = Target Function(String dependency);

/// Encodes [configs] as a base64-encoded UTF-8 JSON string suitable for
/// [kExtensionNativeAssetsConfigs].
String encodeExtensionNativeAssetsConfigs(List<ExtensionNativeAssetsConfig> configs) =>
    base64.encode(
      utf8.encode(
        json.encode(<Map<String, Object?>>[
          for (final ExtensionNativeAssetsConfig config in configs) config.toMap(),
        ]),
      ),
    );

/// Parses [kExtensionNativeAssetsConfigs] from [defines], returning an empty
/// list when the define is absent or blank.
///
/// Throws a [ToolExit] if the define value is not valid base64, UTF-8, or JSON,
/// or does not match the [ExtensionNativeAssetsConfig] schema.
List<ExtensionNativeAssetsConfig> parseExtensionNativeAssetsConfigs(Map<String, String> defines) {
  final String? raw = defines[kExtensionNativeAssetsConfigs]?.trim();
  if (raw == null || raw.isEmpty) {
    return const <ExtensionNativeAssetsConfig>[];
  }
  try {
    final Object? decoded = json.decode(const cnv.Utf8Decoder().convert(base64.decode(raw)));
    return ExtensionNativeAssetsConfig.listFromJson(decoded);
  } on FormatException catch (e) {
    throwToolExit('Invalid "$kExtensionNativeAssetsConfigs" define: ${e.message}');
  }
}

/// Common extension build context fields parsed from `flutter assemble` defines.
typedef ParsedAssembleContextDefines = ({
  BuildMode buildMode,
  String? buildName,
  String? buildNumber,
  Uri? codeSizeDirectory,
  Map<String, String> dartDefines,
  bool dartObfuscation,
  List<String> extraFrontEndOptions,
  List<String> extraGenSnapshotOptions,
  String? flavor,
  String mainPath,
  Uri? splitDebugInfo,
  bool trackWidgetCreation,
  bool treeShakeIcons,
});

/// Parses the common extension build context fields from `flutter assemble`
/// [defines], resolving `mainPath` and optional directory paths against
/// [projectDir].
///
/// Throws [MissingDefineException] naming [targetName] when [kBuildMode] is
/// missing or empty, or a [ToolExit] if [kBuildMode] is invalid.
ParsedAssembleContextDefines parseAssembleContextDefines(
  Map<String, String> defines, {
  required FileSystem fileSystem,
  required Directory projectDir,
  String targetName = 'assemble',
}) {
  final String? rawBuildMode = defines[kBuildMode];
  if (rawBuildMode == null || rawBuildMode.isEmpty) {
    throw MissingDefineException(kBuildMode, targetName);
  }
  final BuildMode buildMode;
  try {
    buildMode = BuildMode.fromCliName(rawBuildMode);
  } on ArgumentError {
    throwToolExit('Invalid "$kBuildMode" define: "$rawBuildMode".');
  }
  final String rawMainPath = defines[kTargetFile] ?? fileSystem.path.join('lib', 'main.dart');
  final String mainPath = fileSystem.path.normalize(
    (fileSystem.path.isRelative(rawMainPath)
            ? projectDir.childFile(rawMainPath)
            : fileSystem.file(rawMainPath))
        .absolute
        .path,
  );
  return (
    buildMode: buildMode,
    buildName: defines[kBuildName],
    buildNumber: defines[kBuildNumber],
    codeSizeDirectory: resolveOptionalDirectoryUri(
      defines[kCodeSizeDirectory],
      baseDir: projectDir,
      fileSystem: fileSystem,
    ),
    dartDefines: parseExtensionDartDefines(decodeDartDefines(defines, kDartDefines)),
    dartObfuscation: defines[kDartObfuscation] == 'true',
    extraFrontEndOptions: decodeCommaSeparated(defines, kExtraFrontEndOptions),
    extraGenSnapshotOptions: decodeCommaSeparated(defines, kExtraGenSnapshotOptions),
    flavor: defines[kFlavor],
    mainPath: mainPath,
    splitDebugInfo: resolveOptionalDirectoryUri(
      defines[kSplitDebugInfo],
      baseDir: projectDir,
      fileSystem: fileSystem,
    ),
    trackWidgetCreation: buildMode == BuildMode.debug && defines[kTrackWidgetCreation] != 'false',
    treeShakeIcons:
        buildMode != BuildMode.debug &&
        (defines[kIconTreeShakerFlag] != null
            ? defines[kIconTreeShakerFlag] == 'true'
            : buildMode.isPrecompiled),
  );
}

/// Whether [defines] contains custom platform configuration from a tool
/// extension ([kExtensionBuildTarget], [kExtensionNativeAssetsConfigs], or
/// [kExtensionPluginPlatformKey]).
bool hasExtensionPlatformDefines(Map<String, String> defines) => const <String>[
  kExtensionBuildTarget,
  kExtensionNativeAssetsConfigs,
  kExtensionPluginPlatformKey,
].any((String key) => defines[key]?.trim().isNotEmpty ?? false);

/// Resolves the custom extension plugin platform key from [defines], or returns
/// `null` if [kExtensionPluginPlatformKey] is unset or matches a built-in
/// Flutter platform.
///
/// Throws a [ToolExit] if [kExtensionPluginPlatformKey] is non-empty and does
/// not match [ExtensionBuildTarget.isValidPluginPlatformKey].
String? resolveCustomPluginPlatformKey(Map<String, String> defines) {
  final String? customPlatformKey = defines[kExtensionPluginPlatformKey]?.trim();
  if (customPlatformKey == null ||
      customPlatformKey.isEmpty ||
      Plugin.builtInPlatformKeys.contains(customPlatformKey)) {
    return null;
  }
  if (!ExtensionBuildTarget.isValidPluginPlatformKey(customPlatformKey)) {
    throwToolExit(
      'Invalid "$kExtensionPluginPlatformKey" define "$customPlatformKey": '
      '${ExtensionBuildTarget.invalidPluginPlatformKeyMessage}',
    );
  }
  return customPlatformKey;
}

/// Resolves [kTargetPlatform] from [defines] into either a built-in
/// [TargetPlatform] or a non-empty custom platform identifier.
///
/// Returns `(builtIn: null, custom: null)` when [kTargetPlatform] is absent
/// or blank. When [kTargetPlatform] is not a built-in [TargetPlatform],
/// returns `(builtIn: null, custom: raw)` only when
/// [hasExtensionPlatformDefines] is `true`; otherwise throws via
/// [TargetPlatform.fromName].
({TargetPlatform? builtIn, String? custom}) resolveTargetPlatform(Map<String, String> defines) {
  final String? raw = defines[kTargetPlatform]?.trim();
  if (raw == null || raw.isEmpty) {
    return (builtIn: null, custom: null);
  }
  final TargetPlatform? builtIn = _tryResolveTargetPlatform(raw);
  if (builtIn != null) {
    return (builtIn: builtIn, custom: null);
  }
  if (!hasExtensionPlatformDefines(defines)) {
    // Throws on unrecognized built-in TargetPlatform names.
    TargetPlatform.fromName(raw);
  }
  return (builtIn: null, custom: raw);
}

/// A `flutter assemble` target that delegates to a tool extension.
class ExtensionTarget extends Target {
  ExtensionTarget({
    required this.assembleTarget,
    required this._buildManager,
    required this._dependencyResolver,
  });

  /// The extension-defined assemble target.
  final ExtensionAssembleTarget assembleTarget;

  final ExtensionBuildManager _buildManager;
  final DependencyResolverCallback _dependencyResolver;

  @override
  String get name => assembleTarget.name;

  @override
  late final List<Target> dependencies = assembleTarget.dependencies
      .map(_dependencyResolver)
      .toList();

  late final TargetPlatform? _defaultTargetPlatform = _tryResolveTargetPlatform(
    assembleTarget.targetPlatform,
  );

  /// Static input sources for this target.
  ///
  /// [resolveInputs] resolves the concrete input files at build time by
  /// supplying [BuildMode] from the build [Environment] to mode-dependent
  /// artifacts.
  @override
  late final List<Source> inputs = assembleTarget.inputs
      .map(
        (ExtensionSource s) => _toHostSource(
          s,
          defaultTargetPlatform: _defaultTargetPlatform,
          targetPlatformName: assembleTarget.targetPlatform,
        ),
      )
      .toList();

  /// Static output sources for this target.
  ///
  /// [resolveOutputs] resolves the concrete output files at build time by
  /// supplying [BuildMode] from the build [Environment] to mode-dependent
  /// artifacts.
  @override
  late final List<Source> outputs = assembleTarget.outputs
      .map(
        (ExtensionSource s) => _toHostSource(
          s,
          defaultTargetPlatform: _defaultTargetPlatform,
          targetPlatformName: assembleTarget.targetPlatform,
        ),
      )
      .toList();

  BuildMode? _resolveEnvironmentBuildMode(Environment environment) {
    final String? buildMode = environment.defines[kBuildMode];
    return buildMode != null ? BuildMode.fromCliName(buildMode) : null;
  }

  @override
  ResolvedFiles resolveInputs(Environment environment) =>
      _resolveSources(assembleTarget.inputs, environment, inputs: true);

  @override
  ResolvedFiles resolveOutputs(Environment environment) =>
      _resolveSources(assembleTarget.outputs, environment, inputs: false);

  ResolvedFiles _resolveSources(
    List<ExtensionSource> sources,
    Environment environment, {
    required bool inputs,
  }) {
    final BuildMode? mode = _resolveEnvironmentBuildMode(environment);
    final String targetPlatformName =
        environment.defines[kTargetPlatform] ?? assembleTarget.targetPlatform;
    final TargetPlatform? defaultTargetPlatform = _tryResolveTargetPlatform(targetPlatformName);
    final List<Source> resolvedSources = sources
        .map(
          (ExtensionSource s) => _toHostSource(
            s,
            defaultBuildMode: mode,
            defaultTargetPlatform: defaultTargetPlatform,
            targetPlatformName: targetPlatformName,
          ),
        )
        .toList();
    final collector = SourceVisitor(environment, inputs);
    for (final source in resolvedSources) {
      source.accept(collector);
    }
    depfiles.forEach(collector.visitDepfile);
    return collector;
  }

  @override
  List<String> get depfiles => assembleTarget.depfiles;

  @override
  Future<void> build(Environment environment) async {
    final Environment(
      :Artifacts artifacts,
      :Directory buildDir,
      :Map<String, String> defines,
      :DepfileService depFileService,
      :FileSystem fileSystem,
      :Logger logger,
      :Directory outputDir,
      :Directory projectDir,
    ) = environment;
    final ParsedAssembleContextDefines parsed = parseAssembleContextDefines(
      defines,
      fileSystem: fileSystem,
      projectDir: projectDir,
      targetName: name,
    );
    final String targetPlatform = defines[kTargetPlatform] ?? assembleTarget.targetPlatform;
    final Map<String, String> resolvedArtifacts = resolveExtensionAssembleTargetArtifacts(
      artifacts: artifacts,
      buildMode: parsed.buildMode,
      target: assembleTarget,
      targetPlatform: targetPlatform,
    );
    final Map<String, Object?> configuration = decodeExtensionConfigDefines(
      defines[kExtensionConfigDefines],
      targetName: assembleTarget.name,
    );
    final extraDefines = <String, String>{
      for (final MapEntry(:String key, :String value) in defines.entries)
        if (!_standardAssembleDefineKeys.contains(key)) key: value,
    };

    // Unlike built-in targets, extensions may not rewrite every declared
    // depfile on a rebuild. Delete stale ones so the existence check below
    // catches a missing depfile instead of reusing dependencies from a prior
    // build.
    for (final String depfileName in depfiles) {
      ErrorHandlingFileSystem.deleteIfExists(buildDir.childFile(depfileName));
    }

    try {
      await _buildManager.assemble(
        context: ExtensionAssembleContext(
          buildDir: buildDir.uri,
          buildMode: parsed.buildMode,
          buildName: parsed.buildName,
          buildNumber: parsed.buildNumber,
          codeSizeDirectory: parsed.codeSizeDirectory,
          configuration: configuration,
          dartDefines: parsed.dartDefines,
          dartObfuscation: parsed.dartObfuscation,
          extraDefines: extraDefines,
          extraFrontEndOptions: parsed.extraFrontEndOptions,
          extraGenSnapshotOptions: parsed.extraGenSnapshotOptions,
          flavor: parsed.flavor,
          flutterRoot: environment.flutterRootDir.uri,
          mainPath: parsed.mainPath,
          outputDir: outputDir.uri,
          projectRoot: projectDir.uri,
          resolvedArtifacts: resolvedArtifacts,
          splitDebugInfo: parsed.splitDebugInfo,
          targetPlatform: targetPlatform,
          trackWidgetCreation: parsed.trackWidgetCreation,
          treeShakeIcons: parsed.treeShakeIcons,
        ),
        targetName: assembleTarget.name,
      );
    } on ToolExtensionException catch (e) {
      throw ExtensionAssembleException(assembleTarget.name, errorMessage: e.message);
    }

    for (final String depfileName in depfiles) {
      final File depfileFile = buildDir.childFile(depfileName);
      if (!depfileFile.existsSync()) {
        logger.printError(
          'Extension assemble target "${assembleTarget.name}" declared depfile '
          '"$depfileName", but it was not written to the build directory. '
          'Incremental build caching for this target will be disabled. '
          'Try upgrading the extension or running "flutter clean".',
        );
        continue;
      }
      final Depfile depfile;
      try {
        depfile = depFileService.parse(
          depfileFile,
          allowMalformed: false,
          baseDirectory: projectDir,
        );
      } on FormatException catch (e) {
        logger.printError(
          'Invalid depfile "$depfileName" produced by extension assemble target '
          '"${assembleTarget.name}": ${e.message} '
          'Incremental build caching for this target will be disabled. '
          'Try upgrading the extension or running "flutter clean".',
        );
        ErrorHandlingFileSystem.deleteIfExists(depfileFile);
        continue;
      }
      depFileService.writeToFile(depfile, depfileFile, writeEmpty: true);
    }
  }
}

final _placeholderRegex = RegExp(r'\{[A-Z_]+\}');

const _supportedOutputDirPlaceholders = <String>{
  BuiltInPlaceholders.outputDir,
  BuiltInPlaceholders.projectDir,
  BuiltInPlaceholders.buildMode,
  BuiltInPlaceholders.targetPlatform,
};

/// Resolves the output directory for [target] by substituting placeholders
/// (`{OUTPUT_DIR}`, `{PROJECT_DIR}`, `{BUILD_MODE}`, and `{TARGET_PLATFORM}`).
///
/// Relative paths are resolved relative to [projectDir].
/// Throws a [ToolExit] if [ExtensionBuildTarget.outputDir] contains an
/// unsupported `{...}` placeholder or uses `{TARGET_PLATFORM}` when
/// [ExtensionBuildTarget.targetPlatforms] is empty and [targetPlatform] is `null`.
Directory resolveExtensionOutputDir({
  required BuildMode buildMode,
  required Directory buildOutputDir,
  required FileSystem fileSystem,
  required Directory projectDir,
  required ExtensionBuildTarget target,
  String? targetPlatform,
}) {
  final String? resolvedTargetPlatform = targetPlatform ?? target.targetPlatforms.firstOrNull;
  for (final RegExpMatch match in _placeholderRegex.allMatches(target.outputDir)) {
    final String? placeholder = match[0];
    if (!_supportedOutputDirPlaceholders.contains(placeholder)) {
      throwToolExit(
        'Unsupported placeholder "$placeholder" in outputDir "${target.outputDir}" for build target "${target.name}".',
      );
    }
    if (placeholder == BuiltInPlaceholders.targetPlatform && resolvedTargetPlatform == null) {
      throwToolExit(
        'Placeholder "${BuiltInPlaceholders.targetPlatform}" in outputDir "${target.outputDir}" '
        'requires targetPlatform to be set on build target "${target.name}".',
      );
    }
  }
  String outputPath = target.outputDir
      .replaceAll(BuiltInPlaceholders.outputDir, buildOutputDir.path)
      .replaceAll(BuiltInPlaceholders.projectDir, projectDir.path)
      .replaceAll(BuiltInPlaceholders.buildMode, buildMode.cliName);
  if (resolvedTargetPlatform != null) {
    outputPath = outputPath.replaceAll(BuiltInPlaceholders.targetPlatform, resolvedTargetPlatform);
  }
  if (fileSystem.path.isRelative(outputPath)) {
    outputPath = fileSystem.path.join(projectDir.path, outputPath);
  }
  return fileSystem.directory(fileSystem.path.normalize(outputPath));
}

/// Engine artifacts whose cached path does not depend on the target platform,
/// so they can be resolved for out-of-tree target platforms.
const _targetPlatformIndependentArtifacts = <ExtensionArtifact>{
  BuiltInArtifacts.flutterPatchedSdkPath,
  BuiltInArtifacts.icuData,
};

/// Resolves all engine and host artifacts declared on [target] using
/// [artifacts] and [buildMode].
///
/// Throws a [ToolExit] if any requested artifact name is invalid or unsupported,
/// or if a target-platform-specific artifact is requested on an out-of-tree
/// or unspecified target platform.
// TODO(bkonyi): Download required artifacts on demand if not already cached.
Map<String, String> resolveExtensionBuildTargetArtifacts({
  required Artifacts artifacts,
  required BuildMode buildMode,
  required ExtensionBuildTarget target,
  String? targetPlatform,
}) {
  final String? resolvedPlatformName = targetPlatform ?? target.targetPlatforms.firstOrNull;
  final TargetPlatform? resolvedPlatform = _tryResolveTargetPlatform(resolvedPlatformName);
  final resolvedArtifacts = <String, String>{};
  for (final ExtensionArtifact artifact in target.artifacts) {
    final Artifact resolvedArtifact = _resolveArtifact(artifact);
    if (resolvedPlatform == null && !_targetPlatformIndependentArtifacts.contains(artifact)) {
      final reason = resolvedPlatformName != null
          ? 'targets out-of-tree platform "$resolvedPlatformName"'
          : 'does not specify a targetPlatform';
      throwToolExit(
        'Artifact "${artifact.name}" requires a built-in target platform, '
        'but build target "${target.name}" $reason.',
      );
    }
    resolvedArtifacts[artifact.name] = artifacts.getArtifactPath(
      resolvedArtifact,
      platform: resolvedPlatform,
      mode: buildMode,
    );
  }
  for (final ExtensionHostArtifact artifact in target.hostArtifacts) {
    final HostArtifact hostArtifact = _resolveHostArtifact(artifact);
    resolvedArtifacts[artifact.name] = artifacts.getHostArtifact(hostArtifact).path;
  }
  return resolvedArtifacts;
}

/// Resolves [ExtensionPlugin]s for [target] in [project] when
/// [ExtensionBuildTarget.pluginPlatformKey] is configured.
///
/// Returns an empty list if [ExtensionBuildTarget.pluginPlatformKey] is unset
/// or [project] has no `pubspec.yaml`. When [releaseMode] is `true`,
/// dev-only plugin dependencies are excluded.
Future<List<ExtensionPlugin>> resolveExtensionBuildTargetPlugins({
  required Logger logger,
  required FlutterProject project,
  required bool releaseMode,
  required ExtensionBuildTarget target,
}) async {
  final String? pluginPlatformKey = target.pluginPlatformKey;
  if (pluginPlatformKey == null || !project.pubspecFile.existsSync()) {
    return const <ExtensionPlugin>[];
  }
  final List<Plugin> foundPlugins = await findPlugins(
    project,
    extraPlatformKeys: <String>[pluginPlatformKey],
    logger: logger,
    throwOnError: false,
  );
  return resolveExtensionPluginsForPlatform(
    foundPlugins,
    pluginPlatformKey,
    fileSystem: project.directory.fileSystem,
    includeDevDependencies: !releaseMode,
    logger: logger,
  );
}

/// Resolves all engine and host artifact inputs declared on [target] using
/// [artifacts] and [buildMode].
///
/// Throws a [ToolExit] if any requested artifact name or explicit artifact
/// target platform is invalid or unsupported, if a target-platform-specific
/// artifact resolves to a `null` target platform, or if the same artifact
/// resolves to different paths across multiple target platforms or build modes.
// TODO(bkonyi): Download required artifacts on demand if not already cached.
Map<String, String> resolveExtensionAssembleTargetArtifacts({
  required Artifacts artifacts,
  required BuildMode buildMode,
  required ExtensionAssembleTarget target,
  String? targetPlatform,
}) {
  final String resolvedPlatformName = targetPlatform ?? target.targetPlatform;
  final TargetPlatform? defaultTargetPlatform = _tryResolveTargetPlatform(resolvedPlatformName);
  final resolvedArtifacts = <String, String>{};
  for (final ExtensionSource input in target.inputs) {
    switch (input) {
      case ExtensionPatternSource():
        continue;
      case ExtensionArtifactSource(
        :final ExtensionArtifact artifact,
        :final String? platform,
        :final BuildMode? mode,
      ):
        final Artifact resolvedArtifact = _resolveArtifact(artifact);
        final TargetPlatform? resolvedPlatform = _resolveArtifactTargetPlatform(
          artifact: artifact,
          defaultTargetPlatform: defaultTargetPlatform,
          sourcePlatform: platform,
          targetPlatformName: resolvedPlatformName,
        );
        final String path = artifacts.getArtifactPath(
          resolvedArtifact,
          platform: resolvedPlatform,
          mode: mode ?? buildMode,
        );
        final String? existingPath = resolvedArtifacts[artifact.name];
        if (existingPath != null && existingPath != path) {
          throwToolExit(
            'Assemble target "${target.name}" requested artifact "${artifact.name}" '
            'for multiple target platforms or build modes.',
          );
        }
        resolvedArtifacts[artifact.name] = path;
      case ExtensionHostArtifactSource(:final ExtensionHostArtifact artifact):
        final HostArtifact hostArtifact = _resolveHostArtifact(artifact);
        resolvedArtifacts[artifact.name] = artifacts.getHostArtifact(hostArtifact).path;
    }
  }
  return resolvedArtifacts;
}

TargetPlatform? _resolveArtifactTargetPlatform({
  required ExtensionArtifact artifact,
  required TargetPlatform? defaultTargetPlatform,
  required String? sourcePlatform,
  required String targetPlatformName,
}) {
  final TargetPlatform? resolvedPlatform;
  if (sourcePlatform != null) {
    resolvedPlatform = _tryResolveTargetPlatform(sourcePlatform);
    if (resolvedPlatform == null) {
      throwToolExit(
        'Unsupported target platform "$sourcePlatform" for artifact "${artifact.name}".',
      );
    }
  } else {
    resolvedPlatform = defaultTargetPlatform;
  }
  if (resolvedPlatform == null && !_targetPlatformIndependentArtifacts.contains(artifact)) {
    throwToolExit(
      'Artifact "${artifact.name}" requires a built-in target platform; specify a built-in '
      '"platform" on the artifact source when targeting out-of-tree platform '
      '"$targetPlatformName".',
    );
  }
  return resolvedPlatform;
}

TargetPlatform? _tryResolveTargetPlatform(String? platformName) {
  if (platformName == null || platformName.isEmpty) {
    return null;
  }
  try {
    return TargetPlatform.fromName(platformName);
  } on Exception {
    // Out-of-tree extension target platforms don't map to a built-in
    // TargetPlatform, so target-independent artifacts resolve with
    // platform: null. Target-specific engine artifacts such as genSnapshot
    // require an explicit built-in platform on the artifact source until
    // extensions can provide their own artifacts.
    // TODO(bkonyi): Support custom extension-provided artifact resolution for
    // out-of-tree target platforms via ExtensionArtifactManager.
    return null;
  }
}

Source _toHostSource(
  ExtensionSource source, {
  required TargetPlatform? defaultTargetPlatform,
  required String targetPlatformName,
  BuildMode? defaultBuildMode,
}) => switch (source) {
  ExtensionPatternSource(:final String value, :final bool optional) => Source.pattern(
    value,
    optional: optional,
  ),
  ExtensionArtifactSource(
    :final ExtensionArtifact artifact,
    :final String? platform,
    :final BuildMode? mode,
  ) =>
    Source.artifact(
      _resolveArtifact(artifact),
      platform: _resolveArtifactTargetPlatform(
        artifact: artifact,
        defaultTargetPlatform: defaultTargetPlatform,
        sourcePlatform: platform,
        targetPlatformName: targetPlatformName,
      ),
      mode: mode ?? defaultBuildMode,
    ),
  ExtensionHostArtifactSource(:final ExtensionHostArtifact artifact) => Source.hostArtifact(
    _resolveHostArtifact(artifact),
  ),
};

Artifact _resolveArtifact(ExtensionArtifact artifact) => switch (artifact.name) {
  'flutterPatchedSdkPath' => Artifact.flutterPatchedSdkPath,
  'genSnapshot' => Artifact.genSnapshot,
  'icuData' => Artifact.icuData,
  'linuxDesktopPath' => Artifact.linuxDesktopPath,
  'linuxHeaders' => Artifact.linuxHeaders,
  final String name => throwToolExit('Unsupported artifact "$name" requested by a tool extension.'),
};

HostArtifact _resolveHostArtifact(ExtensionHostArtifact artifact) => switch (artifact.name) {
  'impellerc' => HostArtifact.impellerc,
  'libtessellator' => HostArtifact.libtessellator,
  final String name => throwToolExit(
    'Unsupported host artifact "$name" requested by a tool extension.',
  ),
};
