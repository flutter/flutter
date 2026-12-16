// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import '../base/common.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../features.dart';
import '../template.dart' show kAllCreatePlatforms;
import 'extension_discovery.dart';
import 'extension_manager.dart';

/// Manages querying platform templates from extension isolates.
///
/// Interacts with active [ExtensionConnection]s to discover custom platform
/// identifiers, resolve [ExtensionPlatformTemplate] descriptors and local
/// template directories on the host, and generate platform template parameters
/// over the extension protocol RPC.
base class ExtensionTemplateManager {
  /// Creates an [ExtensionTemplateManager].
  ExtensionTemplateManager({
    required this._extensionManager,
    required this._featureFlags,
    required this._fileSystem,
    required this._flutterRoot,
    required this._logger,
  });

  final ExtensionManager _extensionManager;
  final FeatureFlags _featureFlags;
  final FileSystem _fileSystem;
  final String _flutterRoot;
  final Logger _logger;

  Map<ExtensionTemplateType, Set<String>>? _cachedPlatforms;
  int _cachedGeneration = -1;
  Future<void>? _loadFuture;
  final _platformOwners = <String, ExtensionConnection>{};

  /// Cached custom platform identifiers for [templateType].
  Set<String> cachedPlatforms(ExtensionTemplateType templateType) =>
      _cachedPlatforms?[templateType] ?? const <String>{};

  /// Retrieves custom platform identifiers for [templateType] by routing
  /// `template.getSupportedPlatforms` to active tool extensions.
  ///
  /// Results are cached after the first call and refreshed if additional
  /// extension connections are registered.
  Future<Set<String>> getSupportedPlatforms(ExtensionTemplateType templateType) async {
    if (!_featureFlags.isToolExtensionsEnabled) {
      return const <String>{};
    }
    await _ensureSupportedPlatformsLoaded();
    return cachedPlatforms(templateType);
  }

  Future<void> _ensureSupportedPlatformsLoaded() async {
    await _extensionManager.ensureInitialized(
      requiredServices: const <String>{TemplateService.serviceNamespace},
    );
    // Run at most one load at a time so an older RPC response cannot overwrite
    // a newer connectionGeneration, and loop to reload if connections change
    // while a load is in flight.
    while (_cachedPlatforms == null ||
        _extensionManager.connectionGeneration != _cachedGeneration) {
      final Future<void> load = _loadFuture ??= _loadSupportedPlatforms().whenComplete(() {
        _loadFuture = null;
      });
      await load;
    }
  }

  Future<void> _loadSupportedPlatforms() async {
    final int generation = _extensionManager.connectionGeneration;
    final connections = <ExtensionConnection>[
      for (final ExtensionConnection connection in _extensionManager.connections)
        if (connection.capabilities.services.contains(TemplateService.serviceNamespace)) connection,
    ];

    final platformsByType = <ExtensionTemplateType, Set<String>>{
      for (final ExtensionTemplateType type in ExtensionTemplateType.values) type: <String>{},
    };

    final List<(ExtensionConnection, Object?)?> results = await Future.wait(
      connections.map((ExtensionConnection connection) async {
        try {
          return (
            connection,
            await connection.sendRequest(TemplateService.getSupportedPlatformsMethod),
          );
        } on ToolExtensionException catch (e) {
          _logger.printWarning('Extension "${connection.extensionName}": ${e.message}');
          return null;
        } on Object catch (e) {
          _logger.printWarning(
            'Failed to get supported platforms from extension "${connection.extensionName}": $e',
          );
          return null;
        }
      }),
    );

    _platformOwners.clear();
    for (final (ExtensionConnection connection, Object? rpcResult) in results.nonNulls) {
      _collectSupportedPlatforms(
        connection: connection,
        rpcResult: rpcResult,
        platformsByType: platformsByType,
      );
    }

    _cachedPlatforms = <ExtensionTemplateType, Set<String>>{
      for (final MapEntry(:key, :value) in platformsByType.entries)
        key: Set<String>.unmodifiable(value),
    };
    _cachedGeneration = generation;
  }

  void _collectSupportedPlatforms({
    required ExtensionConnection connection,
    required Object? rpcResult,
    required Map<ExtensionTemplateType, Set<String>> platformsByType,
  }) {
    if (rpcResult is! Map<String, Object?>) {
      _logger.printWarning(
        'Extension "${connection.extensionName}" returned malformed '
        '"${TemplateService.getSupportedPlatformsMethod}" response: '
        'expected Map<String, Object?>, got ${rpcResult.runtimeType}.',
      );
      return;
    }
    for (final ExtensionTemplateType type in ExtensionTemplateType.values) {
      final Object? rawList = rpcResult[type.name];
      if (rawList == null) {
        continue;
      }
      if (rawList is! List<Object?>) {
        _logger.printWarning(
          'Extension "${connection.extensionName}" returned malformed '
          '"${type.name}" entry in "${TemplateService.getSupportedPlatformsMethod}": '
          'expected List, got ${rawList.runtimeType}.',
        );
        continue;
      }
      final Set<String> targetSet = platformsByType[type]!;
      for (final Object? entry in rawList) {
        if (entry is! String) {
          _logger.printWarning(
            'Extension "${connection.extensionName}" returned invalid ${type.name} '
            'platform identifier (${entry.runtimeType}). Ignoring entry.',
          );
          continue;
        }
        if (!DeviceService.isValidPlatformName(entry)) {
          _logger.printWarning(
            'Extension "${connection.extensionName}" returned invalid ${type.name} '
            'platform identifier "$entry". Ignoring entry.',
          );
          continue;
        }
        if (kAllCreatePlatforms.contains(entry)) {
          _logger.printWarning(
            'Extension "${connection.extensionName}" attempted to register ${type.name} '
            'platform template "$entry", which conflicts with a built-in Flutter platform. '
            'Ignoring extension template mapping.',
          );
          continue;
        }
        final ExtensionConnection? existingOwner = _platformOwners[entry];
        if (existingOwner != null && existingOwner != connection) {
          if (targetSet.contains(entry)) {
            _logger.printWarning(
              'Duplicate ${type.name} platform template "$entry" provided by extension '
              '"${connection.extensionName}" (already registered by extension '
              '"${existingOwner.extensionName}"). Ignoring subsequent template mapping.',
            );
          } else {
            _logger.printWarning(
              'Conflicting ${type.name} platform template "$entry" provided by extension '
              '"${connection.extensionName}" (platform already registered by extension '
              '"${existingOwner.extensionName}"). Ignoring subsequent template mapping.',
            );
          }
        } else {
          targetSet.add(entry);
          _platformOwners[entry] = connection;
        }
      }
    }
  }

  Future<(ExtensionConnection, Object?)?> _sendPlatformTemplateRequest({
    required String action,
    required String method,
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    if (!_featureFlags.isToolExtensionsEnabled) {
      return null;
    }
    await _ensureSupportedPlatformsLoaded();

    final ExtensionConnection? owner = _platformOwners[platform];
    if (owner == null || !cachedPlatforms(templateType).contains(platform)) {
      return null;
    }

    try {
      final Object? result = await owner.sendRequest(
        method,
        params: <String, Object?>{
          TemplateService.platformParam: platform,
          TemplateService.templateTypeParam: templateType.name,
          TemplateService.toolParametersParam: toolParameters,
        },
      );
      return (owner, result);
    } on ToolExtensionException catch (e) {
      throwToolExit(e.message);
    } on Object catch (e) {
      throwToolExit(
        'Failed to $action from extension "${owner.extensionName}" for platform "$platform": $e',
      );
    }
  }

  /// Resolves the [ExtensionPlatformTemplate] descriptor for [platform] and
  /// [templateType] over RPC.
  Future<ExtensionPlatformTemplate?> resolvePlatformTemplate({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    final (ExtensionConnection, Object?)? response = await _sendPlatformTemplateRequest(
      action: 'resolve platform template',
      method: TemplateService.resolvePlatformTemplateMethod,
      platform: platform,
      templateType: templateType,
      toolParameters: toolParameters,
    );
    if (response == null) {
      return null;
    }
    final (ExtensionConnection owner, Object? result) = response;
    if (result == null) {
      return null;
    }
    if (result is! Map<String, Object?>) {
      throwToolExit(
        'Invalid platform template descriptor from extension "${owner.extensionName}" '
        'for platform "$platform": expected Map<String, Object?>?, got ${result.runtimeType}.',
      );
    }
    try {
      return ExtensionPlatformTemplate.fromJson(result);
    } on FormatException catch (e) {
      throwToolExit(
        'Invalid platform template descriptor from extension "${owner.extensionName}" '
        'for platform "$platform": ${e.message}',
      );
    }
  }

  /// Resolves a [template]'s `package:` URI to a local directory.
  ///
  /// Supports `package:flutter_tools/` and discovered project extension package URIs.
  Directory resolveTemplateDirectory(ExtensionPlatformTemplate template) {
    final List<String> segments = template.templateUri.pathSegments;
    final String packageName = segments.first;
    final String packageLibPath;
    if (packageName == 'flutter_tools') {
      packageLibPath = _fileSystem.path.join(_flutterRoot, 'packages', 'flutter_tools', 'lib');
    } else if (_extensionManager.discoveredExtension(packageName) case final ext?) {
      packageLibPath = _fileSystem.directory(ext.packageUri).absolute.path;
    } else {
      throw ArgumentError.value(
        template.templateUri,
        'template',
        'Unsupported template package: "$packageName".',
      );
    }
    final String normalizedLibPath = _fileSystem.path.normalize(packageLibPath);
    final String resolvedPath = _fileSystem.path.normalize(
      _fileSystem.path.joinAll(<String>[normalizedLibPath, ...segments.skip(1)]),
    );
    // Defense in depth; ExtensionPlatformTemplate already rejects traversal segments.
    if (!_fileSystem.path.isWithin(normalizedLibPath, resolvedPath)) {
      throw ArgumentError.value(
        template.templateUri,
        'template',
        'Template URI escapes package lib directory: "${template.templateUri}".',
      );
    }
    return _fileSystem.directory(resolvedPath);
  }

  /// Requests platform template parameter generation over extension protocol RPC.
  ///
  /// Delegates parameter generation for [platform] and [templateType] to the
  /// active tool extension that provides platform support for [platform],
  /// passing the host's [toolParameters]. Returns [toolParameters] unchanged if
  /// tool extensions are disabled or no extension supports [platform] for
  /// [templateType]. Throws a [ToolExit] if the extension fails or returns an
  /// invalid response.
  Future<Map<String, Object?>> generatePlatformTemplateParameters({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    final (ExtensionConnection, Object?)? response = await _sendPlatformTemplateRequest(
      action: 'generate platform template parameters',
      method: TemplateService.generatePlatformTemplateParametersMethod,
      platform: platform,
      templateType: templateType,
      toolParameters: toolParameters,
    );
    if (response == null) {
      return toolParameters;
    }
    final (ExtensionConnection owner, Object? result) = response;
    if (result is! Map<String, Object?>) {
      throwToolExit(
        'Invalid platform template parameters from extension "${owner.extensionName}" '
        'for platform "$platform": expected Map<String, Object?>, got ${result.runtimeType}.',
      );
    }
    return result;
  }
}
