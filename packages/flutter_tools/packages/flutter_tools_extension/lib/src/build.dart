// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';

import 'protocol_base/service.dart';

typedef _CommonBuildParams = ({
  BuildMode buildMode,
  Uri flutterRoot,
  String mainPath,
  Uri outputDir,
  Uri projectRoot,
  Map<String, String> resolvedArtifacts,
  String targetName,
});

/// Context passed to an extension target's [BuildTarget.build] method.
@immutable
class ExtensionBuildContext {
  const ExtensionBuildContext({
    required this.buildMode,
    required this.flutterRoot,
    required this.mainPath,
    required this.outputDir,
    required this.projectRoot,
    required this.resolvedArtifacts,
    this.plugins = const <ExtensionPlugin>[],
  });

  /// The compilation mode for the build.
  final BuildMode buildMode;

  /// The absolute directory URI (ending with `/`) to the Flutter SDK root directory.
  final Uri flutterRoot;

  /// The path to the main entrypoint file (typically `lib/main.dart`).
  final String mainPath;

  /// The absolute directory URI (ending with `/`) where final build outputs should be placed.
  final Uri outputDir;

  /// Resolved platform plugins for this target when [BuildTarget.pluginPlatformKey] is set.
  final List<ExtensionPlugin> plugins;

  /// The absolute directory URI (ending with `/`) to the root directory of the Flutter project being built.
  final Uri projectRoot;

  /// A map of resolved engine artifact names to their absolute paths on the host.
  ///
  /// Keys correspond to [ExtensionArtifact.name] or [ExtensionHostArtifact.name] values.
  final Map<String, String> resolvedArtifacts;
}

/// Context passed to an extension target's [AssembleTarget.build] method.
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
  });

  /// The absolute directory URI (ending with `/`) used for intermediate build
  /// artifacts (matching [BuiltInPlaceholders.buildDir]).
  final Uri buildDir;

  /// The compilation mode for the build.
  final BuildMode buildMode;

  /// The absolute directory URI (ending with `/`) to the Flutter SDK root directory.
  final Uri flutterRoot;

  /// The path to the main entrypoint file (typically `lib/main.dart`).
  final String mainPath;

  /// The absolute directory URI (ending with `/`) where final build outputs should be placed.
  final Uri outputDir;

  /// The absolute directory URI (ending with `/`) to the root directory of the Flutter project being built.
  final Uri projectRoot;

  /// A map of resolved engine artifact names to their absolute paths on the host.
  ///
  /// Keys correspond to [ExtensionArtifact.name] or [ExtensionHostArtifact.name] values.
  final Map<String, String> resolvedArtifacts;
}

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
  Set<ExtensionArtifact> get artifacts => const <ExtensionArtifact>{};

  /// Host-side build tool or library artifacts required by this build target.
  Set<ExtensionHostArtifact> get hostArtifacts => const <ExtensionHostArtifact>{};

  /// Optional platform key under `flutter.plugin.platforms.<key>` in `pubspec.yaml`
  /// used to resolve plugins for this target (e.g. `'linux'`, `'custom_platform'`).
  String? get pluginPlatformKey => null;

  /// Performs the actual compilation/build steps in the extension process/isolate.
  ///
  /// Access resolved artifact paths from [ExtensionBuildContext.resolvedArtifacts] using
  /// [ExtensionArtifact.name] or [ExtensionHostArtifact.name] as keys.
  /// Returns an [ExtensionBuildResult] indicating whether the build succeeded.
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

  /// Performs the actual compilation/build steps in the extension process/isolate.
  ///
  /// Access resolved artifact paths from [ExtensionAssembleContext.resolvedArtifacts] using
  /// [ExtensionArtifact.name] or [ExtensionHostArtifact.name] as keys.
  /// Returns an [ExtensionBuildResult] indicating whether the build succeeded.
  Future<ExtensionBuildResult> build(ExtensionAssembleContext context);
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

  /// RPC method identifier to query declared plugin platforms.
  static const String getPluginPlatformsMethod = 'build.getPluginPlatforms';

  /// RPC method identifier to trigger a custom `flutter build` target.
  static const String buildMethod = 'build.build';

  /// RPC method identifier to trigger a custom `flutter assemble` target.
  static const String assembleMethod = 'build.assemble';

  /// RPC method identifier to trigger pre-build native plugin injection.
  static const String injectPluginsMethod = 'build.injectPlugins';

  /// RPC parameter key for the intermediate build directory (used by [assembleMethod]).
  static const String buildDirParam = 'buildDir';

  /// RPC parameter key for the build mode.
  static const String buildModeParam = 'buildMode';

  /// RPC parameter key for the Flutter SDK root directory.
  static const String flutterRootParam = 'flutterRoot';

  /// RPC parameter key for the main entrypoint path.
  static const String mainPathParam = 'mainPath';

  /// RPC parameter key for the output directory.
  static const String outputDirParam = 'outputDir';

  /// RPC parameter key for the resolved platform plugins list.
  static const String pluginsParam = 'plugins';

  /// RPC parameter key for the project root path.
  static const String projectRootParam = 'projectRoot';

  /// RPC parameter key for the map of resolved engine artifacts.
  static const String resolvedArtifactsParam = 'resolvedArtifacts';

  /// RPC parameter key for the target name.
  static const String targetNameParam = 'targetName';

  static const String _getBuildTargetsRpcMethod = 'getBuildTargets';
  static const String _getAssembleTargetsRpcMethod = 'getAssembleTargets';
  static const String _getPluginPlatformsRpcMethod = 'getPluginPlatforms';
  static const String _buildRpcMethod = 'build';
  static const String _assembleRpcMethod = 'assemble';
  static const String _injectPluginsRpcMethod = 'injectPlugins';

  @override
  String get namespace => serviceNamespace;

  /// Returns the custom `flutter build` targets contributed by this extension.
  List<BuildTarget> get buildTargets => const <BuildTarget>[];

  /// Returns the custom `flutter assemble` targets contributed by this extension.
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[];

  /// Returns the plugin platforms supported by this extension.
  ///
  /// Each entry declares a `flutter.plugin.platforms.<key>` identifier and an
  /// optional project-relative runner directory for pre-build native plugin
  /// injection via [injectPlugins].
  ///
  /// Every entry must have a unique [ExtensionPluginPlatform.key], and non-null
  /// [ExtensionPluginPlatform.runnerDirectory] values must be unique. When
  /// non-empty, every [BuildTarget] with a non-null
  /// [BuildTarget.pluginPlatformKey] must reference a key declared here.
  Set<ExtensionPluginPlatform> get pluginPlatforms => const <ExtensionPluginPlatform>{};

  /// Generates native plugin registrants and build inputs inside
  /// [ExtensionPluginInjectionContext.runnerDirectory] for plugins resolved for
  /// [ExtensionPluginInjectionContext.pluginPlatformKey].
  ///
  /// Invoked by the host before builds and after `pub get` or `flutter create`
  /// when a declared [ExtensionPluginPlatform.runnerDirectory] exists on disk.
  Future<void> injectPlugins(ExtensionPluginInjectionContext context) async {}

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      _getBuildTargetsRpcMethod: _getBuildTargetsRpc,
      _getAssembleTargetsRpcMethod: _getAssembleTargetsRpc,
      _getPluginPlatformsRpcMethod: _getPluginPlatformsRpc,
      _buildRpcMethod: _buildRpc,
      _assembleRpcMethod: _assembleRpc,
      _injectPluginsRpcMethod: _injectPluginsRpc,
    };
  }

  @override
  Future<void> shutdown() async {}

  Future<List<Map<String, Object?>>> _getBuildTargetsRpc(Map<String, Object?> _) async {
    final Set<ExtensionPluginPlatform> declaredPlatforms = pluginPlatforms;
    if (declaredPlatforms.isNotEmpty) {
      final declaredKeys = <String>{
        for (final ExtensionPluginPlatform platform in declaredPlatforms) platform.key,
      };
      for (final BuildTarget target in buildTargets) {
        final String? platformKey = target.pluginPlatformKey;
        if (platformKey != null && !declaredKeys.contains(platformKey)) {
          throw StateError(
            'BuildTarget "${target.name}" declares pluginPlatformKey "$platformKey", '
            'which is not present in BuildService.pluginPlatforms ($declaredKeys).',
          );
        }
      }
    }
    return buildTargets
        .map(
          (BuildTarget target) => ExtensionBuildTarget(
            artifacts: target.artifacts,
            description: target.description,
            hostArtifacts: target.hostArtifacts,
            name: target.name,
            outputDir: target.outputDir,
            pluginPlatformKey: target.pluginPlatformKey,
            targetPlatform: target.targetPlatform,
          ).toMap(),
        )
        .toList();
  }

  Future<List<Map<String, Object?>>> _getPluginPlatformsRpc(Map<String, Object?> _) async {
    final seenKeys = <String>{};
    final seenRunnerDirectories = <String>{};
    final result = <Map<String, Object?>>[];
    for (final ExtensionPluginPlatform platform in pluginPlatforms) {
      if (!seenKeys.add(platform.key)) {
        throw StateError(
          'Duplicate plugin platform key "${platform.key}" in BuildService.pluginPlatforms.',
        );
      }
      if (platform.runnerDirectory case final String runnerDirectory) {
        if (!seenRunnerDirectories.add(runnerDirectory.toLowerCase())) {
          throw StateError(
            'Duplicate plugin runner directory "$runnerDirectory" in BuildService.pluginPlatforms.',
          );
        }
      }
      result.add(platform.toMap());
    }
    return result;
  }

  Future<Object?> _injectPluginsRpc(Map<String, Object?> params) async {
    final ExtensionPluginInjectionContext context;
    try {
      context = ExtensionPluginInjectionContext.fromJson(params);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    await injectPlugins(context);
    return null;
  }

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

  static Uri _requireAbsoluteDirectoryUri(Map<String, Object?> params, String key) {
    final String raw = params.requiredField<String>(key);
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasAbsolutePath) {
      throw RpcException.invalidParams('Missing or invalid "$key" parameter.');
    }
    return uri.path.endsWith('/') ? uri : uri.replace(path: '${uri.path}/');
  }

  static _CommonBuildParams _parseCommonBuildParams(Map<String, Object?> params) {
    final String targetName;
    final Uri projectRootUri;
    final String mainPath;
    final String buildMode;
    final Uri outputDirUri;
    final Uri flutterRootUri;
    final Map<String, Object?> rawResolvedArtifacts;
    try {
      targetName = params.requiredField<String>(targetNameParam);
      projectRootUri = _requireAbsoluteDirectoryUri(params, projectRootParam);
      mainPath = params.requiredField<String>(mainPathParam);
      buildMode = params.requiredField<String>(buildModeParam);
      outputDirUri = _requireAbsoluteDirectoryUri(params, outputDirParam);
      flutterRootUri = _requireAbsoluteDirectoryUri(params, flutterRootParam);
      rawResolvedArtifacts = params.requiredField<Map<String, Object?>>(resolvedArtifactsParam);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }

    final BuildMode mode;
    try {
      mode = BuildMode.fromCliName(buildMode);
    } on ArgumentError {
      throw RpcException.invalidParams('Missing or invalid "$buildModeParam" parameter.');
    }

    final resolvedArtifacts = <String, String>{};
    try {
      for (final String key in rawResolvedArtifacts.keys) {
        resolvedArtifacts[key] = rawResolvedArtifacts.requiredField<String>(key);
      }
    } on FormatException catch (e) {
      throw RpcException.invalidParams('Invalid "$resolvedArtifactsParam" parameter: ${e.message}');
    }

    return (
      buildMode: mode,
      flutterRoot: flutterRootUri,
      mainPath: mainPath,
      outputDir: outputDirUri,
      projectRoot: projectRootUri,
      resolvedArtifacts: resolvedArtifacts,
      targetName: targetName,
    );
  }

  static (String targetName, ExtensionBuildContext context) _parseBuildRequest(
    Map<String, Object?> params,
  ) {
    final _CommonBuildParams common = _parseCommonBuildParams(params);
    final List<ExtensionPlugin> plugins;
    try {
      final List<Object?>? rawPlugins = params.nullableField<List<Object?>>(pluginsParam);
      plugins = rawPlugins != null
          ? ExtensionPlugin.listFromJson(rawPlugins)
          : const <ExtensionPlugin>[];
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final context = ExtensionBuildContext(
      buildMode: common.buildMode,
      flutterRoot: common.flutterRoot,
      mainPath: common.mainPath,
      outputDir: common.outputDir,
      plugins: plugins,
      projectRoot: common.projectRoot,
      resolvedArtifacts: common.resolvedArtifacts,
    );
    return (common.targetName, context);
  }

  static (String targetName, ExtensionAssembleContext context) _parseAssembleRequest(
    Map<String, Object?> params,
  ) {
    if (params.containsKey(pluginsParam)) {
      throw RpcException.invalidParams(
        'Parameter "$pluginsParam" is not supported by "$assembleMethod".',
      );
    }
    final _CommonBuildParams common = _parseCommonBuildParams(params);
    final Uri buildDirUri;
    try {
      buildDirUri = _requireAbsoluteDirectoryUri(params, buildDirParam);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final context = ExtensionAssembleContext(
      buildDir: buildDirUri,
      buildMode: common.buildMode,
      flutterRoot: common.flutterRoot,
      mainPath: common.mainPath,
      outputDir: common.outputDir,
      projectRoot: common.projectRoot,
      resolvedArtifacts: common.resolvedArtifacts,
    );
    return (common.targetName, context);
  }

  Future<Map<String, Object?>> _buildRpc(Map<String, Object?> params) async {
    final (String targetName, ExtensionBuildContext context) = _parseBuildRequest(params);
    final BuildTarget? target = buildTargets
        .where((BuildTarget t) => t.name == targetName)
        .firstOrNull;
    if (target == null) {
      return ExtensionBuildResult(
        success: false,
        errorMessage: 'Unknown build target: $targetName',
      ).toMap();
    }
    final ExtensionBuildResult result = await target.build(context);
    return result.toMap();
  }

  Future<Map<String, Object?>> _assembleRpc(Map<String, Object?> params) async {
    final (String targetName, ExtensionAssembleContext context) = _parseAssembleRequest(params);
    final AssembleTarget? target = assembleTargets
        .where((AssembleTarget t) => t.name == targetName)
        .firstOrNull;
    if (target == null) {
      return ExtensionBuildResult(
        success: false,
        errorMessage: 'Unknown assemble target: $targetName',
      ).toMap();
    }
    final ExtensionBuildResult result = await target.build(context);
    return result.toMap();
  }
}
