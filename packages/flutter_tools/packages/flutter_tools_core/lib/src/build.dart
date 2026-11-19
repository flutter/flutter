// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'build_system/depfile.dart';
library;

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'build_system/constants.dart';
import 'build_system/source.dart';
import 'json_utils.dart';
import 'options.dart';

export 'build_system/constants.dart';
export 'build_system/depfile.dart';
export 'build_system/source.dart';

const _listEquality = ListEquality<Object?>();
const _setEquality = SetEquality<Object?>();

final _upperRegex = RegExp(r'[A-Z]');

/// Convert `fooBar` to `foo_bar`.
String _snakeCase(String str) {
  return str.replaceAllMapped(
    _upperRegex,
    (Match m) => '${m.start == 0 ? '' : '_'}${m[0]!.toLowerCase()}',
  );
}

/// Converts `fooBar` to `FooBar`.
String _sentenceCase(String str) =>
    str.isEmpty ? str : '${str[0].toUpperCase()}${str.substring(1)}';

/// A summary of the compilation strategy used for Dart.
enum BuildMode {
  /// Built in JIT mode with no optimizations, enabled asserts, and a VM service.
  debug,

  /// Built in AOT mode with some optimizations and a VM service.
  profile,

  /// Built in AOT mode with all optimizations and no VM service.
  release,

  /// Built in JIT mode with all optimizations and no VM service.
  jitRelease;

  factory BuildMode.fromCliName(String value) => values.singleWhere(
    (BuildMode element) => element.cliName == value,
    orElse: () => throw ArgumentError('$value is not a supported build mode'),
  );

  static const releaseModes = <BuildMode>{release, jitRelease};
  static const jitModes = <BuildMode>{debug, jitRelease};

  /// Whether this mode is considered release.
  ///
  /// Useful for determining whether we should enable/disable asserts or
  /// other development features.
  bool get isRelease => releaseModes.contains(this);

  /// Whether this mode is using the JIT runtime.
  bool get isJit => jitModes.contains(this);

  /// Whether this mode is using the precompiled runtime.
  bool get isPrecompiled => !isJit;

  /// [name] formatted in snake case.
  ///
  /// (e.g. debug, profile, release, jit_release)
  String get cliName => _snakeCase(name);

  /// [cliName] formatted in sentence case.
  ///
  /// (e.g. Debug, Profile, Release, Jit_release)
  String get uppercaseName => _sentenceCase(cliName);

  /// [cliName] with `_` replaced with a space.
  ///
  /// (e.g. debug, profile, release, jit release)
  String get friendlyName => cliName.replaceAll('_', ' ');

  /// [friendlyName] formatted in sentence case.
  ///
  /// (e.g. Debug, Profile, Release, Jit release)
  String get uppercaseFriendlyName => _sentenceCase(friendlyName);

  @override
  String toString() => cliName;
}

/// Shader compilation targets supported by the Flutter tool's `impellerc`
/// shader compiler.
enum ExtensionShaderTarget {
  /// Skia Shading Language (SkSL) runtime stage bundle.
  sksl,

  /// OpenGL ES 2.0 Impeller shader target.
  gles,

  /// OpenGL ES 3.0 Impeller shader target.
  gles3,

  /// Vulkan Impeller shader target.
  vulkan,

  /// Apple Metal Impeller shader target.
  metal,
}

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
    this.splitDebugInfo,
    this.targetDeviceId,
    this.targetPlatform,
  });

  /// Deserializes an [ExtensionBuildContext] from a JSON-serializable map.
  factory ExtensionBuildContext.fromJson(Map<String, Object?> json) => ExtensionBuildContext(
    buildMode: _parseBuildMode(json, buildModeKey),
    flutterRoot: _parseDirectoryUri(json, flutterRootKey),
    mainPath: json.requiredField<String>(mainPathKey),
    outputDir: _parseDirectoryUri(json, outputDirKey),
    projectRoot: _parseDirectoryUri(json, projectRootKey),
    resolvedArtifacts: _parseRequiredStringMap(json, resolvedArtifactsKey),
    trackWidgetCreation: json.requiredField<bool>(trackWidgetCreationKey),
    treeShakeIcons: json.requiredField<bool>(treeShakeIconsKey),
    buildFlags: _parseOptionalBoolMap(json, buildFlagsKey),
    buildName: json.nullableField<String>(buildNameKey),
    buildNumber: json.nullableField<String>(buildNumberKey),
    buildOptions: _parseOptionalStringMap(json, buildOptionsKey),
    codeSizeDirectory: _parseOptionalDirectoryUri(json, codeSizeDirectoryKey),
    configuration: _parseOptionalConfigurationMap(json, configurationKey),
    dartDefines: _parseOptionalStringMap(json, dartDefinesKey),
    dartObfuscation: json.requiredField<bool>(dartObfuscationKey),
    extraFrontEndOptions: json.stringIterable(extraFrontEndOptionsKey).toList(),
    extraGenSnapshotOptions: json.stringIterable(extraGenSnapshotOptionsKey).toList(),
    flavor: json.nullableField<String>(flavorKey),
    splitDebugInfo: _parseOptionalDirectoryUri(json, splitDebugInfoKey),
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
      'buildFlags: $buildFlags, buildOptions: $buildOptions)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildContext &&
            other.buildMode == buildMode &&
            other.flutterRoot == flutterRoot &&
            other.mainPath == mainPath &&
            other.outputDir == outputDir &&
            other.projectRoot == projectRoot &&
            _mapEquals(other.resolvedArtifacts, resolvedArtifacts) &&
            other.trackWidgetCreation == trackWidgetCreation &&
            other.treeShakeIcons == treeShakeIcons &&
            _mapEquals(other.buildFlags, buildFlags) &&
            other.buildName == buildName &&
            other.buildNumber == buildNumber &&
            _mapEquals(other.buildOptions, buildOptions) &&
            other.codeSizeDirectory == codeSizeDirectory &&
            _mapEquals(other.configuration, configuration) &&
            _mapEquals(other.dartDefines, dartDefines) &&
            other.dartObfuscation == dartObfuscation &&
            _listEquals(other.extraFrontEndOptions, extraFrontEndOptions) &&
            _listEquals(other.extraGenSnapshotOptions, extraGenSnapshotOptions) &&
            other.flavor == flavor &&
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
    _mapHash(resolvedArtifacts),
    trackWidgetCreation,
    treeShakeIcons,
    _mapHash(buildFlags),
    buildName,
    buildNumber,
    _mapHash(buildOptions),
    codeSizeDirectory,
    _mapHash(configuration),
    _mapHash(dartDefines),
    dartObfuscation,
    Object.hashAll(extraFrontEndOptions),
    Object.hashAll(extraGenSnapshotOptions),
    flavor,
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
    buildDir: _parseDirectoryUri(json, buildDirKey),
    buildMode: _parseBuildMode(json, ExtensionBuildContext.buildModeKey),
    flutterRoot: _parseDirectoryUri(json, ExtensionBuildContext.flutterRootKey),
    mainPath: json.requiredField<String>(ExtensionBuildContext.mainPathKey),
    outputDir: _parseDirectoryUri(json, ExtensionBuildContext.outputDirKey),
    projectRoot: _parseDirectoryUri(json, ExtensionBuildContext.projectRootKey),
    resolvedArtifacts: _parseRequiredStringMap(json, ExtensionBuildContext.resolvedArtifactsKey),
    trackWidgetCreation: json.requiredField<bool>(ExtensionBuildContext.trackWidgetCreationKey),
    treeShakeIcons: json.requiredField<bool>(ExtensionBuildContext.treeShakeIconsKey),
    buildName: json.nullableField<String>(ExtensionBuildContext.buildNameKey),
    buildNumber: json.nullableField<String>(ExtensionBuildContext.buildNumberKey),
    codeSizeDirectory: _parseOptionalDirectoryUri(json, ExtensionBuildContext.codeSizeDirectoryKey),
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
    splitDebugInfo: _parseOptionalDirectoryUri(json, ExtensionBuildContext.splitDebugInfoKey),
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
            _mapEquals(other.resolvedArtifacts, resolvedArtifacts) &&
            other.trackWidgetCreation == trackWidgetCreation &&
            other.treeShakeIcons == treeShakeIcons &&
            other.buildName == buildName &&
            other.buildNumber == buildNumber &&
            other.codeSizeDirectory == codeSizeDirectory &&
            _mapEquals(other.configuration, configuration) &&
            _mapEquals(other.dartDefines, dartDefines) &&
            other.dartObfuscation == dartObfuscation &&
            _mapEquals(other.extraDefines, extraDefines) &&
            _listEquals(other.extraFrontEndOptions, extraFrontEndOptions) &&
            _listEquals(other.extraGenSnapshotOptions, extraGenSnapshotOptions) &&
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
    _mapHash(resolvedArtifacts),
    trackWidgetCreation,
    treeShakeIcons,
    buildName,
    buildNumber,
    codeSizeDirectory,
    _mapHash(configuration),
    _mapHash(dartDefines),
    dartObfuscation,
    _mapHash(extraDefines),
    Object.hashAll(extraFrontEndOptions),
    Object.hashAll(extraGenSnapshotOptions),
    flavor,
    splitDebugInfo,
    targetPlatform,
  ]);
}

/// Representation of a custom `flutter build` subcommand target provided by a tool extension.
@immutable
class ExtensionBuildTarget {
  ExtensionBuildTarget({
    required this.description,
    required this.name,
    required this.outputDir,
    this.artifacts = const <ExtensionArtifact>{},
    this.flags = const <ExtensionFlag>[],
    this.hostArtifacts = const <ExtensionHostArtifact>{},
    this.options = const <ExtensionOption>[],
    this.shaderTargets,
    this.supportedBuildModes = const <BuildMode>{.debug, .profile, .release},
    this.supportsFlavors = false,
    this.supportsSizeAnalysis = false,
    this.targetOs,
    this.targetPlatforms = const <String>{},
  }) : assert(isValidName(name), 'Invalid build target name "$name". $_invalidNameMessage'),
       assert(supportedBuildModes.isNotEmpty, 'supportedBuildModes must not be empty.'),
       assert(targetOs == null || targetOs != ''),
       assert(
         targetPlatforms.every((String platform) => platform.isNotEmpty),
         'targetPlatforms must not contain empty platform names.',
       );

  /// Deserializes an [ExtensionBuildTarget] from a JSON-serializable map.
  factory ExtensionBuildTarget.fromJson(Map<String, Object?> json) {
    final String name = json.requiredField<String>(nameKey);
    if (!isValidName(name)) {
      throw FormatException('Invalid "$nameKey" field: "$name". $_invalidNameMessage');
    }
    final String? targetOs = json.nullableField<String>(targetOsKey);
    if (targetOs != null && targetOs.isEmpty) {
      throw const FormatException(
        'Invalid "$targetOsKey" in ExtensionBuildTarget: must not be empty.',
      );
    }
    final Set<BuildMode> supportedBuildModes;
    if (json[supportedBuildModesKey] == null) {
      supportedBuildModes = const <BuildMode>{.debug, .profile, .release};
    } else {
      final modes = <BuildMode>{};
      for (final String rawMode in json.stringIterable(supportedBuildModesKey)) {
        try {
          modes.add(BuildMode.fromCliName(rawMode));
        } on ArgumentError {
          throw FormatException(
            'Invalid "$supportedBuildModesKey" element in ExtensionBuildTarget: "$rawMode".',
          );
        }
      }
      if (modes.isEmpty) {
        throw const FormatException(
          'Invalid "$supportedBuildModesKey" in ExtensionBuildTarget: must not be empty.',
        );
      }
      supportedBuildModes = Set<BuildMode>.unmodifiable(modes);
    }
    Set<ExtensionShaderTarget>? shaderTargets;
    if (json[shaderTargetsKey] != null) {
      final targets = <ExtensionShaderTarget>{};
      for (final String rawTarget in json.stringIterable(shaderTargetsKey)) {
        try {
          targets.add(ExtensionShaderTarget.values.byName(rawTarget));
        } on ArgumentError {
          throw FormatException(
            'Invalid "$shaderTargetsKey" element in ExtensionBuildTarget: "$rawTarget".',
          );
        }
      }
      shaderTargets = Set<ExtensionShaderTarget>.unmodifiable(targets);
    }
    return ExtensionBuildTarget(
      description: json.requiredField<String>(descriptionKey),
      name: name,
      outputDir: json.requiredField<String>(outputDirKey),
      artifacts: <ExtensionArtifact>{
        for (final String artifactName in json.stringIterable(artifactsKey))
          ExtensionArtifact(artifactName),
      },
      flags: ExtensionFlag.listFromJson(json[flagsKey]),
      hostArtifacts: <ExtensionHostArtifact>{
        for (final String artifactName in json.stringIterable(hostArtifactsKey))
          ExtensionHostArtifact(artifactName),
      },
      options: ExtensionOption.listFromJson(json[optionsKey]),
      shaderTargets: shaderTargets,
      supportedBuildModes: supportedBuildModes,
      supportsFlavors: json.optionalField<bool>(supportsFlavorsKey, defaultValue: false),
      supportsSizeAnalysis: json.optionalField<bool>(supportsSizeAnalysisKey, defaultValue: false),
      targetOs: targetOs,
      targetPlatforms: json.stringSet(targetPlatformsKey, rejectEmpty: true),
    );
  }

  static final _validNamePattern = RegExp(r'^[a-z][a-z0-9_-]*$');
  static const String _invalidNameMessage =
      'Build target names must start with a lowercase ASCII letter and contain '
      'only lowercase ASCII letters, digits, underscores, and hyphens.';

  /// Returns whether [name] is a valid build target name.
  ///
  /// A valid target name must start with a lowercase ASCII letter (`a-z`) and
  /// may contain only lowercase ASCII letters, digits (`0-9`), underscores
  /// (`_`), and hyphens (`-`).
  static bool isValidName(String name) => _validNamePattern.hasMatch(name);

  /// Map key for [artifacts].
  static const String artifactsKey = 'artifacts';

  /// Map key for [description].
  static const String descriptionKey = 'description';

  /// Map key for [flags].
  static const String flagsKey = 'flags';

  /// Map key for [hostArtifacts].
  static const String hostArtifactsKey = 'hostArtifacts';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Map key for [options].
  static const String optionsKey = 'options';

  /// Map key for [outputDir].
  static const String outputDirKey = 'outputDir';

  /// Map key for [shaderTargets].
  static const String shaderTargetsKey = 'shaderTargets';

  /// Map key for [supportedBuildModes].
  static const String supportedBuildModesKey = 'supportedBuildModes';

  /// Map key for [supportsFlavors].
  static const String supportsFlavorsKey = 'supportsFlavors';

  /// Map key for [supportsSizeAnalysis].
  static const String supportsSizeAnalysisKey = 'supportsSizeAnalysis';

  /// Map key for [targetOs].
  static const String targetOsKey = 'targetOs';

  /// Map key for [targetPlatforms].
  static const String targetPlatformsKey = 'targetPlatforms';

  /// Deserializes a list of [ExtensionBuildTarget] objects from RPC response data.
  static List<ExtensionBuildTarget> listFromJson(Object? rpcResult) {
    if (rpcResult case final List<Object?> list) {
      return <ExtensionBuildTarget>[
        for (final item in list)
          if (item case final Map<String, Object?> map) ExtensionBuildTarget.fromJson(map),
      ];
    }
    return const <ExtensionBuildTarget>[];
  }

  /// Description of what this target builds.
  final String description;

  /// The name of this build target (e.g. `'custom-apk'`).
  ///
  /// Must match [isValidName].
  final String name;

  /// The set of shader compilation targets used when bundling shaders for this target,
  /// or `null` to use default platform shader compilation behavior.
  final Set<ExtensionShaderTarget>? shaderTargets;

  /// The target operating system name (e.g. `'linux'`, `'android'`, `'fuchsia'`)
  /// passed as `--target-os` to the Dart front-end compiler, or `null` if unspecified.
  final String? targetOs;

  /// The set of target platform identifiers supported by this build target,
  /// preserving insertion order.
  ///
  /// * When empty (`const <String>{}`), no `--target-platform` CLI option is
  ///   registered and [ExtensionBuildContext.targetPlatform] is `null`.
  /// * When containing a single platform, `targetPlatforms.single` is passed
  ///   automatically as [ExtensionBuildContext.targetPlatform] without adding a
  ///   redundant `--target-platform` CLI option.
  /// * When containing multiple platforms, `flutter build <name>` registers a
  ///   `--target-platform` CLI option defaulting to `targetPlatforms.first`.
  final Set<String> targetPlatforms;

  /// Engine artifacts required by this build target, resolved for the active
  /// target platform and [BuildMode].
  final Set<ExtensionArtifact> artifacts;

  /// Custom boolean CLI flags exposed on `flutter build <name>`.
  final List<ExtensionFlag> flags;

  /// Custom string CLI options exposed on `flutter build <name>`.
  final List<ExtensionOption> options;

  /// Compilation modes supported by this target on `flutter build <name>`.
  final Set<BuildMode> supportedBuildModes;

  /// Whether this target supports `--flavor` on `flutter build <name>`.
  final bool supportsFlavors;

  /// Whether this target supports `--analyze-size` and `--code-size-directory`
  /// on `flutter build <name>`.
  final bool supportsSizeAnalysis;

  /// Host-side build tool or library artifacts required by this build target.
  final Set<ExtensionHostArtifact> hostArtifacts;

  /// The directory pattern used by `flutter build` to determine this target's
  /// output directory, for example
  /// `'${BuiltInPlaceholders.outputDir}/custom/${BuiltInPlaceholders.targetPlatform}/${BuiltInPlaceholders.buildMode}'`.
  ///
  /// Supports [BuiltInPlaceholders.outputDir] (the project's configured build
  /// output root from `flutter config --build-dir`, defaulting to
  /// `<project>/build`), [BuiltInPlaceholders.projectDir],
  /// [BuiltInPlaceholders.buildMode], and [BuiltInPlaceholders.targetPlatform]
  /// (when [targetPlatforms] is non-empty).
  final String outputDir;

  /// Serializes the build target to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    artifactsKey: artifacts.map((ExtensionArtifact a) => a.name).toList(),
    descriptionKey: description,
    if (flags.isNotEmpty) flagsKey: flags.map((ExtensionFlag f) => f.toMap()).toList(),
    hostArtifactsKey: hostArtifacts.map((ExtensionHostArtifact a) => a.name).toList(),
    nameKey: name,
    if (options.isNotEmpty) optionsKey: options.map((ExtensionOption o) => o.toMap()).toList(),
    outputDirKey: outputDir,
    if (shaderTargets != null)
      shaderTargetsKey: shaderTargets!.map((ExtensionShaderTarget t) => t.name).toList(),
    supportedBuildModesKey: supportedBuildModes.map((BuildMode m) => m.cliName).toList(),
    if (supportsFlavors) supportsFlavorsKey: supportsFlavors,
    if (supportsSizeAnalysis) supportsSizeAnalysisKey: supportsSizeAnalysis,
    targetOsKey: ?targetOs,
    if (targetPlatforms.isNotEmpty) targetPlatformsKey: targetPlatforms.toList(),
  };

  @override
  String toString() =>
      'ExtensionBuildTarget(name: $name, targetPlatforms: $targetPlatforms, '
      'targetOs: $targetOs, shaderTargets: $shaderTargets, '
      'description: $description, artifacts: $artifacts, '
      'hostArtifacts: $hostArtifacts, flags: $flags, options: $options, '
      'supportedBuildModes: $supportedBuildModes, supportsFlavors: $supportsFlavors, '
      'supportsSizeAnalysis: $supportsSizeAnalysis, outputDir: $outputDir)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildTarget &&
            other.description == description &&
            other.name == name &&
            _setEquality.equals(other.shaderTargets, shaderTargets) &&
            other.targetOs == targetOs &&
            _setEquality.equals(other.targetPlatforms, targetPlatforms) &&
            other.outputDir == outputDir &&
            _setEquality.equals(other.artifacts, artifacts) &&
            _listEquality.equals(other.flags, flags) &&
            _listEquality.equals(other.options, options) &&
            _setEquality.equals(other.supportedBuildModes, supportedBuildModes) &&
            other.supportsFlavors == supportsFlavors &&
            other.supportsSizeAnalysis == supportsSizeAnalysis &&
            _setEquality.equals(other.hostArtifacts, hostArtifacts));
  }

  @override
  int get hashCode => Object.hash(
    description,
    name,
    shaderTargets == null ? null : Object.hashAllUnordered(shaderTargets!),
    targetOs,
    Object.hashAllUnordered(targetPlatforms),
    outputDir,
    Object.hashAllUnordered(artifacts),
    Object.hashAll(flags),
    Object.hashAll(options),
    Object.hashAllUnordered(supportedBuildModes),
    supportsFlavors,
    supportsSizeAnalysis,
    Object.hashAllUnordered(hostArtifacts),
  );
}

/// Representation of a custom `flutter assemble` target provided by a tool extension.
@immutable
class ExtensionAssembleTarget {
  ExtensionAssembleTarget({
    required this.description,
    required this.name,
    required this.targetPlatform,
    this.dependencies = const <String>[],
    this.depfiles = const <String>[],
    this.inputs = const <ExtensionSource>[],
    this.outputs = const <ExtensionSource>[],
  }) : assert(depfiles.every(isValidDepfileName), _invalidDepfileNameMessage);

  /// Deserializes an [ExtensionAssembleTarget] from a JSON-serializable map.
  factory ExtensionAssembleTarget.fromJson(Map<String, Object?> json) {
    final List<String> depfiles = json.stringIterable(depfilesKey).toList();
    for (final depfileName in depfiles) {
      if (!isValidDepfileName(depfileName)) {
        throw FormatException(
          'Invalid "$depfilesKey" element "$depfileName": $_invalidDepfileNameMessage',
        );
      }
    }
    return ExtensionAssembleTarget(
      description: json.requiredField<String>(descriptionKey),
      name: json.requiredField<String>(nameKey),
      targetPlatform: json.requiredField<String>(targetPlatformKey),
      dependencies: json.stringIterable(dependenciesKey).toList(),
      depfiles: depfiles,
      inputs: _parseSources(json, inputsKey),
      outputs: _parseSources(json, outputsKey),
    );
  }

  static const String _invalidDepfileNameMessage =
      'Depfile names must be non-empty single file names without path separators.';

  /// Returns whether [name] is a valid depfile file name within the build directory.
  ///
  /// A valid depfile name must be non-empty, must not be `'.'` or `'..'`, and
  /// must not contain `/` or `\` path separators.
  static bool isValidDepfileName(String name) => _isValidFileName(name);

  static List<ExtensionSource> _parseSources(Map<String, Object?> json, String key) {
    final List<Object?> rawSources = json.optionalField<List<Object?>>(
      key,
      defaultValue: const <Object?>[],
    );
    return <ExtensionSource>[
      for (final Object? item in rawSources)
        if (item case final Map<String, Object?> map)
          ExtensionSource.fromJson(map)
        else
          throw FormatException(
            'Invalid "$key" element: expected Map<String, Object?>, got ${item.runtimeType}.',
          ),
    ];
  }

  /// Map key for [dependencies].
  static const String dependenciesKey = 'dependencies';

  /// Map key for [depfiles].
  static const String depfilesKey = 'depfiles';

  /// Map key for [description].
  static const String descriptionKey = 'description';

  /// Map key for [inputs].
  static const String inputsKey = 'inputs';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Map key for [outputs].
  static const String outputsKey = 'outputs';

  /// Map key for [targetPlatform].
  static const String targetPlatformKey = 'targetPlatform';

  /// Deserializes a list of [ExtensionAssembleTarget] objects from RPC response data.
  static List<ExtensionAssembleTarget> listFromJson(Object? rpcResult) {
    if (rpcResult case final List<Object?> list) {
      return <ExtensionAssembleTarget>[
        for (final item in list)
          if (item case final Map<String, Object?> map) ExtensionAssembleTarget.fromJson(map),
      ];
    }
    return const <ExtensionAssembleTarget>[];
  }

  /// Description of what this target builds.
  final String description;

  /// The name of this assemble target (e.g. `'custom-linux-assemble-only-debug'`).
  final String name;

  /// The target platform identifier (e.g. `'linux-x64'`, `'custom-embedder-arm64'`).
  ///
  /// This is an open [String] rather than an enum so that extensions for custom
  /// embedders can declare platform identifiers that are not built into Flutter.
  /// Used as the default artifact platform when it matches a built-in Flutter target platform.
  final String targetPlatform;

  /// The names of other targets that this target depends on.
  final List<String> dependencies;

  /// Names of `.d` dependency files written by this target into the build directory.
  ///
  /// Extensions that declare [depfiles] can use [Depfile.format] to write `.d`
  /// files into their build directory and [Depfile.parse] to read them back.
  ///
  /// Each entry must match [isValidDepfileName]. Relative paths inside each
  /// depfile are resolved against the project root directory and rewritten in
  /// place with normalized paths by the host after a successful build. If a
  /// declared depfile is missing or invalid after a successful build, the host
  /// logs an error and disables incremental build caching for this target
  /// without failing the build.
  final List<String> depfiles;

  /// Input file patterns and artifacts.
  final List<ExtensionSource> inputs;

  /// Output file patterns produced by this target (for example,
  /// `ExtensionSource.pattern('${BuiltInPlaceholders.outputDir}/app.bundle')`).
  final List<ExtensionSource> outputs;

  /// Serializes the assemble target to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    descriptionKey: description,
    nameKey: name,
    targetPlatformKey: targetPlatform,
    dependenciesKey: dependencies,
    if (depfiles.isNotEmpty) depfilesKey: depfiles,
    inputsKey: inputs.map((ExtensionSource s) => s.toMap()).toList(),
    outputsKey: outputs.map((ExtensionSource s) => s.toMap()).toList(),
  };

  @override
  String toString() =>
      'ExtensionAssembleTarget(name: $name, targetPlatform: $targetPlatform, '
      'description: $description, dependencies: $dependencies, '
      'depfiles: $depfiles, inputs: $inputs, outputs: $outputs)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionAssembleTarget &&
            other.description == description &&
            other.name == name &&
            other.targetPlatform == targetPlatform &&
            _listEquality.equals(other.dependencies, dependencies) &&
            _listEquality.equals(other.depfiles, depfiles) &&
            _listEquality.equals(other.inputs, inputs) &&
            _listEquality.equals(other.outputs, outputs));
  }

  @override
  int get hashCode => Object.hash(
    description,
    name,
    targetPlatform,
    Object.hashAll(dependencies),
    Object.hashAll(depfiles),
    Object.hashAll(inputs),
    Object.hashAll(outputs),
  );
}

/// Representation of a build result returned by a tool extension on success.
@immutable
class ExtensionBuildResult {
  const ExtensionBuildResult({
    this.aotSnapshotFileName = 'libapp.so',
    this.bundleDirectoryUri,
    this.executableUri,
  }) : assert(aotSnapshotFileName != '');

  /// Deserializes an [ExtensionBuildResult] from a JSON-serializable map.
  ///
  /// Throws a [FormatException] if [aotSnapshotFileNameKey] is invalid, if
  /// [bundleDirectoryUriKey] is present and not a valid directory `file:` URI,
  /// or if [executableUriKey] is present and not a valid artifact `file:` URI.
  factory ExtensionBuildResult.fromJson(Map<String, Object?> json) {
    final String aotSnapshotFileName = json.optionalField<String>(
      aotSnapshotFileNameKey,
      defaultValue: 'libapp.so',
    );
    if (!_isValidFileName(aotSnapshotFileName)) {
      throw const FormatException(
        'Invalid "$aotSnapshotFileNameKey" in ExtensionBuildResult: '
        'must be a non-empty file name without path separators.',
      );
    }
    return ExtensionBuildResult(
      aotSnapshotFileName: aotSnapshotFileName,
      bundleDirectoryUri: _parseOptionalDirectoryUri(json, bundleDirectoryUriKey),
      executableUri: _parseExecutableUri(json),
    );
  }

  static Uri? _parseExecutableUri(Map<String, Object?> json) {
    final String? raw = json.nullableField<String>(executableUriKey);
    if (raw == null) {
      return null;
    }
    final Uri? uri = Uri.tryParse(raw);
    if (uri != null && uri.isValidArtifactUri) {
      return uri;
    }
    throw const FormatException(
      'Invalid "$executableUriKey" in ExtensionBuildResult: must be an absolute file:// URI.',
    );
  }

  /// Map key for [aotSnapshotFileName].
  static const String aotSnapshotFileNameKey = 'aotSnapshotFileName';

  /// Map key for [bundleDirectoryUri].
  static const String bundleDirectoryUriKey = 'bundleDirectoryUri';

  /// Map key for [executableUri].
  static const String executableUriKey = 'executableUri';

  /// File name of the compiled AOT snapshot inside [bundleDirectoryUri] used
  /// during `--analyze-size` inspection.
  final String aotSnapshotFileName;

  /// Optional trailing-slash-terminated `file:` directory URI to the unpacked
  /// output bundle directory inspected during `--analyze-size`.
  final Uri? bundleDirectoryUri;

  /// Optional absolute `file:` URI to the built application executable or bundle.
  final Uri? executableUri;

  /// Serializes the build result to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    aotSnapshotFileNameKey: aotSnapshotFileName,
    bundleDirectoryUriKey: ?bundleDirectoryUri?.toString(),
    executableUriKey: ?executableUri?.toString(),
  };

  @override
  String toString() =>
      'ExtensionBuildResult(aotSnapshotFileName: $aotSnapshotFileName, '
      'bundleDirectoryUri: $bundleDirectoryUri, executableUri: $executableUri)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildResult &&
            other.aotSnapshotFileName == aotSnapshotFileName &&
            other.bundleDirectoryUri == bundleDirectoryUri &&
            other.executableUri == executableUri);
  }

  @override
  int get hashCode => Object.hash(aotSnapshotFileName, bundleDirectoryUri, executableUri);
}

bool _isValidFileName(String name) =>
    name.isNotEmpty && name != '.' && name != '..' && !name.contains('/') && !name.contains(r'\');

BuildMode _parseBuildMode(Map<String, Object?> json, String key) {
  try {
    return BuildMode.fromCliName(json.requiredField<String>(key));
  } on ArgumentError {
    throw FormatException('Missing or invalid "$key" parameter.');
  }
}

Uri _parseDirectoryUri(Map<String, Object?> json, String key) {
  final String raw = json.requiredField<String>(key);
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasAbsolutePath || (uri.hasScheme && !uri.isScheme('file'))) {
    throw FormatException('Missing or invalid "$key" parameter.');
  }
  return uri.path.endsWith('/') ? uri : uri.replace(path: '${uri.path}/');
}

Uri? _parseOptionalDirectoryUri(Map<String, Object?> json, String key) {
  final String? raw = json.nullableField<String>(key);
  if (raw == null) {
    return null;
  }
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null || !uri.isValidDirectoryUri) {
    throw FormatException(
      'Invalid "$key": expected trailing-slash-terminated absolute file: URI, got "$raw".',
    );
  }
  return uri;
}

Map<String, String> _parseRequiredStringMap(Map<String, Object?> json, String key) {
  final Map<String, Object?> raw = json.requiredField<Map<String, Object?>>(key);
  return _parseStringMap(raw, key);
}

Map<String, String> _parseOptionalStringMap(Map<String, Object?> json, String key) {
  final Map<String, Object?>? raw = json.nullableField<Map<String, Object?>>(key);
  if (raw == null) {
    return const <String, String>{};
  }
  return _parseStringMap(raw, key);
}

Map<String, String> _parseStringMap(Map<String, Object?> raw, String key) {
  final result = <String, String>{};
  for (final MapEntry(key: String entryKey, :Object? value) in raw.entries) {
    if (value is! String) {
      throw FormatException(
        'Invalid "$key" parameter: Invalid "$entryKey": expected String, got ${value.runtimeType}.',
      );
    }
    result[entryKey] = value;
  }
  return result;
}

Map<String, Object?> _parseOptionalConfigurationMap(Map<String, Object?> json, String key) {
  final Map<String, Object?>? raw = json.nullableField<Map<String, Object?>>(key);
  if (raw == null) {
    return const <String, Object?>{};
  }
  final result = <String, Object?>{};
  for (final MapEntry(key: String entryKey, :Object? value) in raw.entries) {
    if (value is! bool && value is! String) {
      throw FormatException(
        'Invalid "$key" entry for "$entryKey": expected bool or String, got ${value.runtimeType}.',
      );
    }
    result[entryKey] = value;
  }
  return result;
}

Map<String, bool> _parseOptionalBoolMap(Map<String, Object?> json, String key) {
  final Map<String, Object?>? raw = json.nullableField<Map<String, Object?>>(key);
  if (raw == null) {
    return const <String, bool>{};
  }
  final result = <String, bool>{};
  for (final MapEntry(key: String entryKey, :Object? value) in raw.entries) {
    if (value is! bool) {
      throw FormatException(
        'Invalid "$key" entry for "$entryKey": expected bool, got ${value.runtimeType}.',
      );
    }
    result[entryKey] = value;
  }
  return result;
}

int _mapHash<K, V>(Map<K, V> map) => Object.hashAllUnordered(<int>[
  for (final MapEntry(:K key, :V value) in map.entries) Object.hash(key, value),
]);

bool _listEquals<T>(List<T> a, List<T> b) => _listEquality.equals(a, b);

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) =>
    const MapEquality<Object?, Object?>().equals(a, b);
