// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

import '../base/config.dart';
import '../base/logger.dart';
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
    this._config,
  });

  final Config? _config;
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

  /// Returns the snapshot of extension-owned `flutter config` values for the
  /// extension that owns assemble target [targetName].
  Future<Map<String, Object?>> getAssembleTargetConfiguration(String targetName) async {
    await getAssembleTargets();
    final ExtensionConnection? connection = _assembleTargetToConnection[targetName];
    if (connection == null) {
      return const <String, Object?>{};
    }
    return _resolveExtensionConfiguration(connection);
  }

  // TODO(bkonyi): Replace with ExtensionConfiguration.resolveConfigurationValues
  // once https://github.com/flutter/flutter/pull/197249 lands.
  Future<List<T>> _fetchConfigurationList<T>(
    ExtensionConnection connection,
    String method,
    String entityName,
    T Function(Map<String, Object?>) fromJson,
  ) async {
    try {
      final Object? rawResult = await connection.sendRequest(method);
      if (rawResult is! List<Object?>) {
        throw ToolExtensionException(
          'Invalid $entityName response from extension "${connection.extensionName}": '
          'expected List, got ${rawResult.runtimeType}.',
        );
      }
      return <T>[
        for (final Object? element in rawResult)
          if (element case final Map<String, Object?> map)
            fromJson(map)
          else
            throw ToolExtensionException(
              'Invalid $entityName entry from extension "${connection.extensionName}": '
              'expected Map, got ${element.runtimeType}.',
            ),
      ];
    } on ToolExtensionException {
      rethrow;
    } on Object catch (e) {
      throw ToolExtensionException(
        'Failed to fetch $entityName from extension "${connection.extensionName}": $e',
      );
    }
  }

  Future<Map<String, Object?>> _resolveExtensionConfiguration(
    ExtensionConnection connection,
  ) async {
    if (!connection.capabilities.services.contains(ConfigurationExtension.serviceNamespace)) {
      return const <String, Object?>{};
    }
    final List<FeatureFlag> featureFlags = await _fetchConfigurationList<FeatureFlag>(
      connection,
      ConfigurationExtension.getFeatureFlagsMethod,
      'feature flags',
      FeatureFlag.fromJson,
    );
    final List<ConfigOption> configOptions = await _fetchConfigurationList<ConfigOption>(
      connection,
      ConfigurationExtension.getConfigurationsMethod,
      'config options',
      ConfigOption.fromJson,
    );
    final snapshot = <String, Object?>{};
    for (final FeatureFlag(:String name, :bool enabledByDefault) in featureFlags) {
      if (name.isEmpty) {
        continue;
      }
      final Object? persisted = _config?.getValue(name);
      snapshot[name] = persisted is bool ? persisted : enabledByDefault;
    }
    for (final ConfigOption(:String name, :String? value) in configOptions) {
      if (name.isEmpty) {
        continue;
      }
      final Object? persisted = _config?.getValue(name);
      if (persisted is String) {
        snapshot[name] = persisted;
      } else if (value != null) {
        snapshot[name] = value;
      }
    }
    return snapshot;
  }

  /// Triggers a custom `flutter build` target for [targetName] by routing to the
  /// owning extension, throwing a [ToolExtensionException] if the build fails.
  ///
  /// The owning extension's live `flutter config` snapshot is resolved by this
  /// manager and populated on the outgoing RPC payload.
  Future<ExtensionBuildResult> build({
    required ExtensionBuildContext context,
    required String targetName,
  }) async {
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
    final Map<String, Object?> resolvedConfiguration = await _resolveExtensionConfiguration(
      connection,
    );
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
