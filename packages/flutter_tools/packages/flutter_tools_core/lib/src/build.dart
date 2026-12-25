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

export 'build_system/build_context.dart';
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

/// Representation of a custom `flutter build` subcommand target provided by a tool extension.
@immutable
class ExtensionBuildTarget {
  ExtensionBuildTarget({
    required this.description,
    required this.name,
    required this.outputDir,
    this.artifacts = const <ExtensionArtifact>{},
    this.hostArtifacts = const <ExtensionHostArtifact>{},
    this.shaderTargets,
    this.targetOs,
    this.targetPlatform,
  }) : assert(isValidName(name), 'Invalid build target name "$name". $_invalidNameMessage'),
       assert(
         shaderTargets == null || shaderTargets.isNotEmpty,
         'shaderTargets must not be empty.',
       ),
       assert(targetOs == null || targetOs != ''),
       assert(targetPlatform == null || targetPlatform != '');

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
    final String? targetPlatform = json.nullableField<String>(targetPlatformKey);
    if (targetPlatform != null && targetPlatform.isEmpty) {
      throw const FormatException(
        'Invalid "$targetPlatformKey" in ExtensionBuildTarget: must not be empty.',
      );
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
      if (targets.isEmpty) {
        throw const FormatException(
          'Invalid "$shaderTargetsKey" in ExtensionBuildTarget: must not be empty.',
        );
      }
      shaderTargets = Set<ExtensionShaderTarget>.unmodifiable(targets);
    }
    return ExtensionBuildTarget(
      description: json.requiredField<String>(descriptionKey),
      name: name,
      outputDir: json.requiredField<String>(outputDirKey),
      shaderTargets: shaderTargets,
      targetOs: targetOs,
      targetPlatform: targetPlatform,
      artifacts: <ExtensionArtifact>{
        for (final String name in json.stringIterable(artifactsKey)) ExtensionArtifact(name),
      },
      hostArtifacts: <ExtensionHostArtifact>{
        for (final String name in json.stringIterable(hostArtifactsKey))
          ExtensionHostArtifact(name),
      },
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

  /// Map key for [hostArtifacts].
  static const String hostArtifactsKey = 'hostArtifacts';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Map key for [outputDir].
  static const String outputDirKey = 'outputDir';

  /// Map key for [shaderTargets].
  static const String shaderTargetsKey = 'shaderTargets';

  /// Map key for [targetOs].
  static const String targetOsKey = 'targetOs';

  /// Map key for [targetPlatform].
  static const String targetPlatformKey = 'targetPlatform';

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

  /// The non-empty set of shader compilation targets used when bundling shaders
  /// for this target, or `null` to derive defaults from [targetOs] (or from
  /// [targetPlatform] / the device target platform when [targetOs] is `null`).
  final Set<ExtensionShaderTarget>? shaderTargets;

  /// The target operating system name (e.g. `'linux'`, `'android'`, `'fuchsia'`),
  /// or `null` if unspecified.
  ///
  /// During `flutter assemble`, built-in Dart VM OS names are forwarded as
  /// `--target-os` to the Dart front-end compiler when passed via
  /// `-dExtensionTargetOs`; custom values are not forwarded.
  // TODO(bkonyi): Inject targetOs automatically via build.runAssemble instead of requiring -dExtensionTargetOs, https://github.com/flutter/flutter/issues/197914.
  final String? targetOs;

  /// The target platform identifier (e.g. `'linux-x64'`, `'custom-embedder-arm64'`),
  /// or `null` if this target is platform-agnostic.
  ///
  /// This is an open [String] rather than an enum so that extensions for custom
  /// embedders can declare platform identifiers that are not built into Flutter.
  /// Used to substitute [BuiltInPlaceholders.targetPlatform] in [outputDir], and as the
  /// default artifact platform when it matches a built-in Flutter target platform.
  ///
  /// When `null`, [outputDir] must not reference
  /// [BuiltInPlaceholders.targetPlatform], and only target-platform-independent
  /// engine artifacts ([BuiltInArtifacts.flutterPatchedSdkPath] and
  /// [BuiltInArtifacts.icuData]) can be resolved in [artifacts].
  // TODO(bkonyi): Replace with declared supported target platforms on BuildTarget and a selected target platform on ExtensionBuildContext, https://github.com/flutter/flutter/issues/194810.
  final String? targetPlatform;

  /// Engine artifacts required by this build target, resolved for [targetPlatform]
  /// and the active [BuildMode].
  final Set<ExtensionArtifact> artifacts;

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
  /// (when [targetPlatform] is non-null).
  final String outputDir;

  /// Serializes the build target to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    descriptionKey: description,
    nameKey: name,
    shaderTargetsKey: ?shaderTargets?.map((ExtensionShaderTarget t) => t.name).toList(),
    targetOsKey: ?targetOs,
    targetPlatformKey: ?targetPlatform,
    artifactsKey: artifacts.map((ExtensionArtifact a) => a.name).toList(),
    hostArtifactsKey: hostArtifacts.map((ExtensionHostArtifact a) => a.name).toList(),
    outputDirKey: outputDir,
  };

  @override
  String toString() =>
      'ExtensionBuildTarget(name: $name, targetPlatform: $targetPlatform, '
      'targetOs: $targetOs, shaderTargets: $shaderTargets, '
      'description: $description, artifacts: $artifacts, '
      'hostArtifacts: $hostArtifacts, outputDir: $outputDir)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildTarget &&
            other.description == description &&
            other.name == name &&
            _setEquality.equals(other.shaderTargets, shaderTargets) &&
            other.targetOs == targetOs &&
            other.targetPlatform == targetPlatform &&
            other.outputDir == outputDir &&
            _setEquality.equals(other.artifacts, artifacts) &&
            _setEquality.equals(other.hostArtifacts, hostArtifacts));
  }

  @override
  int get hashCode => Object.hash(
    description,
    name,
    shaderTargets == null ? null : Object.hashAllUnordered(shaderTargets!),
    targetOs,
    targetPlatform,
    outputDir,
    Object.hashAllUnordered(artifacts),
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
  static bool isValidDepfileName(String name) =>
      name.isNotEmpty && name != '.' && name != '..' && !name.contains('/') && !name.contains(r'\');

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
  /// files into their build directory. The host deletes any existing declared
  /// depfiles from the build directory before invoking the target.
  ///
  /// Each entry must match [isValidDepfileName]. Because all targets write
  /// depfiles directly into the shared build directory, depfile names must be
  /// unique across built-in Flutter tool targets and all active extensions.
  /// Prefix depfile names with the target platform or extension name (for
  /// example, `'linux_build.d'`) to avoid conflicts.
  ///
  /// Relative paths inside each depfile are resolved against the project root
  /// directory and rewritten in place with normalized paths by the host after
  /// a successful build. If a declared depfile is missing or invalid after a
  /// successful build, the host logs an error and disables incremental build
  /// caching for this target without failing the build.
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
  const ExtensionBuildResult({this.executableUri});

  /// Deserializes an [ExtensionBuildResult] from a JSON-serializable map.
  ///
  /// Throws a [FormatException] if [executableUriKey] is present and is not a
  /// valid non-root absolute `file:` URI.
  factory ExtensionBuildResult.fromJson(Map<String, Object?> json) =>
      ExtensionBuildResult(executableUri: json.nullableArtifactUri(executableUriKey));

  /// Map key for [executableUri].
  static const String executableUriKey = 'executableUri';

  /// Optional absolute `file:` URI to the built application executable or bundle.
  final Uri? executableUri;

  /// Serializes the build result to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{executableUriKey: ?executableUri?.toString()};

  @override
  String toString() => 'ExtensionBuildResult(executableUri: $executableUri)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionBuildResult && other.executableUri == executableUri);
  }

  @override
  int get hashCode => executableUri.hashCode;
}
