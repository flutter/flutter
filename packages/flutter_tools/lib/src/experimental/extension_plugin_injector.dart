// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'extension_build_manager.dart';
library;

import 'package:collection/collection.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as json_rpc_error;
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:package_config/package_config.dart';

import '../base/file_system.dart';
import '../base/logger.dart';
import '../features.dart';
import '../flutter_plugins.dart';
import '../package_graph.dart';
import '../plugins.dart';
import '../project.dart';
import 'extension_discovery.dart';
import 'extension_manager.dart';

typedef _ResolvedPluginPlatform = ({
  ExtensionConnection connection,
  ExtensionPluginPlatform platform,
  String runnerDirectory,
});

/// Coordinates pre-build native plugin injection for tool extensions on behalf
/// of [ExtensionBuildManager].
final class ExtensionPluginInjector {
  ExtensionPluginInjector({
    required this._extensionManager,
    required this._featureFlags,
    required this._logger,
  });

  final ExtensionManager _extensionManager;
  final FeatureFlags _featureFlags;
  final Logger _logger;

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

  static bool _runnerPathsOverlap(String a, String b) =>
      a == b || a.startsWith('$b/') || b.startsWith('$a/');

  Future<List<_ResolvedPluginPlatform>> _fetchPluginPlatforms() async {
    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logger.printWarning('Failed to initialize tool extensions for plugin injection: $e');
      return const <_ResolvedPluginPlatform>[];
    }

    final List<ExtensionConnection> connections = _extensionManager.connections
        .where(
          (ExtensionConnection connection) =>
              connection.capabilities.services.contains(BuildService.serviceNamespace),
        )
        .sortedBy((ExtensionConnection c) => c.extensionName);

    final List<(ExtensionConnection, List<ExtensionPluginPlatform>)> responses = await Future.wait(
      connections.map((ExtensionConnection connection) async {
        try {
          final Object? result = await connection.sendRequest(
            BuildService.getPluginPlatformsMethod,
          );
          return (connection, ExtensionPluginPlatform.listFromJson(result));
        } on FormatException catch (e) {
          _logger.printWarning(
            'Invalid plugin platforms response from extension '
            '"${connection.extensionName}": ${e.message}',
          );
          return (connection, const <ExtensionPluginPlatform>[]);
        } on RpcException catch (e) {
          if (e.code == json_rpc_error.METHOD_NOT_FOUND) {
            _logger.printTrace(
              'Extension "${connection.extensionName}" does not implement '
              '"${BuildService.getPluginPlatformsMethod}".',
            );
          } else {
            _logger.printWarning(
              'Failed to query plugin platforms from extension '
              '"${connection.extensionName}": $e',
            );
          }
          return (connection, const <ExtensionPluginPlatform>[]);
        } on ToolExtensionException catch (e) {
          _logger.printWarning(
            'Failed to query plugin platforms from extension '
            '"${connection.extensionName}": ${e.message}',
          );
          return (connection, const <ExtensionPluginPlatform>[]);
        } on Object catch (e) {
          _logger.printWarning(
            'Failed to query plugin platforms from extension '
            '"${connection.extensionName}": $e',
          );
          return (connection, const <ExtensionPluginPlatform>[]);
        }
      }),
    );

    final claimedRunnerDirectories = <String, _ResolvedPluginPlatform>{};
    final platforms = <_ResolvedPluginPlatform>[];

    for (final (ExtensionConnection connection, List<ExtensionPluginPlatform> entries)
        in responses) {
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
        _ResolvedPluginPlatform? overlap;
        for (final MapEntry(
              key: String existingNormalizedDir,
              value: _ResolvedPluginPlatform existing,
            )
            in claimedRunnerDirectories.entries) {
          if (_runnerPathsOverlap(normalizedRunnerDir, existingNormalizedDir)) {
            overlap = existing;
            break;
          }
        }
        if (overlap != null) {
          _logger.printWarning(
            'Skipping plugin platform "${platform.key}" from extension '
            '"${connection.extensionName}": runner directory "$runnerDir" overlaps with '
            '"${overlap.runnerDirectory}" claimed by extension "${overlap.connection.extensionName}".',
          );
          continue;
        }
        final _ResolvedPluginPlatform resolved = (
          connection: connection,
          platform: platform,
          runnerDirectory: runnerDir,
        );
        claimedRunnerDirectories[normalizedRunnerDir] = resolved;
        platforms.add(resolved);
      }
    }

    platforms.sort((_ResolvedPluginPlatform a, _ResolvedPluginPlatform b) {
      final int dirComparison = a.runnerDirectory.compareTo(b.runnerDirectory);
      return dirComparison != 0 ? dirComparison : a.platform.key.compareTo(b.platform.key);
    });

    return List<_ResolvedPluginPlatform>.unmodifiable(platforms);
  }

  /// Invokes `BuildService.injectPlugins` for each extension-declared platform
  /// whose runner directory exists under [project].
  ///
  /// Initialization, discovery, or RPC failures log a warning so `pub get` and
  /// `create` still succeed.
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

    final List<_ResolvedPluginPlatform> platforms = await _fetchPluginPlatforms();
    final matchingPlatforms = <(_ResolvedPluginPlatform, Directory)>[
      for (final _ResolvedPluginPlatform entry in platforms)
        if (_resolveRunnerDirectory(project.directory, entry.runnerDirectory)
            case final Directory runnerDir when runnerDir.existsSync())
          (entry, runnerDir),
    ];
    if (matchingPlatforms.isEmpty) {
      return;
    }

    final neededKeys = <String>{
      for (final (_ResolvedPluginPlatform entry, _) in matchingPlatforms) entry.platform.key,
    };
    final List<Plugin> foundPlugins = await findPlugins(
      project,
      extraPlatformKeys: neededKeys,
      logger: _logger,
      packageConfig: packageConfig,
      packageGraph: packageGraph,
      pubspecCache: pubspecCache,
      throwOnError: false,
    );
    final ExtensionFlutterProject extensionProject = project.toExtensionProject();
    final FileSystem fileSystem = project.directory.fileSystem;
    final pluginsByPlatform = <String, List<ExtensionPlugin>>{};

    for (final (_ResolvedPluginPlatform entry, Directory runnerDir) in matchingPlatforms) {
      final ExtensionPluginPlatform platform = entry.platform;
      final context = ExtensionPluginInjectionContext(
        pluginPlatformKey: platform.key,
        plugins: pluginsByPlatform.putIfAbsent(
          platform.key,
          () => resolveExtensionPluginsForPlatform(
            foundPlugins,
            platform.key,
            fileSystem: fileSystem,
            includeDevDependencies: !releaseMode,
            logger: _logger,
          ),
        ),
        project: extensionProject,
        releaseMode: releaseMode,
        runnerDirectory: runnerDir.absolute.uri,
      );
      try {
        await entry.connection.sendRequest(
          BuildService.injectPluginsMethod,
          params: context.toMap(),
          // Plugin injection may run native code generators or build-file
          // tools with unbounded duration.
          timeout: null,
        );
      } on ToolExtensionException catch (e) {
        _logger.printWarning(
          'Failed to inject "${platform.key}" plugins via extension '
          '"${entry.connection.extensionName}": ${e.message}',
        );
      } on Object catch (e) {
        _logger.printWarning(
          'Failed to inject "${platform.key}" plugins via extension '
          '"${entry.connection.extensionName}": $e',
        );
      }
    }
  }

  static Directory _resolveRunnerDirectory(Directory projectDirectory, String runnerDir) {
    final FileSystem fileSystem = projectDirectory.fileSystem;
    return fileSystem.directory(
      fileSystem.path.joinAll(<String>[projectDirectory.path, ...runnerDir.split('/')]),
    );
  }
}
