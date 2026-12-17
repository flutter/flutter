// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:collection';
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
import '../../experimental/extension_artifact_manager.dart';
import '../../experimental/extension_build_manager.dart';
import '../../plugins.dart';
import '../build_system.dart';
import '../depfile.dart';
import '../exceptions.dart';

/// The build define key used to hash an extension's owned `flutter config`
/// values into [Environment.defines] so configuration changes invalidate
/// cached `flutter assemble` outputs.
const kExtensionConfigDefines = 'ExtensionConfigDefines';

/// Reserved built-in and host-managed [Environment.defines] keys excluded from
/// [ExtensionAssembleContext.extraDefines].
///
/// Includes keys already surfaced as dedicated typed fields on
/// [ExtensionAssembleContext] (such as [kBuildMode], [kDartDefines], and
/// [kExtensionConfigDefines]) as well as host-internal or unsupported built-in
/// defines ([kDeferredComponents], [kFileSystemRoots], [kFileSystemScheme],
/// [kFrontendServerStarterPath], and [kUseLocalCanvasKitFlag]), so
/// `extraDefines` only forwards remaining custom `-dKey=Value` defines.
const _standardAssembleDefineKeys = <String>{
  kBuildMode,
  kBuildName,
  kBuildNumber,
  kCodeSizeDirectory,
  kDartDefines,
  kDartObfuscation,
  kDeferredComponents,
  kExtensionBuildTarget,
  kExtensionConfigDefines,
  kExtensionNativeAssetsConfigs,
  kExtensionPluginPlatformKey,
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

/// Builds an [ExtensionBuildContext] from [buildInfo] for `flutter build` and
/// `flutter run` (`ExtensionBackedDevice.startApp`).
///
/// When [includeFlavor] is `false`, [BuildInfo.flavor] and any [kAppFlavor]
/// entry in [BuildInfo.dartDefines] are omitted.
ExtensionBuildContext createExtensionBuildContext({
  required BuildInfo buildInfo,
  required FileSystem fileSystem,
  required Uri flutterRoot,
  required bool includeFlavor,
  required String mainPath,
  required Directory outputDir,
  required Directory projectDir,
  required Map<String, String> resolvedArtifacts,
  String? defaultBuildName,
  String? defaultBuildNumber,
  List<ExtensionPlugin> plugins = const <ExtensionPlugin>[],
  String? targetDeviceId,
  String? targetPlatform,
}) {
  final Map<String, String> dartDefines = parseExtensionDartDefines(buildInfo.dartDefines);
  if (!includeFlavor) {
    dartDefines.remove(kAppFlavor);
  }
  return ExtensionBuildContext(
    buildMode: buildInfo.mode,
    buildName: buildInfo.buildName ?? defaultBuildName,
    buildNumber: buildInfo.buildNumber ?? defaultBuildNumber,
    codeSizeDirectory: resolveOptionalDirectoryUri(
      buildInfo.codeSizeDirectory,
      baseDir: projectDir,
      fileSystem: fileSystem,
    ),
    dartDefines: dartDefines,
    dartObfuscation: buildInfo.dartObfuscation,
    extraFrontEndOptions: buildInfo.extraFrontEndOptions,
    extraGenSnapshotOptions: buildInfo.extraGenSnapshotOptions,
    flavor: includeFlavor ? buildInfo.flavor : null,
    flutterRoot: flutterRoot,
    mainPath: mainPath,
    outputDir: outputDir.uri,
    plugins: plugins,
    projectRoot: projectDir.uri,
    resolvedArtifacts: resolvedArtifacts,
    splitDebugInfo: resolveOptionalDirectoryUri(
      buildInfo.splitDebugInfoPath,
      baseDir: projectDir,
      fileSystem: fileSystem,
    ),
    targetDeviceId: targetDeviceId,
    targetPlatform: targetPlatform,
    trackWidgetCreation: buildInfo.mode != BuildMode.release && buildInfo.trackWidgetCreation,
    treeShakeIcons: buildInfo.treeShakeIcons,
  );
}

/// Encodes per-extension configurations deterministically (sorted by extension
/// name and configuration key) into a JSON string suitable for
/// [Environment.defines].
String encodeExtensionConfigDefines(Map<String, Map<String, Object?>> extensionConfigurations) {
  return json.encode(
    SplayTreeMap<String, Object?>.of(<String, Object?>{
      for (final MapEntry(:String key, :Map<String, Object?> value)
          in extensionConfigurations.entries)
        key: SplayTreeMap<String, Object?>.of(value),
    }),
  );
}

/// Decodes [extensionName]'s configuration map from a per-extension
/// [kExtensionConfigDefines] JSON string.
Map<String, Object?> decodeExtensionConfigDefines(
  String? encoded, {
  required String extensionName,
}) {
  if (encoded == null || encoded.isEmpty) {
    return const <String, Object?>{};
  }
  if (json.decode(encoded) case final Map<String, Object?> map) {
    if (map[extensionName] case final Map<String, Object?> extensionMap) {
      return extensionMap;
    }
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
    trackWidgetCreation: buildMode != BuildMode.release && defines[kTrackWidgetCreation] != 'false',
    treeShakeIcons: buildMode != BuildMode.debug && defines[kIconTreeShakerFlag] == 'true',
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
  final TargetPlatform? builtIn = tryResolveTargetPlatform(raw);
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
    this._extensionArtifacts = const <String, ResolvedExtensionArtifact>{},
  });

  /// The extension-defined assemble target.
  final ExtensionAssembleTarget assembleTarget;

  final ExtensionBuildManager _buildManager;
  final DependencyResolverCallback _dependencyResolver;
  final Map<String, ResolvedExtensionArtifact> _extensionArtifacts;

  @override
  String get name => assembleTarget.name;

  @override
  late final List<Target> dependencies = assembleTarget.dependencies
      .map(_dependencyResolver)
      .toList();

  late final TargetPlatform? _defaultTargetPlatform = tryResolveTargetPlatform(
    assembleTarget.targetPlatform,
  );

  /// Static input sources for this target.
  ///
  /// [resolveInputs] resolves the concrete input files at build time by
  /// supplying [BuildMode] and any `defines[kTargetPlatform]` override from the
  /// build [Environment] to mode- and platform-dependent artifacts.
  @override
  late final List<Source> inputs = assembleTarget.inputs
      .map(
        (ExtensionSource s) => _toHostSource(
          s,
          defaultTargetPlatform: _defaultTargetPlatform,
          extensionArtifacts: _extensionArtifacts,
          targetPlatformName: assembleTarget.targetPlatform,
        ),
      )
      .toList();

  /// Static output sources for this target.
  ///
  /// [resolveOutputs] resolves the concrete output files at build time by
  /// supplying [BuildMode] and any `defines[kTargetPlatform]` override from the
  /// build [Environment] to mode- and platform-dependent artifacts.
  @override
  late final List<Source> outputs = assembleTarget.outputs
      .map(
        (ExtensionSource s) => _toHostSource(
          s,
          defaultTargetPlatform: _defaultTargetPlatform,
          extensionArtifacts: _extensionArtifacts,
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
    final TargetPlatform? defaultTargetPlatform = tryResolveTargetPlatform(targetPlatformName);
    final List<Source> resolvedSources = sources
        .map(
          (ExtensionSource s) => _toHostSource(
            s,
            defaultBuildMode: mode,
            defaultTargetPlatform: defaultTargetPlatform,
            extensionArtifacts: _extensionArtifacts,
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
      :Directory flutterRootDir,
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
      extensionArtifacts: _extensionArtifacts,
      target: assembleTarget,
      targetPlatform: targetPlatform,
    );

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
          configuration: decodeExtensionConfigDefines(
            defines[kExtensionConfigDefines],
            extensionName: _buildManager.extensionNameForAssembleTarget(assembleTarget.name),
          ),
          dartDefines: parsed.dartDefines,
          dartObfuscation: parsed.dartObfuscation,
          extraDefines: <String, String>{
            for (final MapEntry(:String key, :String value) in defines.entries)
              if (!_standardAssembleDefineKeys.contains(key)) key: value,
          },
          extraFrontEndOptions: parsed.extraFrontEndOptions,
          extraGenSnapshotOptions: parsed.extraGenSnapshotOptions,
          flavor: parsed.flavor,
          flutterRoot: flutterRootDir.uri,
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
/// [targetPlatform] is `null`.
Directory resolveExtensionOutputDir({
  required BuildMode buildMode,
  required Directory buildOutputDir,
  required FileSystem fileSystem,
  required Directory projectDir,
  required ExtensionBuildTarget target,
  required String? targetPlatform,
}) {
  for (final RegExpMatch match in _placeholderRegex.allMatches(target.outputDir)) {
    final String? placeholder = match[0];
    if (!_supportedOutputDirPlaceholders.contains(placeholder)) {
      throwToolExit(
        'Unsupported placeholder "$placeholder" in outputDir "${target.outputDir}" for build target "${target.name}".',
      );
    }
    if (placeholder == BuiltInPlaceholders.targetPlatform && targetPlatform == null) {
      throwToolExit(
        'Placeholder "${BuiltInPlaceholders.targetPlatform}" in outputDir "${target.outputDir}" '
        'requires targetPlatforms to be set on build target "${target.name}".',
      );
    }
  }
  String outputPath = target.outputDir
      .replaceAll(BuiltInPlaceholders.outputDir, buildOutputDir.path)
      .replaceAll(BuiltInPlaceholders.projectDir, projectDir.path)
      .replaceAll(BuiltInPlaceholders.buildMode, buildMode.cliName);
  if (targetPlatform != null) {
    outputPath = outputPath.replaceAll(BuiltInPlaceholders.targetPlatform, targetPlatform);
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

/// Returns the non-built-in artifact names declared on [target] (excluding
/// built-in engine and host artifacts, which always resolve from [Artifacts]).
Set<String> customArtifactNamesForBuildTarget(ExtensionBuildTarget target) => <String>{
  for (final ExtensionArtifact artifact in target.artifacts)
    if (!isBuiltInArtifactName(artifact.name)) artifact.name,
  for (final ExtensionHostArtifact artifact in target.hostArtifacts)
    if (!isBuiltInArtifactName(artifact.name)) artifact.name,
};

/// Returns the non-built-in artifact names and optional target platform
/// requested by [target]'s inputs (`null` when [targetPlatform] is empty).
///
/// Throws a [ToolExit] if a custom [ExtensionArtifactSource] specifies a
/// `platform` override.
({Set<String> artifactNames, Set<String>? targetPlatforms}) customArtifactRequestsForAssembleTarget(
  ExtensionAssembleTarget target, {
  required String targetPlatform,
}) {
  final artifactNames = <String>{};
  for (final ExtensionSource source in target.inputs) {
    if (source
        case ExtensionArtifactSource(:final ExtensionArtifact artifact, :final String? platform)
        when !isBuiltInArtifactName(artifact.name)) {
      _rejectCustomArtifactPlatform(artifact.name, platform);
      artifactNames.add(artifact.name);
    } else if (source case ExtensionHostArtifactSource(:final ExtensionHostArtifact artifact)
        when !isBuiltInArtifactName(artifact.name)) {
      artifactNames.add(artifact.name);
    }
  }
  return (
    artifactNames: artifactNames,
    targetPlatforms: targetPlatform.isEmpty ? null : <String>{targetPlatform},
  );
}

void _rejectCustomArtifactPlatform(String name, String? platform) {
  if (platform != null) {
    throwToolExit(
      'Custom artifact "$name" does not support a "platform" override; '
      'use distinct artifact names per target platform.',
    );
  }
}

ResolvedExtensionArtifact _requireCustomArtifact(
  String name,
  Map<String, ResolvedExtensionArtifact> extensionArtifacts, {
  String kind = 'artifact',
  String? platform,
}) {
  _rejectCustomArtifactPlatform(name, platform);
  if (extensionArtifacts[name] case final ResolvedExtensionArtifact custom) {
    return custom;
  }
  throwToolExit(
    'Requested $kind "$name" is not a built-in $kind and was not provided by the '
    "extension's ArtifactService for this host and target platform.",
  );
}

/// Resolves all engine, host, and custom extension artifacts declared on
/// [target] using [artifacts], [buildMode], and optional [extensionArtifacts].
///
/// Built-in engine and host artifacts always take precedence over
/// [extensionArtifacts], and undeclared entries in [extensionArtifacts] are not
/// included. Throws a [ToolExit] if any requested artifact name is neither a
/// supported built-in artifact nor present in [extensionArtifacts], or if a
/// target-platform-specific built-in artifact is requested on an out-of-tree
/// or unspecified target platform.
Map<String, String> resolveExtensionBuildTargetArtifacts({
  required Artifacts artifacts,
  required BuildMode buildMode,
  required ExtensionBuildTarget target,
  required String? targetPlatform,
  Map<String, ResolvedExtensionArtifact> extensionArtifacts =
      const <String, ResolvedExtensionArtifact>{},
}) {
  final TargetPlatform? resolvedPlatform = tryResolveTargetPlatform(targetPlatform);
  final resolvedArtifacts = <String, String>{};
  for (final ExtensionArtifact artifact in target.artifacts) {
    if (_builtInArtifacts[artifact.name] case final Artifact builtIn) {
      if (resolvedPlatform == null && !_targetPlatformIndependentArtifacts.contains(artifact)) {
        final reason = targetPlatform != null
            ? 'targets out-of-tree platform "$targetPlatform"'
            : 'does not specify a targetPlatform';
        throwToolExit(
          'Artifact "${artifact.name}" requires a built-in target platform, '
          'but build target "${target.name}" $reason.',
        );
      }
      resolvedArtifacts[artifact.name] = artifacts.getArtifactPath(
        builtIn,
        platform: resolvedPlatform,
        mode: buildMode,
      );
    } else {
      resolvedArtifacts[artifact.name] = _requireCustomArtifact(
        artifact.name,
        extensionArtifacts,
      ).path;
    }
  }
  for (final ExtensionHostArtifact artifact in target.hostArtifacts) {
    if (_builtInHostArtifacts[artifact.name] case final HostArtifact builtIn) {
      resolvedArtifacts[artifact.name] = artifacts.getHostArtifact(builtIn).path;
    } else {
      resolvedArtifacts[artifact.name] = _requireCustomArtifact(
        artifact.name,
        extensionArtifacts,
        kind: 'host artifact',
      ).path;
    }
  }
  return resolvedArtifacts;
}

/// Resolves all engine, host, and custom extension artifact inputs declared on
/// [target] using [artifacts], [buildMode], and optional [extensionArtifacts].
///
/// Built-in engine and host artifacts always take precedence over
/// [extensionArtifacts]. Throws a [ToolExit] if any requested artifact name or
/// explicit built-in artifact target platform is invalid or unsupported, if a
/// target-platform-specific built-in artifact resolves to a `null` target
/// platform, or if the same artifact resolves to different paths across
/// multiple target platforms or build modes.
Map<String, String> resolveExtensionAssembleTargetArtifacts({
  required Artifacts artifacts,
  required BuildMode buildMode,
  required ExtensionAssembleTarget target,
  required String targetPlatform,
  Map<String, ResolvedExtensionArtifact> extensionArtifacts =
      const <String, ResolvedExtensionArtifact>{},
}) {
  final TargetPlatform? defaultTargetPlatform = tryResolveTargetPlatform(targetPlatform);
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
        final String path;
        if (_builtInArtifacts[artifact.name] case final Artifact builtIn) {
          final TargetPlatform? resolvedPlatform = _resolveArtifactTargetPlatform(
            artifact: artifact,
            defaultTargetPlatform: defaultTargetPlatform,
            sourcePlatform: platform,
            targetPlatformName: targetPlatform,
          );
          path = artifacts.getArtifactPath(
            builtIn,
            platform: resolvedPlatform,
            mode: mode ?? buildMode,
          );
        } else {
          path = _requireCustomArtifact(artifact.name, extensionArtifacts, platform: platform).path;
        }
        final String? existingPath = resolvedArtifacts[artifact.name];
        if (existingPath != null && existingPath != path) {
          throwToolExit(
            'Assemble target "${target.name}" requested artifact "${artifact.name}" '
            'for multiple target platforms or build modes.',
          );
        }
        resolvedArtifacts[artifact.name] = path;
      case ExtensionHostArtifactSource(:final ExtensionHostArtifact artifact):
        if (_builtInHostArtifacts[artifact.name] case final HostArtifact hostArtifact) {
          resolvedArtifacts[artifact.name] = artifacts.getHostArtifact(hostArtifact).path;
        } else {
          resolvedArtifacts[artifact.name] = _requireCustomArtifact(
            artifact.name,
            extensionArtifacts,
            kind: 'host artifact',
          ).path;
        }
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
    resolvedPlatform = tryResolveTargetPlatform(sourcePlatform);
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

/// Resolves [platformName] to a built-in [TargetPlatform], or returns `null`
/// if it is `null`, empty, or does not match a built-in platform.
TargetPlatform? tryResolveTargetPlatform(String? platformName) {
  if (platformName == null || platformName.isEmpty) {
    return null;
  }
  try {
    return TargetPlatform.fromName(platformName);
  } on Exception {
    // Out-of-tree extension target platforms don't map to a built-in
    // TargetPlatform, so target-independent built-in artifacts resolve with
    // platform: null while custom artifacts resolve via ExtensionArtifactManager.
    return null;
  }
}

Source _toHostSource(
  ExtensionSource source, {
  required TargetPlatform? defaultTargetPlatform,
  required Map<String, ResolvedExtensionArtifact> extensionArtifacts,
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
    switch (_builtInArtifacts[artifact.name]) {
      final Artifact builtIn => Source.artifact(
        builtIn,
        platform: _resolveArtifactTargetPlatform(
          artifact: artifact,
          defaultTargetPlatform: defaultTargetPlatform,
          sourcePlatform: platform,
          targetPlatformName: targetPlatformName,
        ),
        mode: mode ?? defaultBuildMode,
      ),
      null => _ExtensionArtifactInputSource(
        _requireCustomArtifact(artifact.name, extensionArtifacts, platform: platform),
      ),
    },
  ExtensionHostArtifactSource(:final ExtensionHostArtifact artifact) =>
    switch (_builtInHostArtifacts[artifact.name]) {
      final HostArtifact builtIn => Source.hostArtifact(builtIn),
      null => _ExtensionArtifactInputSource(
        _requireCustomArtifact(artifact.name, extensionArtifacts, kind: 'host artifact'),
      ),
    },
};

final class _ExtensionArtifactInputSource implements Source {
  const _ExtensionArtifactInputSource(this._artifact);

  final ResolvedExtensionArtifact _artifact;

  @override
  bool get implicit => false;

  @override
  void accept(SourceVisitor visitor) {
    if (_artifact.stampFile case final File stampFile) {
      visitor.sources.add(stampFile);
      return;
    }
    final FileSystem fs = visitor.environment.fileSystem;
    if (fs.isDirectorySync(_artifact.path)) {
      visitor.sources.addAll(<File>[
        for (final FileSystemEntity entity
            in fs.directory(_artifact.path).listSync(recursive: true))
          if (entity is File) entity,
      ]);
      return;
    }
    visitor.sources.add(fs.file(_artifact.path));
  }
}

/// Returns whether [name] matches a built-in engine or host artifact that
/// always resolves from [Artifacts].
bool isBuiltInArtifactName(String name) =>
    _builtInArtifacts.containsKey(name) || _builtInHostArtifacts.containsKey(name);

const _builtInArtifacts = <String, Artifact>{
  'flutterPatchedSdkPath': Artifact.flutterPatchedSdkPath,
  'genSnapshot': Artifact.genSnapshot,
  'icuData': Artifact.icuData,
  'linuxDesktopPath': Artifact.linuxDesktopPath,
  'linuxHeaders': Artifact.linuxHeaders,
};

const _builtInHostArtifacts = <String, HostArtifact>{
  'impellerc': HostArtifact.impellerc,
  'libtessellator': HostArtifact.libtessellator,
};
