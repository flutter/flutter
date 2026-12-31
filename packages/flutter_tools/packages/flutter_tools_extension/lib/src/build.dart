// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';

import 'protocol_base/service.dart';

/// Abstract target for a custom `flutter build <subcommand>` target.
///
/// Extensions should extend this class to contribute top-level `flutter build`
/// subcommands via [BuildService.buildTargets].
@immutable
abstract base class BuildTarget {
  const BuildTarget({required this.description, required this.outputDir, this.targetPlatform})
    : assert(targetPlatform == null || targetPlatform != '');

  /// The user-readable name of the target (exposed as `flutter build <name>`).
  ///
  /// Must match [ExtensionBuildTarget.isValidName].
  String get name;

  /// Description of what this target builds.
  final String description;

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

  /// Engine artifacts required by this build target, resolved for [targetPlatform]
  /// and the active [BuildMode].
  ///
  /// Override [artifactsForMode] instead if the required artifact set varies by
  /// [BuildMode] (for example, requesting `gen_snapshot` only in profile and
  /// release builds).
  Set<ExtensionArtifact> get artifacts => const <ExtensionArtifact>{};

  /// Returns the engine artifacts required by this build target for [mode].
  ///
  /// Defaults to [artifacts].
  Set<ExtensionArtifact> artifactsForMode(BuildMode mode) => artifacts;

  /// Host-side build tool or library artifacts required by this build target.
  ///
  /// Override [hostArtifactsForMode] instead if the required host artifact set
  /// varies by [BuildMode].
  Set<ExtensionHostArtifact> get hostArtifacts => const <ExtensionHostArtifact>{};

  /// Returns the host artifacts required by this build target for [mode].
  ///
  /// Defaults to [hostArtifacts].
  Set<ExtensionHostArtifact> hostArtifactsForMode(BuildMode mode) => hostArtifacts;

  /// Executes the build target, returning an [ExtensionBuildResult] on success
  /// or throwing a [ToolExtensionException] on failure.
  Future<ExtensionBuildResult> build(ExtensionBuildContext context);
}

/// Abstract target for a custom `flutter assemble <target>` DAG node.
///
/// Extensions should extend this class to contribute `flutter assemble` targets
/// with tracked [dependencies], [inputs], and [outputs] via [BuildService.assembleTargets].
@immutable
abstract base class AssembleTarget {
  const AssembleTarget({required this.description, required this.targetPlatform});

  /// The user-readable name of the assemble target.
  String get name;

  /// Description of what this target builds.
  final String description;

  /// The target platform identifier (e.g. `'linux-x64'`, `'custom-embedder-arm64'`).
  ///
  /// This is an open [String] rather than an enum so that extensions for custom
  /// embedders can declare platform identifiers that are not built into Flutter.
  /// Used as the default artifact platform when it matches a built-in Flutter target platform.
  final String targetPlatform;

  /// The names of other assemble targets that this target depends on.
  List<String> get dependencies => const <String>[];

  /// Names of `.d` dependency files written by this target into the build directory.
  ///
  /// Extensions that declare [depfiles] can use [Depfile.format] to write `.d`
  /// files into [ExtensionAssembleContext.buildDir]. The host deletes any
  /// existing declared depfiles from [ExtensionAssembleContext.buildDir]
  /// before invoking [build].
  ///
  /// Each entry must match [ExtensionAssembleTarget.isValidDepfileName].
  /// Because all targets write depfiles directly into the shared
  /// [ExtensionAssembleContext.buildDir], depfile names must be unique across
  /// built-in Flutter tool targets and all active extensions. Prefix depfile
  /// names with the target platform or extension name (for example,
  /// `'linux_build.d'`) to avoid conflicts.
  ///
  /// Relative paths inside each depfile are resolved against the project root
  /// directory and rewritten in place with normalized paths by the host after
  /// a successful build. If a declared depfile is missing or invalid after a
  /// successful build, the host logs an error and disables incremental build
  /// caching for this target without failing the build.
  ///
  /// See also:
  ///
  /// * [Depfile], which formats and parses `.d` dependency files.
  List<String> get depfiles => const <String>[];

  /// The input [ExtensionSource]s for this target.
  List<ExtensionSource> get inputs => const <ExtensionSource>[];

  /// Output file patterns produced by this target (for example,
  /// `ExtensionSource.pattern('${BuiltInPlaceholders.outputDir}/app.bundle')`).
  List<ExtensionSource> get outputs => const <ExtensionSource>[];

  /// Executes the assemble step in the extension isolate, writing declared
  /// [outputs] and [depfiles] or throwing a [ToolExtensionException] on failure.
  Future<void> build(ExtensionAssembleContext context);
}

/// Extension service interface for custom builds.
///
/// Automatically routes build and assemble RPC calls to the registered
/// [buildTargets] and [assembleTargets].
abstract base class BuildService extends ToolExtensionService {
  /// Service namespace identifier for custom builds.
  static const String serviceNamespace = 'build';

  /// RPC method identifier to query contributed `flutter build` targets.
  static const String getBuildTargetsMethod = 'build.getBuildTargets';

  /// RPC method identifier to query contributed `flutter assemble` targets.
  static const String getAssembleTargetsMethod = 'build.getAssembleTargets';

  /// RPC method identifier to trigger a custom `flutter build` target.
  static const String buildMethod = 'build.build';

  /// RPC method identifier to trigger a custom `flutter assemble` target.
  static const String assembleMethod = 'build.assemble';

  /// RPC parameter key for the target name.
  static const String targetNameParam = 'targetName';

  static const String _getBuildTargetsRpcMethod = 'getBuildTargets';
  static const String _getAssembleTargetsRpcMethod = 'getAssembleTargets';
  static const String _buildRpcMethod = 'build';
  static const String _assembleRpcMethod = 'assemble';

  @override
  String get namespace => serviceNamespace;

  /// Returns the custom `flutter build` targets contributed by this extension.
  List<BuildTarget> get buildTargets => const <BuildTarget>[];

  /// Returns the custom `flutter assemble` targets contributed by this extension.
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[];

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      _getBuildTargetsRpcMethod: _getBuildTargetsRpc,
      _getAssembleTargetsRpcMethod: _getAssembleTargetsRpc,
      _buildRpcMethod: _buildRpc,
      _assembleRpcMethod: _assembleRpc,
    };
  }

  @override
  Future<void> shutdown() async {}

  Future<List<Map<String, Object?>>> _getBuildTargetsRpc(Map<String, Object?> _) async {
    return buildTargets.map((BuildTarget target) {
      final Set<ExtensionArtifact> defaultArtifacts = target.artifacts;
      final artifactsByMode = <BuildMode, Set<ExtensionArtifact>>{
        for (final BuildMode mode in BuildMode.values) mode: target.artifactsForMode(mode),
      };
      final bool hasModeSpecificArtifacts = artifactsByMode.values.any(
        (Set<ExtensionArtifact> modeSet) => !_setsEqual(modeSet, defaultArtifacts),
      );

      final Set<ExtensionHostArtifact> defaultHostArtifacts = target.hostArtifacts;
      final hostArtifactsByMode = <BuildMode, Set<ExtensionHostArtifact>>{
        for (final BuildMode mode in BuildMode.values) mode: target.hostArtifactsForMode(mode),
      };
      final bool hasModeSpecificHostArtifacts = hostArtifactsByMode.values.any(
        (Set<ExtensionHostArtifact> modeSet) => !_setsEqual(modeSet, defaultHostArtifacts),
      );

      return ExtensionBuildTarget(
        artifacts: defaultArtifacts,
        artifactsByMode: hasModeSpecificArtifacts
            ? artifactsByMode
            : const <BuildMode, Set<ExtensionArtifact>>{},
        description: target.description,
        hostArtifacts: defaultHostArtifacts,
        hostArtifactsByMode: hasModeSpecificHostArtifacts
            ? hostArtifactsByMode
            : const <BuildMode, Set<ExtensionHostArtifact>>{},
        name: target.name,
        outputDir: target.outputDir,
        targetPlatform: target.targetPlatform,
      ).toMap();
    }).toList();
  }

  static bool _setsEqual<T>(Set<T> a, Set<T> b) => a.length == b.length && a.containsAll(b);

  Future<List<Map<String, Object?>>> _getAssembleTargetsRpc(Map<String, Object?> _) async {
    return assembleTargets
        .map(
          (AssembleTarget target) => ExtensionAssembleTarget(
            dependencies: target.dependencies,
            depfiles: target.depfiles,
            description: target.description,
            inputs: target.inputs,
            name: target.name,
            outputs: target.outputs,
            targetPlatform: target.targetPlatform,
          ).toMap(),
        )
        .toList();
  }

  static (String targetName, T context) _parseTargetRequest<T>(
    Map<String, Object?> params,
    T Function(Map<String, Object?>) fromJson,
  ) {
    try {
      return (params.requiredField<String>(targetNameParam), fromJson(params));
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
  }

  Future<Map<String, Object?>> _buildRpc(Map<String, Object?> params) async {
    final (String targetName, ExtensionBuildContext context) = _parseTargetRequest(
      params,
      ExtensionBuildContext.fromJson,
    );
    final BuildTarget? target = buildTargets
        .where((BuildTarget t) => t.name == targetName)
        .firstOrNull;
    if (target == null) {
      throw ToolExtensionException('Unknown build target: $targetName');
    }
    final ExtensionBuildResult result = await target.build(context);
    return result.toMap();
  }

  Future<void> _assembleRpc(Map<String, Object?> params) async {
    final (String targetName, ExtensionAssembleContext context) = _parseTargetRequest(
      params,
      ExtensionAssembleContext.fromJson,
    );
    final AssembleTarget? target = assembleTargets
        .where((AssembleTarget t) => t.name == targetName)
        .firstOrNull;
    if (target == null) {
      throw ToolExtensionException('Unknown assemble target: $targetName');
    }
    await target.build(context);
  }
}
