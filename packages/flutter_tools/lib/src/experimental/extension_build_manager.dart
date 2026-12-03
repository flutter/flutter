// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as json_rpc_error;
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';

import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../build_info.dart' show kTargetPlatform;
import '../build_system/targets/extension.dart'
    show kExtensionBuildTarget, kExtensionPluginPlatformKey;
import '../convert.dart';
import '../dart/package_map.dart';
import '../features.dart';
import '../flutter_plugins.dart';
import '../package_graph.dart';
import '../plugins.dart';
import '../project.dart';
import 'extension_discovery.dart';
import 'extension_manager.dart';

typedef _StampFileHashes = ({
  String? dillStampHash,
  String? localPluginPubspecsHash,
  String? packageConfigHash,
  String? pluginsDependenciesHash,
});

typedef _PluginPlatformsFetchResult = (
  List<(ExtensionConnection, ExtensionPluginPlatform)> platforms,
  bool hadErrors,
);

/// Manages querying build and assemble targets and running custom builds from extension isolates.
base class ExtensionBuildManager {
  ExtensionBuildManager({
    required this._extensionManager,
    required this._featureFlags,
    required this._logger,
  });

  final ExtensionManager _extensionManager;
  final FeatureFlags _featureFlags;
  final Logger _logger;

  List<ExtensionBuildTarget>? _cachedBuildTargets;
  List<ExtensionAssembleTarget>? _cachedAssembleTargets;
  List<(ExtensionConnection, ExtensionPluginPlatform)>? _cachedPluginPlatforms;
  final _buildTargetToConnection = <String, ExtensionConnection>{};
  final _assembleTargetToConnection = <String, ExtensionConnection>{};

  static const _kReservedRunnerDirectories = <String>{
    '.dart_tool',
    'android',
    'build',
    'fuchsia',
    'ios',
    'lib',
    'linux',
    'macos',
    'test',
    'web',
    'windows',
  };
  static const _kDillStampFileSuffix = '.dill.stamp';
  static const _kDotDartToolDirName = '.dart_tool';
  static const _kExtensionPluginsStampFileName = 'extension_plugins.stamp';
  static const _kExtensionsDirName = 'extensions';
  static const _kFlutterBuildDirName = 'flutter_build';
  static const _kFlutterToolsDirName = 'flutter_tools';
  static const _kPubCacheAltDirName = 'pub-cache';
  static const _kPubCacheDirName = '.pub-cache';
  static const _kPubspecFileName = 'pubspec.yaml';
  static const _kStampDeclaredPlatformsKey = 'declaredPlatforms';
  static const _kStampDillStampHashKey = 'dillStampHash';
  static const _kStampExistingRunnerDirectoriesKey = 'existingRunnerDirectories';
  static const _kStampLocalPluginPubspecsHashKey = 'localPluginPubspecsHash';
  static const _kStampPackageConfigHashKey = 'packageConfigHash';
  static const _kStampPluginsDependenciesHashKey = 'pluginsDependenciesHash';
  static const _kStampReleaseModeKey = 'releaseMode';
  static const _kWindowsCacheDirName = 'cache';
  static const _kWindowsPubDirName = 'pub';

  /// Deletes `.dart_tool/flutter_build/extension_plugins.stamp` under
  /// [projectDir] if present (for example, when `flutter create --overwrite`
  /// re-scaffolds platform runner directories).
  void deletePluginsStamp(Directory projectDir) {
    ErrorHandlingFileSystem.deleteIfExists(_pluginsStampFile(projectDir));
  }

  static File _pluginsStampFile(Directory projectDir) => projectDir
      .childDirectory(_kDotDartToolDirName)
      .childDirectory(_kFlutterBuildDirName)
      .childFile(_kExtensionPluginsStampFileName);

  /// Retrieve the cached `flutter build` targets synchronously.
  List<ExtensionBuildTarget> get cachedTargets =>
      _cachedBuildTargets ?? const <ExtensionBuildTarget>[];

  /// Retrieve the cached `flutter assemble` targets synchronously.
  @visibleForTesting
  List<ExtensionAssembleTarget> get cachedAssembleTargets =>
      _cachedAssembleTargets ?? const <ExtensionAssembleTarget>[];

  /// Returns the name of the extension that registered the custom `flutter build`
  /// target [targetName], or [ExtensionConnection.defaultExtensionName] if no
  /// extension registered it.
  String extensionNameForBuildTarget(String targetName) =>
      _buildTargetToConnection[targetName]?.extensionName ??
      ExtensionConnection.defaultExtensionName;

  /// Returns the name of the extension that registered the custom `flutter assemble`
  /// target [targetName], or [ExtensionConnection.defaultExtensionName] if no
  /// extension registered it.
  String extensionNameForAssembleTarget(String targetName) =>
      _assembleTargetToConnection[targetName]?.extensionName ??
      ExtensionConnection.defaultExtensionName;

  /// Resolves extension `flutter assemble` environment defines for an explicit
  /// [kExtensionBuildTarget] without overwriting explicit CLI [defines].
  Future<Map<String, String>> resolveAssembleEnvironmentDefines(Map<String, String> defines) async {
    final String? buildTargetName = defines[kExtensionBuildTarget]?.trim();
    if (buildTargetName == null || buildTargetName.isEmpty) {
      return const <String, String>{};
    }

    final List<ExtensionBuildTarget> buildTargets = await getBuildTargets();
    final ExtensionBuildTarget? matchedTarget = buildTargets
        .where((ExtensionBuildTarget target) => target.name == buildTargetName)
        .firstOrNull;
    if (matchedTarget == null) {
      throwToolExit(
        'Unknown extension build target "$buildTargetName" specified in "$kExtensionBuildTarget".',
      );
    }

    final ExtensionBuildTarget(:String? pluginPlatformKey, :String? targetPlatform) = matchedTarget;
    return <String, String>{
      if (targetPlatform != null && !defines.containsKey(kTargetPlatform))
        kTargetPlatform: targetPlatform,
      if (pluginPlatformKey != null &&
          pluginPlatformKey.isNotEmpty &&
          !defines.containsKey(kExtensionPluginPlatformKey))
        kExtensionPluginPlatformKey: pluginPlatformKey,
    };
  }

  /// Retrieve `flutter build` targets by routing `build.getBuildTargets` to active tool extensions.
  Future<List<ExtensionBuildTarget>> getBuildTargets() async {
    if (!_featureFlags.isToolExtensionsEnabled) {
      return const <ExtensionBuildTarget>[];
    }
    if (_cachedBuildTargets case final cachedTargets?) {
      return cachedTargets;
    }

    final List<ExtensionBuildTarget>? targets = await _queryTargets<ExtensionBuildTarget>(
      connectionMap: _buildTargetToConnection,
      listFromJson: ExtensionBuildTarget.listFromJson,
      nameOf: (ExtensionBuildTarget target) => target.name,
      rpcMethod: BuildService.getBuildTargetsMethod,
      targetKind: 'build',
    );
    if (targets == null) {
      return const <ExtensionBuildTarget>[];
    }
    _cachedBuildTargets = targets;
    return targets;
  }

  /// Retrieve `flutter assemble` targets by routing `build.getAssembleTargets` to active tool extensions.
  Future<List<ExtensionAssembleTarget>> getAssembleTargets() async {
    if (!_featureFlags.isToolExtensionsEnabled) {
      return const <ExtensionAssembleTarget>[];
    }
    if (_cachedAssembleTargets case final cachedTargets?) {
      return cachedTargets;
    }

    final List<ExtensionAssembleTarget>? targets = await _queryTargets<ExtensionAssembleTarget>(
      connectionMap: _assembleTargetToConnection,
      listFromJson: ExtensionAssembleTarget.listFromJson,
      nameOf: (ExtensionAssembleTarget target) => target.name,
      rpcMethod: BuildService.getAssembleTargetsMethod,
      targetKind: 'assemble',
    );
    if (targets == null) {
      return const <ExtensionAssembleTarget>[];
    }
    _cachedAssembleTargets = targets;
    return targets;
  }

  Future<List<T>?> _queryTargets<T extends Object>({
    required Map<String, ExtensionConnection> connectionMap,
    required List<T> Function(Object? result) listFromJson,
    required String Function(T target) nameOf,
    required String rpcMethod,
    required String targetKind,
  }) async {
    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logger.printTrace('Failed to initialize extension manager: $e');
      return null;
    }

    final targets = <T>[];
    connectionMap.clear();
    final connections = <ExtensionConnection>[
      for (final connection in _extensionManager.connections)
        if (connection.capabilities.services.contains(BuildService.serviceNamespace)) connection,
    ];

    final List<(ExtensionConnection, List<T>)> connectionTargets = await Future.wait(
      connections.map((ExtensionConnection connection) async {
        try {
          final Object? result = await connection.sendRequest(rpcMethod);
          return (connection, listFromJson(result));
        } on ToolExtensionException catch (e) {
          _logger.printWarning('Extension "${connection.extensionName}": ${e.message}');
          return (connection, <T>[]);
        } on Object catch (e) {
          _logger.printWarning(
            'Failed to query $targetKind targets from extension "${connection.extensionName}": $e',
          );
          return (connection, <T>[]);
        }
      }),
    );

    for (final (ExtensionConnection connection, List<T> targetList) in connectionTargets) {
      for (final target in targetList) {
        final String name = nameOf(target);
        if (name.isEmpty) {
          continue;
        }
        if (connectionMap[name] case final ExtensionConnection existingConnection) {
          _logger.printWarning(
            'Skipping duplicate $targetKind target "$name" from extension "${connection.extensionName}" '
            '(already registered by extension "${existingConnection.extensionName}").',
          );
          continue;
        }
        targets.add(target);
        connectionMap[name] = connection;
      }
    }

    return targets;
  }

  /// Triggers a custom `flutter build` target for the given [targetName] by routing to the active extension.
  Future<ExtensionBuildResult> build({
    required BuildMode buildMode,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String targetName,
    List<ExtensionPlugin> plugins = const <ExtensionPlugin>[],
  }) {
    return _executeBuildRpc(
      buildMode: buildMode,
      connectionMap: _buildTargetToConnection,
      ensureTargetsLoaded: () async {
        if (_cachedBuildTargets == null) {
          await getBuildTargets();
        }
      },
      flutterRoot: flutterRoot,
      mainPath: mainPath,
      outputDir: outputDir,
      plugins: plugins,
      projectRoot: projectRoot,
      resolvedArtifacts: resolvedArtifacts,
      rpcMethod: BuildService.buildMethod,
      targetKind: 'build',
      targetName: targetName,
    );
  }

  /// Triggers a custom `flutter assemble` target for the given [targetName] by routing to the active extension.
  Future<ExtensionBuildResult> assemble({
    required Uri buildDir,
    required BuildMode buildMode,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String targetName,
  }) {
    return _executeBuildRpc(
      buildDir: buildDir,
      buildMode: buildMode,
      connectionMap: _assembleTargetToConnection,
      ensureTargetsLoaded: () async {
        if (_cachedAssembleTargets == null) {
          await getAssembleTargets();
        }
      },
      flutterRoot: flutterRoot,
      mainPath: mainPath,
      outputDir: outputDir,
      projectRoot: projectRoot,
      resolvedArtifacts: resolvedArtifacts,
      rpcMethod: BuildService.assembleMethod,
      targetKind: 'assemble',
      targetName: targetName,
    );
  }

  Future<ExtensionBuildResult> _executeBuildRpc({
    required BuildMode buildMode,
    required Map<String, ExtensionConnection> connectionMap,
    required Future<void> Function() ensureTargetsLoaded,
    required Uri flutterRoot,
    required String mainPath,
    required Uri outputDir,
    required Uri projectRoot,
    required Map<String, String> resolvedArtifacts,
    required String rpcMethod,
    required String targetKind,
    required String targetName,
    Uri? buildDir,
    List<ExtensionPlugin> plugins = const <ExtensionPlugin>[],
  }) async {
    if (!projectRoot.hasAbsolutePath) {
      throw ArgumentError.value(projectRoot, 'projectRoot', 'Must be an absolute path.');
    }
    if (!outputDir.hasAbsolutePath) {
      throw ArgumentError.value(outputDir, 'outputDir', 'Must be an absolute path.');
    }
    if (buildDir != null && !buildDir.hasAbsolutePath) {
      throw ArgumentError.value(buildDir, 'buildDir', 'Must be an absolute path.');
    }
    if (!flutterRoot.hasAbsolutePath) {
      throw ArgumentError.value(flutterRoot, 'flutterRoot', 'Must be an absolute path.');
    }
    if (!_featureFlags.isToolExtensionsEnabled) {
      return const ExtensionBuildResult(
        success: false,
        errorMessage: 'Tool extensions are disabled.',
      );
    }

    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logger.printTrace('Failed to initialize extension manager: $e');
      return ExtensionBuildResult(
        success: false,
        errorMessage: 'Failed to initialize extension manager: $e',
      );
    }

    await ensureTargetsLoaded();

    final ExtensionConnection? connection = connectionMap[targetName];
    if (connection == null) {
      return ExtensionBuildResult(
        success: false,
        errorMessage: 'No extension found to handle $targetKind target $targetName.',
      );
    }

    try {
      final Object? result = await connection.sendRequest(
        rpcMethod,
        params: <String, Object?>{
          BuildService.buildDirParam: ?buildDir?.toString(),
          BuildService.buildModeParam: buildMode.cliName,
          BuildService.flutterRootParam: flutterRoot.toString(),
          BuildService.mainPathParam: mainPath,
          BuildService.outputDirParam: outputDir.toString(),
          if (plugins.isNotEmpty)
            BuildService.pluginsParam: <Map<String, Object?>>[
              for (final ExtensionPlugin plugin in plugins) plugin.toMap(),
            ],
          BuildService.projectRootParam: projectRoot.toString(),
          BuildService.resolvedArtifactsParam: resolvedArtifacts,
          BuildService.targetNameParam: targetName,
        },
        // TODO(bkonyi): Support heartbeat / liveness monitoring for long-running RPCs,
        // https://github.com/flutter/flutter/issues/193955.
        timeout: null,
      );
      if (result case final Map<String, Object?> resultMap) {
        return ExtensionBuildResult.fromJson(resultMap);
      }
      return ExtensionBuildResult(
        success: false,
        errorMessage: 'Invalid $targetKind result from extension.',
      );
    } on ToolExtensionException catch (e) {
      return ExtensionBuildResult(success: false, errorMessage: e.message);
    } on Object catch (e) {
      _logger.printTrace('Failed to run $targetKind from extension: $e');
      return ExtensionBuildResult(success: false, errorMessage: e.toString());
    }
  }

  static int _comparePluginPlatforms(ExtensionPluginPlatform a, ExtensionPluginPlatform b) {
    final int dirComparison = (a.runnerDirectory ?? '').compareTo(b.runnerDirectory ?? '');
    return dirComparison != 0 ? dirComparison : a.key.compareTo(b.key);
  }

  static bool _runnerPathsOverlap(String a, String b) =>
      a == b || a.startsWith('$b/') || b.startsWith('$a/');

  Future<_PluginPlatformsFetchResult> _getPluginPlatforms() async {
    if (!_featureFlags.isToolExtensionsEnabled) {
      return (const <(ExtensionConnection, ExtensionPluginPlatform)>[], false);
    }
    if (_cachedPluginPlatforms
        case final List<(ExtensionConnection, ExtensionPluginPlatform)> cached) {
      return (cached, false);
    }

    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logger.printWarning('Failed to initialize tool extensions for plugin injection: $e');
      return (const <(ExtensionConnection, ExtensionPluginPlatform)>[], true);
    }

    final List<ExtensionConnection> connections = _extensionManager.connections
        .where(
          (ExtensionConnection connection) =>
              connection.capabilities.services.contains(BuildService.serviceNamespace),
        )
        .sortedBy((ExtensionConnection c) => c.extensionName);

    final List<(ExtensionConnection, List<ExtensionPluginPlatform>, bool)>
    responses = await Future.wait(
      connections.map((ExtensionConnection connection) async {
        final Object? result;
        try {
          result = await connection.sendRequest(BuildService.getPluginPlatformsMethod);
        } on Object catch (e) {
          if (e is RpcException && e.code == json_rpc_error.METHOD_NOT_FOUND) {
            _logger.printTrace(
              'Extension "${connection.extensionName}" does not implement '
              '"${BuildService.getPluginPlatformsMethod}".',
            );
            return (connection, const <ExtensionPluginPlatform>[], false);
          }
          final String detail = e is ToolExtensionException ? e.message : '$e';
          _logger.printWarning(
            'Failed to query plugin platforms from extension '
            '"${connection.extensionName}": $detail',
          );
          return (connection, const <ExtensionPluginPlatform>[], true);
        }

        if (result is! List<Object?>) {
          _logger.printWarning(
            'Invalid plugin platforms response from extension '
            '"${connection.extensionName}": expected List<Object?>, got ${result.runtimeType}.',
          );
          return (connection, const <ExtensionPluginPlatform>[], true);
        }
        final parsed = <ExtensionPluginPlatform>[];
        for (final Object? item in result) {
          if (item is! Map<String, Object?>) {
            _logger.printWarning(
              'Skipping invalid plugin platform entry from extension '
              '"${connection.extensionName}": expected Map<String, Object?>, got ${item.runtimeType}.',
            );
            continue;
          }
          try {
            parsed.add(ExtensionPluginPlatform.fromJson(item));
          } on FormatException catch (e) {
            _logger.printWarning(
              'Skipping invalid plugin platform entry from extension '
              '"${connection.extensionName}": ${e.message}',
            );
          }
        }
        return (connection, parsed, false);
      }),
    );

    var hadErrors = false;
    final claimedRunnerDirectories = <String, ExtensionConnection>{};
    final platforms = <(ExtensionConnection, ExtensionPluginPlatform)>[];

    for (final (
          ExtensionConnection connection,
          List<ExtensionPluginPlatform> entries,
          bool entryHadError,
        )
        in responses) {
      if (entryHadError) {
        hadErrors = true;
      }
      final seenExtensionKeys = <String>{};
      for (final platform in entries) {
        if (!seenExtensionKeys.add(platform.key)) {
          _logger.printWarning(
            'Skipping duplicate plugin platform key "${platform.key}" from extension '
            '"${connection.extensionName}".',
          );
          continue;
        }
        final String? runnerDir = platform.runnerDirectory;
        if (runnerDir == null) {
          continue;
        }
        final String topLevelSegment = runnerDir.split('/').first.toLowerCase();
        if (_kReservedRunnerDirectories.contains(topLevelSegment)) {
          _logger.printWarning(
            'Skipping plugin platform "${platform.key}" from extension '
            '"${connection.extensionName}": runner directory "$runnerDir" conflicts with '
            'reserved project directory "$topLevelSegment".',
          );
          continue;
        }
        final String normalizedRunnerDir = runnerDir.toLowerCase();
        final MapEntry<String, ExtensionConnection>? overlap = claimedRunnerDirectories.entries
            .where(
              (MapEntry<String, ExtensionConnection> entry) =>
                  _runnerPathsOverlap(normalizedRunnerDir, entry.key),
            )
            .firstOrNull;
        if (overlap case MapEntry(
          key: final String existingDir,
          value: final ExtensionConnection existing,
        )) {
          _logger.printWarning(
            'Skipping plugin platform "${platform.key}" from extension '
            '"${connection.extensionName}": runner directory "$runnerDir" overlaps with '
            '"$existingDir" claimed by extension "${existing.extensionName}".',
          );
          continue;
        }
        claimedRunnerDirectories[normalizedRunnerDir] = connection;
        platforms.add((connection, platform));
      }
    }

    platforms.sort((
      (ExtensionConnection, ExtensionPluginPlatform) a,
      (ExtensionConnection, ExtensionPluginPlatform) b,
    ) {
      final (_, ExtensionPluginPlatform platformA) = a;
      final (_, ExtensionPluginPlatform platformB) = b;
      return _comparePluginPlatforms(platformA, platformB);
    });

    final result = List<(ExtensionConnection, ExtensionPluginPlatform)>.unmodifiable(platforms);
    if (!hadErrors) {
      _cachedPluginPlatforms = result;
    }
    return (result, hadErrors);
  }

  /// Invokes `BuildService.injectPlugins` for each extension-declared platform
  /// whose runner directory exists under [project] when stamp inputs have
  /// changed relative to `.dart_tool/flutter_build/extension_plugins.stamp`.
  ///
  /// Initialization, discovery, or RPC failures log a warning and skip writing
  /// `extension_plugins.stamp` so subsequent runs retry without blocking
  /// `pub get` or `create`.
  Future<void> injectPlugins(
    FlutterProject project, {
    PackageConfig? packageConfig,
    PackageGraph? packageGraph,
    PubspecCache? pubspecCache,
    bool releaseMode = false,
  }) async {
    if (!_featureFlags.isToolExtensionsEnabled || !project.pubspecFile.existsSync()) {
      return;
    }

    final File stampFile = _pluginsStampFile(project.directory);
    if (_isStampUpToDate(project, releaseMode: releaseMode, stampFile: stampFile)) {
      return;
    }

    final (List<(ExtensionConnection, ExtensionPluginPlatform)> platforms, bool fetchHadErrors) =
        await _getPluginPlatforms();
    var hadErrors = fetchHadErrors;

    final matchingPlatforms = <(ExtensionConnection, ExtensionPluginPlatform)>[
      for (final (ExtensionConnection connection, ExtensionPluginPlatform platform) in platforms)
        if (platform.runnerDirectory case final String runnerDir
            when _resolveRunnerDirectory(project.directory, runnerDir).existsSync())
          (connection, platform),
    ];

    if (matchingPlatforms.isNotEmpty) {
      final neededKeys = <String>{
        for (final (_, ExtensionPluginPlatform platform) in matchingPlatforms) platform.key,
      };
      final Map<String, List<ExtensionPlugin>> pluginsByPlatform =
          await _resolvePluginsForPlatforms(
            project,
            neededKeys,
            packageConfig: packageConfig,
            packageGraph: packageGraph,
            pubspecCache: pubspecCache,
            releaseMode: releaseMode,
          );
      final ExtensionFlutterProject extensionProject = project.toExtensionProject();

      for (final (ExtensionConnection connection, ExtensionPluginPlatform platform)
          in matchingPlatforms) {
        final String runnerDir = platform.runnerDirectory!;
        final context = ExtensionPluginInjectionContext(
          pluginPlatformKey: platform.key,
          plugins: pluginsByPlatform[platform.key] ?? const <ExtensionPlugin>[],
          project: extensionProject,
          releaseMode: releaseMode,
          runnerDirectory: _resolveRunnerDirectory(project.directory, runnerDir).absolute.uri,
        );
        try {
          await connection.sendRequest(
            BuildService.injectPluginsMethod,
            params: context.toMap(),
            timeout: null,
          );
        } on Object catch (e) {
          final String detail = e is ToolExtensionException ? e.message : '$e';
          _logger.printWarning(
            'Failed to inject "${platform.key}" plugins via extension '
            '"${connection.extensionName}": $detail',
          );
          hadErrors = true;
        }
      }
    }

    if (hadErrors) {
      return;
    }

    final _StampFileHashes finalHashes = _computeStampFileHashes(project);
    final String stamp = _encodeExtensionPluginsStamp(
      project,
      declaredPlatforms: <ExtensionPluginPlatform>[
        for (final (_, ExtensionPluginPlatform platform) in platforms) platform,
      ],
      fileHashes: finalHashes,
      releaseMode: releaseMode,
    );
    stampFile.parent.createSync(recursive: true);
    stampFile.writeAsStringSync(stamp, flush: true);
  }

  Future<Map<String, List<ExtensionPlugin>>> _resolvePluginsForPlatforms(
    FlutterProject project,
    Set<String> keys, {
    required bool releaseMode,
    PackageConfig? packageConfig,
    PackageGraph? packageGraph,
    PubspecCache? pubspecCache,
  }) async {
    final FileSystem fileSystem = project.directory.fileSystem;
    final List<Plugin> foundPlugins = await findPlugins(
      project,
      extraPlatformKeys: keys,
      logger: _logger,
      packageConfig: packageConfig,
      packageGraph: packageGraph,
      pubspecCache: pubspecCache,
      throwOnError: false,
    );
    return <String, List<ExtensionPlugin>>{
      for (final String key in keys)
        key: foundPlugins.isEmpty
            ? const <ExtensionPlugin>[]
            : resolveExtensionPluginsForPlatform(
                foundPlugins,
                key,
                fileSystem: fileSystem,
                includeDevDependencies: !releaseMode,
                logger: _logger,
              ),
    };
  }

  static bool _isStampUpToDate(
    FlutterProject project, {
    required bool releaseMode,
    required File stampFile,
  }) {
    if (!stampFile.existsSync()) {
      return false;
    }
    final String rawStamp;
    final Object? decoded;
    try {
      rawStamp = stampFile.readAsStringSync();
      decoded = json.decode(rawStamp);
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
    if (decoded is! Map<String, Object?>) {
      return false;
    }
    final List<ExtensionPluginPlatform> storedPlatforms;
    try {
      storedPlatforms = ExtensionPluginPlatform.listFromJson(decoded[_kStampDeclaredPlatformsKey]);
    } on FormatException {
      return false;
    }
    if (storedPlatforms.any((ExtensionPluginPlatform p) => p.runnerDirectory == null)) {
      return false;
    }
    final String expectedStamp = _encodeExtensionPluginsStamp(
      project,
      declaredPlatforms: storedPlatforms,
      fileHashes: _computeStampFileHashes(project),
      releaseMode: releaseMode,
    );
    return rawStamp == expectedStamp;
  }

  // Note: Warm-path validation checks `.dill.stamp`, `package_config.json`,
  // `.flutter-plugins-dependencies`, and local package `pubspec.yaml` files
  // without spawning extension isolates. Edits to a local path extension's
  // Dart source invalidate this stamp once its `.dill.stamp` updates (or
  // `package_config.json` changes).
  static _StampFileHashes _computeStampFileHashes(FlutterProject project) {
    final File packageConfigFile = findPackageConfigFileOrDefault(project.directory);
    final Uint8List? packageConfigBytes = _readFileBytesIfExists(packageConfigFile);
    final Directory extensionsDir = packageConfigFile.parent
        .childDirectory(_kFlutterToolsDirName)
        .childDirectory(_kExtensionsDirName);
    return (
      dillStampHash: _hashExtensionDillStamps(extensionsDir),
      localPluginPubspecsHash: _hashLocalPluginPubspecs(
        project,
        packageConfigFile,
        packageConfigBytes,
      ),
      packageConfigHash: packageConfigBytes == null
          ? null
          : sha256.convert(packageConfigBytes).toString(),
      pluginsDependenciesHash: _hashFileIfExists(project.flutterPluginsDependenciesFile),
    );
  }

  static String _encodeExtensionPluginsStamp(
    FlutterProject project, {
    required List<ExtensionPluginPlatform> declaredPlatforms,
    required _StampFileHashes fileHashes,
    required bool releaseMode,
  }) {
    final List<ExtensionPluginPlatform> sortedPlatforms = declaredPlatforms.sorted(
      _comparePluginPlatforms,
    );
    final existingRunnerDirectories = <String>[
      for (final ExtensionPluginPlatform platform in sortedPlatforms)
        if (platform.runnerDirectory case final String runnerDir
            when _resolveRunnerDirectory(project.directory, runnerDir).existsSync())
          runnerDir,
    ]..sort();
    return json.encode(<String, Object?>{
      _kStampDeclaredPlatformsKey: <Map<String, Object?>>[
        for (final ExtensionPluginPlatform platform in sortedPlatforms) platform.toMap(),
      ],
      _kStampDillStampHashKey: fileHashes.dillStampHash,
      _kStampExistingRunnerDirectoriesKey: existingRunnerDirectories,
      _kStampLocalPluginPubspecsHashKey: fileHashes.localPluginPubspecsHash,
      _kStampPackageConfigHashKey: fileHashes.packageConfigHash,
      _kStampPluginsDependenciesHashKey: fileHashes.pluginsDependenciesHash,
      _kStampReleaseModeKey: releaseMode,
    });
  }

  static String? _hashExtensionDillStamps(Directory extensionsDir) {
    if (!extensionsDir.existsSync()) {
      return null;
    }
    final FileSystem fileSystem = extensionsDir.fileSystem;
    final List<File> stampFiles;
    try {
      stampFiles = <File>[
        for (final FileSystemEntity entity in extensionsDir.listSync(
          recursive: true,
          followLinks: false,
        ))
          if (entity is File && entity.path.endsWith(_kDillStampFileSuffix)) entity,
      ];
    } on FileSystemException {
      return null;
    }
    final unsorted = <String, String>{
      for (final File stampFile in stampFiles)
        if (_hashFileIfExists(stampFile) case final String hash)
          fileSystem.path
                  .split(fileSystem.path.relative(stampFile.path, from: extensionsDir.path))
                  .join('/'):
              hash,
    };
    if (unsorted.isEmpty) {
      return null;
    }
    final entries = <String>[
      for (final String path in unsorted.keys.sorted()) '$path:${unsorted[path]!}',
    ];
    return sha256.convert(utf8.encode(entries.join('\n'))).toString();
  }

  static String? _hashLocalPluginPubspecs(
    FlutterProject project,
    File packageConfigFile,
    Uint8List? packageConfigBytes,
  ) {
    if (packageConfigBytes == null) {
      return null;
    }
    final PackageConfig parsedConfig;
    try {
      parsedConfig = PackageConfig.parseBytes(packageConfigBytes, packageConfigFile.absolute.uri);
    } on FormatException {
      return null;
    } on PackageConfigError {
      return null;
    }
    final FileSystem fileSystem = project.directory.fileSystem;
    final String rootDirPath = fileSystem.path.normalize(project.directory.absolute.path);
    final List<Package> sortedPackages = parsedConfig.packages.sortedBy(
      (Package package) => package.name,
    );
    final entries = <String>[];
    for (final package in sortedPackages) {
      final Uri rootUri = package.root;
      if (!rootUri.isScheme('file') || _isPubCacheUri(rootUri)) {
        continue;
      }
      final Directory packageDir = fileSystem.directory(rootUri);
      if (fileSystem.path.equals(
        fileSystem.path.normalize(packageDir.absolute.path),
        rootDirPath,
      )) {
        continue;
      }
      final File pubspecFile = packageDir.childFile(_kPubspecFileName);
      if (_hashFileIfExists(pubspecFile) case final String pubspecHash) {
        entries.add('${package.name}:$pubspecHash');
      }
    }
    if (entries.isEmpty) {
      return null;
    }
    return sha256.convert(utf8.encode(entries.join('\n'))).toString();
  }

  static bool _isPubCacheUri(Uri rootUri) {
    final List<String> segments = rootUri.pathSegments;
    for (var i = 0; i < segments.length; i++) {
      final String segment = segments[i];
      if (segment == _kPubCacheDirName || segment == _kPubCacheAltDirName) {
        return true;
      }
      if (segment.toLowerCase() == _kWindowsPubDirName &&
          i + 1 < segments.length &&
          segments[i + 1].toLowerCase() == _kWindowsCacheDirName) {
        return true;
      }
    }
    return false;
  }

  static Directory _resolveRunnerDirectory(Directory projectDirectory, String runnerDir) {
    final FileSystem fileSystem = projectDirectory.fileSystem;
    return fileSystem.directory(
      fileSystem.path.joinAll(<String>[projectDirectory.path, ...runnerDir.split('/')]),
    );
  }

  static Uint8List? _readFileBytesIfExists(File file) {
    if (!file.existsSync()) {
      return null;
    }
    try {
      return file.readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }

  static String? _hashFileIfExists(File file) {
    final Uint8List? bytes = _readFileBytesIfExists(file);
    return bytes == null ? null : sha256.convert(bytes).toString();
  }
}
