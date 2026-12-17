// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'extension_build_manager.dart';
library;

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as json_rpc_error;
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:package_config/package_config.dart';

import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../convert.dart';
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

/// Coordinates pre-build native plugin injection and stamp caching for tool
/// extensions on behalf of [ExtensionBuildManager].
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
  static const _kStampDeclaredPlatformsKey = 'declaredPlatforms';

  /// Deletes `.dart_tool/flutter_build/extension_plugins.stamp` under
  /// [projectDir] if present (for example, when `flutter create --overwrite`
  /// re-scaffolds platform runner directories).
  static void deletePluginsStamp(Directory projectDir, {Logger? logger}) {
    final File stampFile = _pluginsStampFile(projectDir);
    try {
      ErrorHandlingFileSystem.noExitOnFailure(() {
        ErrorHandlingFileSystem.deleteIfExists(stampFile);
      });
    } on FileSystemException catch (e) {
      logger?.printTrace('Failed to delete extension plugins stamp at ${stampFile.path}: $e');
    }
  }

  static File _pluginsStampFile(Directory projectDir) => projectDir
      .childDirectory('.dart_tool')
      .childDirectory('flutter_build')
      .childFile('extension_plugins.stamp');

  void _logWarning(String action, Object error) {
    final Object detail = error is ToolExtensionException ? error.message : error;
    _logger.printWarning('$action: $detail');
  }

  Future<(List<_ResolvedPluginPlatform>, bool)> _fetchPluginPlatforms() async {
    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logWarning('Failed to initialize tool extensions for plugin injection', e);
      return (const <_ResolvedPluginPlatform>[], true);
    }

    final List<ExtensionConnection> connections = _extensionManager.connections
        .where(
          (ExtensionConnection connection) =>
              connection.capabilities.services.contains(BuildService.serviceNamespace),
        )
        .sortedBy((ExtensionConnection c) => c.extensionName);

    final List<(ExtensionConnection, List<ExtensionPluginPlatform>, bool)> responses =
        await Future.wait(
          connections.map((ExtensionConnection connection) async {
            try {
              final Object? result = await connection.sendRequest(
                BuildService.getPluginPlatformsMethod,
              );
              return (connection, ExtensionPluginPlatform.listFromJson(result), false);
            } on Object catch (e) {
              if (e is RpcException && e.code == json_rpc_error.METHOD_NOT_FOUND) {
                _logger.printTrace(
                  'Extension "${connection.extensionName}" does not implement '
                  '"${BuildService.getPluginPlatformsMethod}".',
                );
                return (connection, const <ExtensionPluginPlatform>[], false);
              }
              _logWarning(
                'Failed to query plugin platforms from extension "${connection.extensionName}"',
                e,
              );
              return (connection, const <ExtensionPluginPlatform>[], true);
            }
          }),
        );

    var hadErrors = false;
    final claimedRunnerDirectories = <String, _ResolvedPluginPlatform>{};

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
        final _ResolvedPluginPlatform? overlap = claimedRunnerDirectories.entries
            .firstWhereOrNull(
              (MapEntry<String, _ResolvedPluginPlatform> e) =>
                  normalizedRunnerDir == e.key ||
                  normalizedRunnerDir.startsWith('${e.key}/') ||
                  e.key.startsWith('$normalizedRunnerDir/'),
            )
            ?.value;
        if (overlap != null) {
          _logger.printWarning(
            'Skipping plugin platform "${platform.key}" from extension '
            '"${connection.extensionName}": runner directory "$runnerDir" overlaps with '
            '"${overlap.runnerDirectory}" claimed by extension "${overlap.connection.extensionName}".',
          );
          continue;
        }
        claimedRunnerDirectories[normalizedRunnerDir] = (
          connection: connection,
          platform: platform,
          runnerDirectory: runnerDir,
        );
      }
    }

    return (claimedRunnerDirectories.values.toList(), hadErrors);
  }

  /// Invokes `BuildService.injectPlugins` for each extension-declared platform
  /// whose runner directory exists under [project] when stamp inputs have
  /// changed relative to `.dart_tool/flutter_build/extension_plugins.stamp`.
  ///
  /// Initialization, discovery, or RPC failures log a warning and delete/skip
  /// writing `extension_plugins.stamp` so subsequent runs retry without
  /// blocking `pub get` or `create`.
  Future<void> injectPlugins(
    FlutterProject project, {
    PackageConfig? packageConfig,
    PackageGraph? packageGraph,
    PubspecCache? pubspecCache,
    bool releaseMode = false,
  }) async {
    // Return before touching or clearing any existing stamp when extensions are
    // disabled or already disposed.
    if (!_featureFlags.isToolExtensionsEnabled ||
        _extensionManager.isDisabled ||
        _extensionManager.isDisposed ||
        !project.pubspecFile.existsSync()) {
      return;
    }

    final File stampFile = _pluginsStampFile(project.directory);
    try {
      final String? rawStamp = ErrorHandlingFileSystem.noExitOnFailure(
        () => stampFile.existsSync() ? stampFile.readAsStringSync() : null,
      );
      if (rawStamp != null) {
        final Object? decoded = json.decode(rawStamp);
        if (decoded is Map<String, Object?>) {
          final List<ExtensionPluginPlatform> storedPlatforms =
              ExtensionPluginPlatform.listFromJson(decoded[_kStampDeclaredPlatformsKey]);
          final List<ExtensionPluginInjectionContext> contexts = await _buildInjectionContexts(
            project,
            storedPlatforms,
            packageConfig: packageConfig,
            packageGraph: packageGraph,
            pubspecCache: pubspecCache,
            releaseMode: releaseMode,
          );
          if (rawStamp ==
              _encodeStamp(project, contexts: contexts, declaredPlatforms: storedPlatforms)) {
            return;
          }
        }
      }
    } on FileSystemException {
      // Unreadable stamp; fall through to the cold path.
    } on FormatException {
      // Malformed stamp JSON; fall through to the cold path.
    }

    // Clear any stale stamp before fetching or invoking RPCs so a failed or
    // interrupted run retries cleanly instead of leaving a stale entry behind.
    deletePluginsStamp(project.directory, logger: _logger);

    final (List<_ResolvedPluginPlatform> platforms, bool fetchHadErrors) =
        await _fetchPluginPlatforms();
    var hadErrors = fetchHadErrors;
    final declaredPlatforms = <ExtensionPluginPlatform>[
      for (final entry in platforms) entry.platform,
    ];
    final List<ExtensionPluginInjectionContext> contexts = await _buildInjectionContexts(
      project,
      declaredPlatforms,
      packageConfig: packageConfig,
      packageGraph: packageGraph,
      pubspecCache: pubspecCache,
      releaseMode: releaseMode,
    );

    if (contexts.isNotEmpty) {
      final connectionsByRunnerUri = <Uri, ExtensionConnection>{
        for (final entry in platforms)
          _resolveRunnerDirectory(project.directory, entry.runnerDirectory).absolute.uri:
              entry.connection,
      };
      for (final context in contexts) {
        final ExtensionConnection connection = connectionsByRunnerUri[context.runnerDirectory]!;
        try {
          await connection.sendRequest(
            BuildService.injectPluginsMethod,
            params: context.toMap(),
            // Plugin injection may run native code generators or build-file
            // tools with unbounded duration.
            timeout: null,
          );
        } on Object catch (e) {
          _logWarning(
            'Failed to inject "${context.pluginPlatformKey}" plugins via extension '
            '"${connection.extensionName}"',
            e,
          );
          hadErrors = true;
        }
      }
    }

    if (hadErrors || _extensionManager.isDisabled || _extensionManager.isDisposed) {
      return;
    }

    final String stamp = _encodeStamp(
      project,
      contexts: contexts,
      declaredPlatforms: declaredPlatforms,
    );
    try {
      ErrorHandlingFileSystem.noExitOnFailure(() {
        stampFile.parent.createSync(recursive: true);
        stampFile.writeAsStringSync(stamp, flush: true);
      });
    } on FileSystemException catch (e) {
      _logger.printTrace('Failed to write extension plugins stamp at ${stampFile.path}: $e');
    }
  }

  Future<List<ExtensionPluginInjectionContext>> _buildInjectionContexts(
    FlutterProject project,
    List<ExtensionPluginPlatform> declaredPlatforms, {
    required bool releaseMode,
    PackageConfig? packageConfig,
    PackageGraph? packageGraph,
    PubspecCache? pubspecCache,
  }) async {
    final matchingPlatforms = <(ExtensionPluginPlatform, Directory)>[];
    for (final platform in declaredPlatforms) {
      final String? runnerDir = platform.runnerDirectory;
      if (runnerDir == null) {
        continue;
      }
      final Directory dir = _resolveRunnerDirectory(project.directory, runnerDir);
      if (dir.existsSync()) {
        matchingPlatforms.add((platform, dir));
      }
    }
    if (matchingPlatforms.isEmpty) {
      return const <ExtensionPluginInjectionContext>[];
    }

    final neededKeys = <String>{
      for (final (ExtensionPluginPlatform platform, _) in matchingPlatforms) platform.key,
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

    return <ExtensionPluginInjectionContext>[
      for (final (ExtensionPluginPlatform platform, Directory runnerDir) in matchingPlatforms)
        ExtensionPluginInjectionContext(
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
        ),
    ];
  }

  // `package_config.json` and `frameworkRevision` invalidate on dependency or
  // SDK upgrades.
  // TODO(bkonyi): Validate local extension source changes with ExtensionKernelCompiler, https://github.com/flutter/flutter/issues/190755.
  String _encodeStamp(
    FlutterProject project, {
    required List<ExtensionPluginInjectionContext> contexts,
    required List<ExtensionPluginPlatform> declaredPlatforms,
  }) {
    String? packageConfigHash;
    try {
      final Uint8List? bytes = ErrorHandlingFileSystem.noExitOnFailure(() {
        final File file = project.packageConfig;
        return file.existsSync() ? file.readAsBytesSync() : null;
      });
      if (bytes != null) {
        packageConfigHash = sha256.convert(bytes).toString();
      }
    } on FileSystemException {
      packageConfigHash = null;
    }
    final serializedContexts = <Map<String, Object?>>[
      for (final context in contexts) context.toMap(),
    ];
    return json.encode(<String, Object?>{
      'contextsHash': sha256.convert(utf8.encode(json.encode(serializedContexts))).toString(),
      _kStampDeclaredPlatformsKey: <Map<String, Object?>>[
        for (final platform in declaredPlatforms) platform.toMap(),
      ],
      'frameworkRevision': _extensionManager.frameworkRevision,
      'packageConfigHash': packageConfigHash,
    });
  }

  static Directory _resolveRunnerDirectory(Directory projectDirectory, String runnerDir) {
    final FileSystem fileSystem = projectDirectory.fileSystem;
    return fileSystem.directory(
      fileSystem.path.joinAll(<String>[projectDirectory.path, ...runnerDir.split('/')]),
    );
  }
}
