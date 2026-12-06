// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport '../options.dart';
library;

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../build.dart';
import '../json_utils.dart';

const _listEquality = ListEquality<Object?>();
const _mapEquality = MapEquality<Object?, Object?>();

/// Context passed to an extension target's `BuildTarget.build` method.
@immutable
class ExtensionBuildContext {
  const ExtensionBuildContext({
    required this.buildMode,
    required this.flutterRoot,
    required this.mainPath,
    required this.outputDir,
    required this.projectRoot,
    required this.resolvedArtifacts,
    required this.trackWidgetCreation,
    required this.treeShakeIcons,
    this.buildFlags = const <String, bool>{},
    this.buildName,
    this.buildNumber,
    this.buildOptions = const <String, String>{},
    this.codeSizeDirectory,
    this.configuration = const <String, Object?>{},
    this.dartDefines = const <String, String>{},
    this.dartObfuscation = false,
    this.extraFrontEndOptions = const <String>[],
    this.extraGenSnapshotOptions = const <String>[],
    this.flavor,
    this.plugins = const <ExtensionPlugin>[],
    this.splitDebugInfo,
    this.targetDeviceId,
    this.targetPlatform,
  });

  /// Deserializes an [ExtensionBuildContext] from a JSON-serializable map.
  factory ExtensionBuildContext.fromJson(Map<String, Object?> json) => ExtensionBuildContext(
    buildMode: _parseBuildMode(json, buildModeKey),
    flutterRoot: json.directoryUri(flutterRootKey),
    mainPath: json.requiredField<String>(mainPathKey),
    outputDir: json.directoryUri(outputDirKey),
    projectRoot: json.directoryUri(projectRootKey),
    resolvedArtifacts: json.stringMap(resolvedArtifactsKey),
    trackWidgetCreation: json.requiredField<bool>(trackWidgetCreationKey),
    treeShakeIcons: json.requiredField<bool>(treeShakeIconsKey),
    buildFlags: _parseOptionalBoolMap(json, buildFlagsKey),
    buildName: json.nullableField<String>(buildNameKey),
    buildNumber: json.nullableField<String>(buildNumberKey),
    buildOptions: _parseOptionalStringMap(json, buildOptionsKey),
    codeSizeDirectory: json.nullableDirectoryUri(codeSizeDirectoryKey),
    configuration: _parseOptionalConfigurationMap(json, configurationKey),
    dartDefines: _parseOptionalStringMap(json, dartDefinesKey),
    dartObfuscation: json.requiredField<bool>(dartObfuscationKey),
    extraFrontEndOptions: json.stringIterable(extraFrontEndOptionsKey).toList(),
    extraGenSnapshotOptions: json.stringIterable(extraGenSnapshotOptionsKey).toList(),
    flavor: json.nullableField<String>(flavorKey),
    plugins: ExtensionPlugin.listFromJson(json[pluginsKey] ?? const <Object?>[]),
    splitDebugInfo: json.nullableDirectoryUri(splitDebugInfoKey),
    targetDeviceId: json.nullableField<String>(targetDeviceIdKey),
    targetPlatform: json.nullableField<String>(targetPlatformKey),
  );

  /// Map key for [buildFlags].
  static const String buildFlagsKey = 'buildFlags';

  /// Map key for [buildMode].
  static const String buildModeKey = 'buildMode';

  /// Map key for [buildName].
  static const String buildNameKey = 'buildName';

  /// Map key for [buildNumber].
  static const String buildNumberKey = 'buildNumber';

  /// Map key for [buildOptions].
  static const String buildOptionsKey = 'buildOptions';

  /// Map key for [codeSizeDirectory].
  static const String codeSizeDirectoryKey = 'codeSizeDirectory';

  /// Map key for [configuration].
  static const String configurationKey = 'configuration';

  /// Map key for [dartDefines].
  static const String dartDefinesKey = 'dartDefines';

  /// Map key for [dartObfuscation].
  static const String dartObfuscationKey = 'dartObfuscation';

  /// Map key for [extraFrontEndOptions].
  static const String extraFrontEndOptionsKey = 'extraFrontEndOptions';

  /// Map key for [extraGenSnapshotOptions].
  static const String extraGenSnapshotOptionsKey = 'extraGenSnapshotOptions';

  /// Map key for [flavor].
  static const String flavorKey = 'flavor';

  /// Map key for [flutterRoot].
  static const String flutterRootKey = 'flutterRoot';

  /// Map key for [mainPath].
  static const String mainPathKey = 'mainPath';

  /// Map key for [outputDir].
  static const String outputDirKey = 'outputDir';

  /// Map key for [plugins].
  static const String pluginsKey = 'plugins';

  /// Map key for [projectRoot].
  static const String projectRootKey = 'projectRoot';

  /// Map key for [resolvedArtifacts].
  static const String resolvedArtifactsKey = 'resolvedArtifacts';

  /// Map key for [splitDebugInfo].
  static const String splitDebugInfoKey = 'splitDebugInfo';

  /// Map key for [targetDeviceId].
  static const String targetDeviceIdKey = 'targetDeviceId';

  /// Map key for [targetPlatform].
  static const String targetPlatformKey = 'targetPlatform';

  /// Map key for [trackWidgetCreation].
  static const String trackWidgetCreationKey = 'trackWidgetCreation';

  /// Map key for [treeShakeIcons].
  static const String treeShakeIconsKey = 'treeShakeIcons';

  /// Values of custom [ExtensionFlag]s registered by the build target.
  final Map<String, bool> buildFlags;

  /// The compilation mode for the build.
  final BuildMode buildMode;

  /// The user-visible build name (e.g. `'1.0.0'`), if specified.
  final String? buildName;

  /// The build number (e.g. `'42'`), if specified.
  final String? buildNumber;

  /// Values of custom [ExtensionOption]s registered by the build target,
  /// omitting options that were neither passed nor given a default.
  final Map<String, String> buildOptions;

  /// Directory `file:` URI where code size analysis files should be written, if requested.
  final Uri? codeSizeDirectory;

  /// Snapshot of the extension's owned `flutter config` settings (`bool` for
  /// feature flags and `String` for string options, omitting unset keys).
  final Map<String, Object?> configuration;

  /// Compile-time environment declarations passed via `--dart-define` and `--dart-define-from-file`.
  final Map<String, String> dartDefines;

  /// Whether Dart symbol obfuscation (`--obfuscate`) is enabled.
  final bool dartObfuscation;

  /// Additional options passed to the Dart front-end compiler (`--extra-front-end-options`).
  final List<String> extraFrontEndOptions;

  /// Additional options passed to `gen_snapshot` (`--extra-gen-snapshot-options`).
  final List<String> extraGenSnapshotOptions;

  /// The application flavor (`--flavor`), if specified.
  final String? flavor;

  /// The absolute directory URI (ending with `/`) to the Flutter SDK root directory.
  final Uri flutterRoot;

  /// The path to the main entrypoint file (typically `<project>/lib/main.dart`).
  final String mainPath;

  /// The absolute directory URI (ending with `/`) where final build outputs should be placed.
  final Uri outputDir;

  /// Resolved platform plugins for this target when [ExtensionBuildTarget.pluginPlatformKey] is set.
  final List<ExtensionPlugin> plugins;

  /// The absolute directory URI (ending with `/`) to the root directory of the Flutter project being built.
  final Uri projectRoot;

  /// A map of resolved engine artifact names to their absolute paths on the host.
  ///
  /// Keys correspond to [ExtensionArtifact.name] or [ExtensionHostArtifact.name] values.
  final Map<String, String> resolvedArtifacts;

  /// Directory `file:` URI where split debug symbols (`--split-debug-info`) should be written, if requested.
  final Uri? splitDebugInfo;

  /// The target device ID when building for a specific device (`-d`), if known.
  final String? targetDeviceId;

  /// The active target platform identifier for this build (e.g. `'linux-x64'`).
  final String? targetPlatform;

  /// Whether widget creation locations are tracked by the kernel transformer.
  final bool trackWidgetCreation;

  /// Whether icon font tree shaking (`--tree-shake-icons`) is enabled.
  final bool treeShakeIcons;

  /// Serializes this [ExtensionBuildContext] to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    if (buildFlags.isNotEmpty) buildFlagsKey: buildFlags,
    buildModeKey: buildMode.cliName,
    buildNameKey: ?buildName,
    buildNumberKey: ?buildNumber,
    if (buildOptions.isNotEmpty) buildOptionsKey: buildOptions,
    codeSizeDirectoryKey: ?codeSizeDirectory?.toString(),
    if (configuration.isNotEmpty) configurationKey: configuration,
    if (dartDefines.isNotEmpty) dartDefinesKey: dartDefines,
    dartObfuscationKey: dartObfuscation,
    if (extraFrontEndOptions.isNotEmpty) extraFrontEndOptionsKey: extraFrontEndOptions,
    if (extraGenSnapshotOptions.isNotEmpty) extraGenSnapshotOptionsKey: extraGenSnapshotOptions,
    flavorKey: ?flavor,
    flutterRootKey: flutterRoot.toString(),
    mainPathKey: mainPath,
    outputDirKey: outputDir.toString(),
    if (plugins.isNotEmpty)
      pluginsKey: <Map<String, Object?>>[for (final ExtensionPlugin p in plugins) p.toMap()],
    projectRootKey: projectRoot.toString(),
    resolvedArtifactsKey: resolvedArtifacts,
    splitDebugInfoKey: ?splitDebugInfo?.toString(),
    targetDeviceIdKey: ?targetDeviceId,
    targetPlatformKey: ?targetPlatform,
    trackWidgetCreationKey: trackWidgetCreation,
    treeShakeIconsKey: treeShakeIcons,
  };

  @override
  String toString() =>
      'ExtensionBuildContext(buildMode: $buildMode, flutterRoot: $flutterRoot, '
      'mainPath: $mainPath, outputDir: $outputDir, projectRoot: $projectRoot, '
      'resolvedArtifacts: $resolvedArtifacts, trackWidgetCreation: $trackWidgetCreation, '
      'treeShakeIcons: $treeShakeIcons, targetPlatform: $targetPlatform, '
      'flavor: $flavor, buildName: $buildName, buildNumber: $buildNumber, '
      'dartDefines: $dartDefines, dartObfuscation: $dartObfuscation, '
      'splitDebugInfo: $splitDebugInfo, codeSizeDirectory: $codeSizeDirectory, '
      'extraFrontEndOptions: $extraFrontEndOptions, '
      'extraGenSnapshotOptions: $extraGenSnapshotOptions, '
      'targetDeviceId: $targetDeviceId, configuration: $configuration, '
      'buildFlags: $buildFlags, buildOptions: $buildOptions, plugins: $plugins)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildContext &&
            other.buildMode == buildMode &&
            other.flutterRoot == flutterRoot &&
            other.mainPath == mainPath &&
            other.outputDir == outputDir &&
            other.projectRoot == projectRoot &&
            _mapEquality.equals(other.resolvedArtifacts, resolvedArtifacts) &&
            other.trackWidgetCreation == trackWidgetCreation &&
            other.treeShakeIcons == treeShakeIcons &&
            _mapEquality.equals(other.buildFlags, buildFlags) &&
            other.buildName == buildName &&
            other.buildNumber == buildNumber &&
            _mapEquality.equals(other.buildOptions, buildOptions) &&
            other.codeSizeDirectory == codeSizeDirectory &&
            _mapEquality.equals(other.configuration, configuration) &&
            _mapEquality.equals(other.dartDefines, dartDefines) &&
            other.dartObfuscation == dartObfuscation &&
            _listEquality.equals(other.extraFrontEndOptions, extraFrontEndOptions) &&
            _listEquality.equals(other.extraGenSnapshotOptions, extraGenSnapshotOptions) &&
            other.flavor == flavor &&
            _listEquality.equals(other.plugins, plugins) &&
            other.splitDebugInfo == splitDebugInfo &&
            other.targetDeviceId == targetDeviceId &&
            other.targetPlatform == targetPlatform);
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    buildMode,
    flutterRoot,
    mainPath,
    outputDir,
    projectRoot,
    _mapEquality.hash(resolvedArtifacts),
    trackWidgetCreation,
    treeShakeIcons,
    _mapEquality.hash(buildFlags),
    buildName,
    buildNumber,
    _mapEquality.hash(buildOptions),
    codeSizeDirectory,
    _mapEquality.hash(configuration),
    _mapEquality.hash(dartDefines),
    dartObfuscation,
    Object.hashAll(extraFrontEndOptions),
    Object.hashAll(extraGenSnapshotOptions),
    flavor,
    Object.hashAll(plugins),
    splitDebugInfo,
    targetDeviceId,
    targetPlatform,
  ]);
}

/// Context passed to an extension target's `AssembleTarget.build` method,
/// containing only the build inputs hashed into the `flutter assemble` environment.
@immutable
class ExtensionAssembleContext {
  const ExtensionAssembleContext({
    required this.buildDir,
    required this.buildMode,
    required this.flutterRoot,
    required this.mainPath,
    required this.outputDir,
    required this.projectRoot,
    required this.resolvedArtifacts,
    required this.trackWidgetCreation,
    required this.treeShakeIcons,
    this.buildName,
    this.buildNumber,
    this.codeSizeDirectory,
    this.configuration = const <String, Object?>{},
    this.dartDefines = const <String, String>{},
    this.dartObfuscation = false,
    this.extraDefines = const <String, String>{},
    this.extraFrontEndOptions = const <String>[],
    this.extraGenSnapshotOptions = const <String>[],
    this.flavor,
    this.splitDebugInfo,
    this.targetPlatform,
  });

  /// Deserializes an [ExtensionAssembleContext] from a JSON-serializable map.
  factory ExtensionAssembleContext.fromJson(Map<String, Object?> json) => ExtensionAssembleContext(
    buildDir: json.directoryUri(buildDirKey),
    buildMode: _parseBuildMode(json, ExtensionBuildContext.buildModeKey),
    flutterRoot: json.directoryUri(ExtensionBuildContext.flutterRootKey),
    mainPath: json.requiredField<String>(ExtensionBuildContext.mainPathKey),
    outputDir: json.directoryUri(ExtensionBuildContext.outputDirKey),
    projectRoot: json.directoryUri(ExtensionBuildContext.projectRootKey),
    resolvedArtifacts: json.stringMap(ExtensionBuildContext.resolvedArtifactsKey),
    trackWidgetCreation: json.requiredField<bool>(ExtensionBuildContext.trackWidgetCreationKey),
    treeShakeIcons: json.requiredField<bool>(ExtensionBuildContext.treeShakeIconsKey),
    buildName: json.nullableField<String>(ExtensionBuildContext.buildNameKey),
    buildNumber: json.nullableField<String>(ExtensionBuildContext.buildNumberKey),
    codeSizeDirectory: json.nullableDirectoryUri(ExtensionBuildContext.codeSizeDirectoryKey),
    configuration: _parseOptionalConfigurationMap(json, ExtensionBuildContext.configurationKey),
    dartDefines: _parseOptionalStringMap(json, ExtensionBuildContext.dartDefinesKey),
    dartObfuscation: json.requiredField<bool>(ExtensionBuildContext.dartObfuscationKey),
    extraDefines: _parseOptionalStringMap(json, extraDefinesKey),
    extraFrontEndOptions: json
        .stringIterable(ExtensionBuildContext.extraFrontEndOptionsKey)
        .toList(),
    extraGenSnapshotOptions: json
        .stringIterable(ExtensionBuildContext.extraGenSnapshotOptionsKey)
        .toList(),
    flavor: json.nullableField<String>(ExtensionBuildContext.flavorKey),
    splitDebugInfo: json.nullableDirectoryUri(ExtensionBuildContext.splitDebugInfoKey),
    targetPlatform: json.nullableField<String>(ExtensionBuildContext.targetPlatformKey),
  );

  /// Map key for [buildDir].
  static const String buildDirKey = 'buildDir';

  /// Map key for [extraDefines].
  static const String extraDefinesKey = 'extraDefines';

  /// The absolute directory URI (ending with `/`) for intermediate assemble artifacts.
  final Uri buildDir;

  /// The compilation mode for the build.
  final BuildMode buildMode;

  /// The user-visible build name (e.g. `'1.0.0'`), if specified.
  final String? buildName;

  /// The build number (e.g. `'42'`), if specified.
  final String? buildNumber;

  /// Directory `file:` URI where code size analysis files should be written, if requested.
  final Uri? codeSizeDirectory;

  /// Snapshot of the extension's owned `flutter config` settings hashed into assemble inputs.
  final Map<String, Object?> configuration;

  /// Compile-time environment declarations passed via `--dart-define` and `--dart-define-from-file`.
  final Map<String, String> dartDefines;

  /// Whether Dart symbol obfuscation (`--obfuscate`) is enabled.
  final bool dartObfuscation;

  /// Non-standard `-dKey=Value` defines passed to `flutter assemble`.
  final Map<String, String> extraDefines;

  /// Additional options passed to the Dart front-end compiler (`--extra-front-end-options`).
  final List<String> extraFrontEndOptions;

  /// Additional options passed to `gen_snapshot` (`--extra-gen-snapshot-options`).
  final List<String> extraGenSnapshotOptions;

  /// The application flavor (`--flavor`), if specified.
  final String? flavor;

  /// The absolute directory URI (ending with `/`) to the Flutter SDK root directory.
  final Uri flutterRoot;

  /// The path to the main entrypoint file (typically `<project>/lib/main.dart`).
  final String mainPath;

  /// The absolute directory URI (ending with `/`) where final build outputs should be placed.
  final Uri outputDir;

  /// The absolute directory URI (ending with `/`) to the root directory of the Flutter project being built.
  final Uri projectRoot;

  /// Resolved engine and host artifact names mapped to their absolute paths on the host.
  final Map<String, String> resolvedArtifacts;

  /// Directory `file:` URI where split debug symbols (`--split-debug-info`) should be written, if requested.
  final Uri? splitDebugInfo;

  /// The active target platform identifier for this assemble invocation (e.g. `'linux-x64'`).
  final String? targetPlatform;

  /// Whether widget creation locations are tracked by the kernel transformer.
  final bool trackWidgetCreation;

  /// Whether icon font tree shaking (`--tree-shake-icons`) is enabled.
  final bool treeShakeIcons;

  /// Serializes this [ExtensionAssembleContext] to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    buildDirKey: buildDir.toString(),
    ExtensionBuildContext.buildModeKey: buildMode.cliName,
    ExtensionBuildContext.buildNameKey: ?buildName,
    ExtensionBuildContext.buildNumberKey: ?buildNumber,
    ExtensionBuildContext.codeSizeDirectoryKey: ?codeSizeDirectory?.toString(),
    if (configuration.isNotEmpty) ExtensionBuildContext.configurationKey: configuration,
    if (dartDefines.isNotEmpty) ExtensionBuildContext.dartDefinesKey: dartDefines,
    ExtensionBuildContext.dartObfuscationKey: dartObfuscation,
    if (extraDefines.isNotEmpty) extraDefinesKey: extraDefines,
    if (extraFrontEndOptions.isNotEmpty)
      ExtensionBuildContext.extraFrontEndOptionsKey: extraFrontEndOptions,
    if (extraGenSnapshotOptions.isNotEmpty)
      ExtensionBuildContext.extraGenSnapshotOptionsKey: extraGenSnapshotOptions,
    ExtensionBuildContext.flavorKey: ?flavor,
    ExtensionBuildContext.flutterRootKey: flutterRoot.toString(),
    ExtensionBuildContext.mainPathKey: mainPath,
    ExtensionBuildContext.outputDirKey: outputDir.toString(),
    ExtensionBuildContext.projectRootKey: projectRoot.toString(),
    ExtensionBuildContext.resolvedArtifactsKey: resolvedArtifacts,
    ExtensionBuildContext.splitDebugInfoKey: ?splitDebugInfo?.toString(),
    ExtensionBuildContext.targetPlatformKey: ?targetPlatform,
    ExtensionBuildContext.trackWidgetCreationKey: trackWidgetCreation,
    ExtensionBuildContext.treeShakeIconsKey: treeShakeIcons,
  };

  @override
  String toString() =>
      'ExtensionAssembleContext(buildDir: $buildDir, buildMode: $buildMode, '
      'flutterRoot: $flutterRoot, mainPath: $mainPath, outputDir: $outputDir, '
      'projectRoot: $projectRoot, resolvedArtifacts: $resolvedArtifacts, '
      'trackWidgetCreation: $trackWidgetCreation, treeShakeIcons: $treeShakeIcons, '
      'targetPlatform: $targetPlatform, flavor: $flavor, buildName: $buildName, '
      'buildNumber: $buildNumber, dartDefines: $dartDefines, '
      'dartObfuscation: $dartObfuscation, splitDebugInfo: $splitDebugInfo, '
      'codeSizeDirectory: $codeSizeDirectory, '
      'extraFrontEndOptions: $extraFrontEndOptions, '
      'extraGenSnapshotOptions: $extraGenSnapshotOptions, '
      'configuration: $configuration, extraDefines: $extraDefines)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionAssembleContext &&
            other.buildDir == buildDir &&
            other.buildMode == buildMode &&
            other.flutterRoot == flutterRoot &&
            other.mainPath == mainPath &&
            other.outputDir == outputDir &&
            other.projectRoot == projectRoot &&
            _mapEquality.equals(other.resolvedArtifacts, resolvedArtifacts) &&
            other.trackWidgetCreation == trackWidgetCreation &&
            other.treeShakeIcons == treeShakeIcons &&
            other.buildName == buildName &&
            other.buildNumber == buildNumber &&
            other.codeSizeDirectory == codeSizeDirectory &&
            _mapEquality.equals(other.configuration, configuration) &&
            _mapEquality.equals(other.dartDefines, dartDefines) &&
            other.dartObfuscation == dartObfuscation &&
            _mapEquality.equals(other.extraDefines, extraDefines) &&
            _listEquality.equals(other.extraFrontEndOptions, extraFrontEndOptions) &&
            _listEquality.equals(other.extraGenSnapshotOptions, extraGenSnapshotOptions) &&
            other.flavor == flavor &&
            other.splitDebugInfo == splitDebugInfo &&
            other.targetPlatform == targetPlatform);
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    buildDir,
    buildMode,
    flutterRoot,
    mainPath,
    outputDir,
    projectRoot,
    _mapEquality.hash(resolvedArtifacts),
    trackWidgetCreation,
    treeShakeIcons,
    buildName,
    buildNumber,
    codeSizeDirectory,
    _mapEquality.hash(configuration),
    _mapEquality.hash(dartDefines),
    dartObfuscation,
    _mapEquality.hash(extraDefines),
    Object.hashAll(extraFrontEndOptions),
    Object.hashAll(extraGenSnapshotOptions),
    flavor,
    splitDebugInfo,
    targetPlatform,
  ]);
}

BuildMode _parseBuildMode(Map<String, Object?> json, String key) {
  try {
    return BuildMode.fromCliName(json.requiredField<String>(key));
  } on ArgumentError {
    throw FormatException('Missing or invalid "$key" parameter.');
  }
}

Map<String, String> _parseOptionalStringMap(Map<String, Object?> json, String key) =>
    json[key] == null ? const <String, String>{} : json.stringMap(key);

Map<String, Object?> _parseOptionalConfigurationMap(Map<String, Object?> json, String key) {
  final Map<String, Object?>? raw = json.nullableField<Map<String, Object?>>(key);
  if (raw == null) {
    return const <String, Object?>{};
  }
  return <String, Object?>{
    for (final MapEntry(key: String entryKey, :Object? value) in raw.entries)
      entryKey: switch (value) {
        final bool _ || final String _ => value,
        _ => throw FormatException(
          'Invalid "$key" entry for "$entryKey": expected bool or String, got ${value.runtimeType}.',
        ),
      },
  };
}

Map<String, bool> _parseOptionalBoolMap(Map<String, Object?> json, String key) {
  final Map<String, Object?>? raw = json.nullableField<Map<String, Object?>>(key);
  if (raw == null) {
    return const <String, bool>{};
  }
  return <String, bool>{
    for (final MapEntry(key: String entryKey, :Object? value) in raw.entries)
      entryKey: switch (value) {
        final bool v => v,
        _ => throw FormatException(
          'Invalid "$key" entry for "$entryKey": expected bool, got ${value.runtimeType}.',
        ),
      },
  };
}
