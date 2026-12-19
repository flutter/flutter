// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

import '../base/common.dart';
import '../base/logger.dart';
import '../build_info.dart'
    show kExtensionBuildTarget, kExtensionPluginPlatformKey, kTargetPlatform;
import '../features.dart';
import 'extension_discovery.dart';
import 'extension_manager.dart';

/// Parses a list of `KEY=VALUE` [dartDefines] strings into a map, splitting
/// on the first `=` character and ignoring empty entries or empty keys.
Map<String, String> parseExtensionDartDefines(List<String> dartDefines) {
  final result = <String, String>{};
  for (final define in dartDefines) {
    if (define.isEmpty) {
      continue;
    }
    final int separatorIndex = define.indexOf('=');
    if (separatorIndex == -1) {
      result[define] = '';
    } else if (separatorIndex > 0) {
      result[define.substring(0, separatorIndex)] = define.substring(separatorIndex + 1);
    }
  }
  return result;
}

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
  final _buildTargetToConnection = <String, ExtensionConnection>{};
  final _assembleTargetToConnection = <String, ExtensionConnection>{};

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
  /// [buildTargetName] without overwriting explicit CLI [defines].
  Future<Map<String, String>> resolveAssembleEnvironmentDefines(
    String buildTargetName,
    Map<String, String> defines,
  ) async {
    final List<ExtensionBuildTarget> buildTargets = await getBuildTargets();
    final ExtensionBuildTarget? matchedTarget = buildTargets
        .where((ExtensionBuildTarget target) => target.name == buildTargetName)
        .firstOrNull;
    if (matchedTarget == null) {
      throwToolExit(
        'Unknown extension build target "$buildTargetName" specified in "$kExtensionBuildTarget".',
      );
    }

    final ExtensionBuildTarget(:String? pluginPlatformKey, :Set<String> targetPlatforms) =
        matchedTarget;
    // ExtensionBuildTarget.targetPlatforms defines .first as the default target
    // platform (matching ExtensionBuildSubCommand).
    final String? targetPlatform = targetPlatforms.firstOrNull;
    return <String, String>{
      if (targetPlatform != null && (defines[kTargetPlatform]?.trim().isEmpty ?? true))
        kTargetPlatform: targetPlatform,
      if (pluginPlatformKey != null &&
          (defines[kExtensionPluginPlatformKey]?.trim().isEmpty ?? true))
        kExtensionPluginPlatformKey: pluginPlatformKey,
    };
  }

  /// Queries the active extension for Dart build and link hook configurations
  /// for [targetName] given the current build [context].
  ///
  /// Throws a [ToolExit] if tool extensions are disabled, no extension handles
  /// [targetName], the extension fails to resolve the configuration, or the
  /// response is malformed.
  Future<List<ExtensionNativeAssetsConfig>> resolveNativeAssetsConfig({
    required ExtensionBuildContext context,
    required String targetName,
  }) async {
    final ExtensionConnection connection;
    try {
      connection = await _resolveTargetConnection(
        codeSizeDirectory: context.codeSizeDirectory,
        connectionMap: _buildTargetToConnection,
        ensureTargetsLoaded: getBuildTargets,
        flutterRoot: context.flutterRoot,
        outputDir: context.outputDir,
        projectRoot: context.projectRoot,
        splitDebugInfo: context.splitDebugInfo,
        targetKind: 'build',
        targetName: targetName,
      );
    } on ToolExtensionException catch (e) {
      throwToolExit(
        'Failed to resolve native assets config for target "$targetName": ${e.message}',
      );
    }

    final Object? result;
    try {
      final Map<String, Object?> resolvedConfiguration = await _extensionManager
          .resolveConfigurationValues(connection);
      final Map<String, Object?> contextParams = context.toMap();
      if (resolvedConfiguration.isNotEmpty) {
        contextParams[ExtensionBuildContext.configurationKey] = resolvedConfiguration;
      }
      result = await _sendTargetRpc(
        connection: connection,
        contextParams: contextParams,
        rpcMethod: BuildService.resolveNativeAssetsConfigMethod,
        targetKind: 'build',
        targetName: targetName,
      );
    } on ToolExtensionException catch (e) {
      throwToolExit(
        'Failed to resolve native assets config from extension "${connection.extensionName}" '
        'for target "$targetName": ${e.message}',
      );
    }

    try {
      return ExtensionNativeAssetsConfig.listFromJson(result);
    } on FormatException catch (e) {
      throwToolExit(
        'Invalid native assets config response from extension "${connection.extensionName}" '
        'for target "$targetName": ${e.message}',
      );
    }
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

  /// Resolves extension-owned `flutter config` values for all extensions owning
  /// [targetNames] or their transitive extension target dependencies, keyed by
  /// extension name.
  Future<Map<String, Map<String, Object?>>> getAssembleConfigurations(
    Iterable<String> targetNames,
  ) async {
    final List<ExtensionAssembleTarget> targets = await getAssembleTargets();
    final targetsByName = <String, ExtensionAssembleTarget>{
      for (final target in targets) target.name: target,
    };
    final visitedTargets = <String>{};
    final connectionsByName = <String, ExtensionConnection>{};
    void visit(String targetName) {
      if (!visitedTargets.add(targetName)) {
        return;
      }
      final ExtensionAssembleTarget? target = targetsByName[targetName];
      if (target == null) {
        return;
      }
      if (_assembleTargetToConnection[targetName] case final connection?) {
        connectionsByName[connection.extensionName] = connection;
      }
      target.dependencies.forEach(visit);
    }

    targetNames.forEach(visit);
    final configs = <String, Map<String, Object?>>{};
    for (final MapEntry(key: String extensionName, value: ExtensionConnection connection)
        in connectionsByName.entries) {
      final Map<String, Object?> config = await _extensionManager.resolveConfigurationValues(
        connection,
      );
      if (config.isNotEmpty) {
        configs[extensionName] = config;
      }
    }
    return configs;
  }

  /// Triggers a custom `flutter build` target for [targetName] by routing to the
  /// owning extension, throwing a [ToolExtensionException] if the build fails.
  ///
  /// The owning extension's live `flutter config` snapshot is resolved by this
  /// manager and populated on the outgoing RPC payload; callers must leave
  /// [ExtensionBuildContext.configuration] empty.
  Future<ExtensionBuildResult> build({
    required ExtensionBuildContext context,
    required String targetName,
  }) async {
    assert(
      context.configuration.isEmpty,
      'ExtensionBuildManager.build populates configuration from the owning extension.',
    );
    final ExtensionConnection connection = await _resolveTargetConnection(
      codeSizeDirectory: context.codeSizeDirectory,
      connectionMap: _buildTargetToConnection,
      ensureTargetsLoaded: getBuildTargets,
      flutterRoot: context.flutterRoot,
      outputDir: context.outputDir,
      projectRoot: context.projectRoot,
      splitDebugInfo: context.splitDebugInfo,
      targetKind: 'build',
      targetName: targetName,
    );
    final Map<String, Object?> resolvedConfiguration = await _extensionManager
        .resolveConfigurationValues(connection);
    final Map<String, Object?> contextParams = context.toMap();
    if (resolvedConfiguration.isNotEmpty) {
      contextParams[ExtensionBuildContext.configurationKey] = resolvedConfiguration;
    }
    final Object? result = await _sendTargetRpc(
      connection: connection,
      contextParams: contextParams,
      rpcMethod: BuildService.buildMethod,
      targetKind: 'build',
      targetName: targetName,
    );
    if (result case final Map<String, Object?> resultMap) {
      try {
        return ExtensionBuildResult.fromJson(resultMap);
      } on FormatException catch (e) {
        throw ToolExtensionException(
          'Invalid build result from extension "${connection.extensionName}": ${e.message}',
        );
      }
    }
    throw ToolExtensionException(
      'Invalid build result from extension "${connection.extensionName}".',
    );
  }

  /// Triggers a custom `flutter assemble` target for [targetName] by routing to
  /// the owning extension, throwing a [ToolExtensionException] if the step fails.
  Future<void> assemble({
    required ExtensionAssembleContext context,
    required String targetName,
  }) async {
    final ExtensionConnection connection = await _resolveTargetConnection(
      buildDir: context.buildDir,
      codeSizeDirectory: context.codeSizeDirectory,
      connectionMap: _assembleTargetToConnection,
      ensureTargetsLoaded: getAssembleTargets,
      flutterRoot: context.flutterRoot,
      outputDir: context.outputDir,
      projectRoot: context.projectRoot,
      splitDebugInfo: context.splitDebugInfo,
      targetKind: 'assemble',
      targetName: targetName,
    );
    await _sendTargetRpc(
      connection: connection,
      contextParams: context.toMap(),
      rpcMethod: BuildService.assembleMethod,
      targetKind: 'assemble',
      targetName: targetName,
    );
  }

  static void _validateDirectoryUri(Uri uri, String name) {
    if (!uri.isValidDirectoryUri) {
      throw ArgumentError.value(
        uri,
        name,
        'Must be an absolute file:// directory URI ending with "/".',
      );
    }
  }

  Future<ExtensionConnection> _resolveTargetConnection({
    required Map<String, ExtensionConnection> connectionMap,
    required Future<void> Function() ensureTargetsLoaded,
    required Uri flutterRoot,
    required Uri outputDir,
    required Uri projectRoot,
    required String targetKind,
    required String targetName,
    Uri? buildDir,
    Uri? codeSizeDirectory,
    Uri? splitDebugInfo,
  }) async {
    if (buildDir != null) {
      _validateDirectoryUri(buildDir, 'buildDir');
    }
    _validateDirectoryUri(projectRoot, 'projectRoot');
    _validateDirectoryUri(outputDir, 'outputDir');
    _validateDirectoryUri(flutterRoot, 'flutterRoot');
    if (codeSizeDirectory != null) {
      _validateDirectoryUri(codeSizeDirectory, 'codeSizeDirectory');
    }
    if (splitDebugInfo != null) {
      _validateDirectoryUri(splitDebugInfo, 'splitDebugInfo');
    }
    if (!_featureFlags.isToolExtensionsEnabled) {
      throw const ToolExtensionException('Tool extensions are disabled.');
    }

    try {
      await _extensionManager.ensureInitialized();
    } on ToolExtensionException {
      rethrow;
    } on Object catch (e) {
      _logger.printTrace('Failed to initialize extension manager: $e');
      throw ToolExtensionException('Failed to initialize extension manager: $e');
    }

    await ensureTargetsLoaded();

    final ExtensionConnection? connection = connectionMap[targetName];
    if (connection == null) {
      throw ToolExtensionException('No extension found to handle $targetKind target $targetName.');
    }
    return connection;
  }

  Future<Object?> _sendTargetRpc({
    required ExtensionConnection connection,
    required Map<String, Object?> contextParams,
    required String rpcMethod,
    required String targetKind,
    required String targetName,
  }) async {
    try {
      return await connection.sendRequest(
        rpcMethod,
        params: <String, Object?>{BuildService.targetNameParam: targetName, ...contextParams},
        // TODO(bkonyi): Support heartbeat / liveness monitoring for long-running
        // RPCs, https://github.com/flutter/flutter/issues/193955.
        timeout: null,
      );
    } on ToolExtensionException {
      rethrow;
    } on Object catch (e) {
      _logger.printTrace('Failed to run $targetKind from extension: $e');
      throw ToolExtensionException(e.toString());
    }
  }
}

/// Provides access to [ExtensionBuildManager].
abstract interface class ExtensionBuildManagerProvider {
  ExtensionBuildManager get extensionBuildManager;
}
