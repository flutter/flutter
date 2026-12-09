// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'extension_build_manager.dart';
library;

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:convert/convert.dart' show AccumulatorSink;
import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as json_rpc_error;
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:package_config/package_config.dart';

import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../convert.dart';
import '../dart/package_map.dart';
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
  static const _kDillStampFileSuffix = '.dill.stamp';
  static const _kDotDartToolDirName = '.dart_tool';
  static const _kExtensionPluginsStampFileName = 'extension_plugins.stamp';
  static const _kExtensionsDirName = 'extensions';
  static const _kFlutterBuildDirName = 'flutter_build';
  static const _kFlutterToolsDirName = 'flutter_tools';
  static const _kNewlineBytes = <int>[0x0A];
  static const _kPackageConfigFileName = 'package_config.json';
  static const _kPubCacheExtraDataKey = 'pubCache';
  static const _kPubspecFileName = 'pubspec.yaml';
  static const _kStampDeclaredPlatformsKey = 'declaredPlatforms';
  static const _kStampDillStampHashKey = 'dillStampHash';
  static const _kStampExistingRunnerDirectoriesKey = 'existingRunnerDirectories';
  static const _kStampLocalPluginPubspecsHashKey = 'localPluginPubspecsHash';
  static const _kStampPackageConfigHashKey = 'packageConfigHash';
  static const _kStampPluginsDependenciesHashKey = 'pluginsDependenciesHash';
  static const _kStampProjectPubspecHashKey = 'projectPubspecHash';
  static const _kStampReleaseModeKey = 'releaseMode';

  /// Deletes `.dart_tool/flutter_build/extension_plugins.stamp` under
  /// [projectDir] if present (for example, when `flutter create --overwrite`
  /// re-scaffolds platform runner directories).
  static void deletePluginsStamp(Directory projectDir) {
    ErrorHandlingFileSystem.deleteIfExists(_pluginsStampFile(projectDir));
  }

  static File _pluginsStampFile(Directory projectDir) => projectDir
      .childDirectory(_kDotDartToolDirName)
      .childDirectory(_kFlutterBuildDirName)
      .childFile(_kExtensionPluginsStampFileName);

  static bool _runnerPathsOverlap(String a, String b) =>
      a == b || a.startsWith('$b/') || b.startsWith('$a/');

  Future<(List<_ResolvedPluginPlatform>, bool)> _fetchPluginPlatforms() async {
    try {
      await _extensionManager.ensureInitialized();
    } on Object catch (e) {
      _logger.printWarning('Failed to initialize tool extensions for plugin injection: $e');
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
            } on FormatException catch (e) {
              _logger.printWarning(
                'Invalid plugin platforms response from extension '
                '"${connection.extensionName}": ${e.message}',
              );
              return (connection, const <ExtensionPluginPlatform>[], true);
            } on RpcException catch (e) {
              if (e.code == json_rpc_error.METHOD_NOT_FOUND) {
                _logger.printTrace(
                  'Extension "${connection.extensionName}" does not implement '
                  '"${BuildService.getPluginPlatformsMethod}".',
                );
                return (connection, const <ExtensionPluginPlatform>[], false);
              }
              _logger.printWarning(
                'Failed to query plugin platforms from extension '
                '"${connection.extensionName}": $e',
              );
              return (connection, const <ExtensionPluginPlatform>[], true);
            } on ToolExtensionException catch (e) {
              _logger.printWarning(
                'Failed to query plugin platforms from extension '
                '"${connection.extensionName}": ${e.message}',
              );
              return (connection, const <ExtensionPluginPlatform>[], true);
            } on Object catch (e) {
              _logger.printWarning(
                'Failed to query plugin platforms from extension '
                '"${connection.extensionName}": $e',
              );
              return (connection, const <ExtensionPluginPlatform>[], true);
            }
          }),
        );

    var hadErrors = false;
    final claimedRunnerDirectories = <String, _ResolvedPluginPlatform>{};
    final platforms = <_ResolvedPluginPlatform>[];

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

    return (List<_ResolvedPluginPlatform>.unmodifiable(platforms), hadErrors);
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
    if (!_featureFlags.isToolExtensionsEnabled ||
        _extensionManager.isDisabled ||
        _extensionManager.isDisposed ||
        !_existsBestEffort(project.pubspecFile)) {
      return;
    }

    final File stampFile = _pluginsStampFile(project.directory);
    if (_isStampUpToDate(project, releaseMode: releaseMode, stampFile: stampFile)) {
      return;
    }

    final (List<_ResolvedPluginPlatform> platforms, bool fetchHadErrors) =
        await _fetchPluginPlatforms();
    if (_extensionManager.isDisposed) {
      return;
    }
    var hadErrors = fetchHadErrors;

    final matchingPlatforms = <(_ResolvedPluginPlatform, Directory)>[
      for (final _ResolvedPluginPlatform entry in platforms)
        if (_resolveRunnerDirectory(project.directory, entry.runnerDirectory)
            case final Directory runnerDir when _existsBestEffort(runnerDir))
          (entry, runnerDir),
    ];

    if (matchingPlatforms.isNotEmpty) {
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

      // Delete any pre-existing stamp before invoking injection RPCs so a
      // failed or interrupted run never leaves a stale stamp matching reverted
      // inputs over partially rewritten runner files.
      _deleteStampBestEffort(stampFile);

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
          hadErrors = true;
        } on Object catch (e) {
          _logger.printWarning(
            'Failed to inject "${platform.key}" plugins via extension '
            '"${entry.connection.extensionName}": $e',
          );
          hadErrors = true;
        }
      }
    }

    if (hadErrors || _extensionManager.isDisposed) {
      _deleteStampBestEffort(stampFile);
      return;
    }

    final String stamp = _encodeExtensionPluginsStamp(
      project,
      declaredPlatforms: <ExtensionPluginPlatform>[
        for (final _ResolvedPluginPlatform entry in platforms) entry.platform,
      ],
      releaseMode: releaseMode,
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

  void _deleteStampBestEffort(File stampFile) {
    try {
      ErrorHandlingFileSystem.noExitOnFailure(() {
        ErrorHandlingFileSystem.deleteIfExists(stampFile);
      });
    } on FileSystemException catch (e) {
      _logger.printTrace('Failed to delete extension plugins stamp at ${stampFile.path}: $e');
    }
  }

  static bool _isStampUpToDate(
    FlutterProject project, {
    required bool releaseMode,
    required File stampFile,
  }) {
    final String? rawStamp;
    final Object? decoded;
    try {
      rawStamp = ErrorHandlingFileSystem.noExitOnFailure(() {
        if (!stampFile.existsSync()) {
          return null;
        }
        return stampFile.readAsStringSync();
      });
      if (rawStamp == null) {
        return false;
      }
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
    final String expectedStamp = _encodeExtensionPluginsStamp(
      project,
      declaredPlatforms: storedPlatforms,
      releaseMode: releaseMode,
    );
    return rawStamp == expectedStamp;
  }

  // Note: Warm-path validation checks `.dill.stamp`, `package_config.json`,
  // project `pubspec.yaml`, `.flutter-plugins-dependencies`, and local
  // non-pub-cache package `pubspec.yaml` files without spawning extension
  // isolates. Edits to a local path extension's Dart source invalidate this
  // stamp once its `.dill.stamp` updates (or `package_config.json` changes).
  static String _encodeExtensionPluginsStamp(
    FlutterProject project, {
    required List<ExtensionPluginPlatform> declaredPlatforms,
    required bool releaseMode,
  }) {
    File packageConfigFile;
    try {
      packageConfigFile = ErrorHandlingFileSystem.noExitOnFailure(
        () => findPackageConfigFileOrDefault(project.directory),
      );
    } on FileSystemException {
      packageConfigFile = project.directory
          .childDirectory(_kDotDartToolDirName)
          .childFile(_kPackageConfigFileName);
    }
    final Uint8List? packageConfigBytes = _readFileBytesIfExists(packageConfigFile);
    final Directory extensionsDir = packageConfigFile.parent
        .childDirectory(_kFlutterToolsDirName)
        .childDirectory(_kExtensionsDirName);
    final existingRunnerDirectories = <String>[
      for (final ExtensionPluginPlatform platform in declaredPlatforms)
        if (platform.runnerDirectory case final String runnerDir
            when _existsBestEffort(_resolveRunnerDirectory(project.directory, runnerDir)))
          runnerDir,
    ];
    return json.encode(<String, Object?>{
      _kStampDeclaredPlatformsKey: <Map<String, Object?>>[
        for (final ExtensionPluginPlatform platform in declaredPlatforms) platform.toMap(),
      ],
      _kStampDillStampHashKey: _hashExtensionDillStamps(extensionsDir),
      _kStampExistingRunnerDirectoriesKey: existingRunnerDirectories,
      _kStampLocalPluginPubspecsHashKey: _hashLocalPluginPubspecs(
        project,
        packageConfigFile,
        packageConfigBytes,
      ),
      _kStampPackageConfigHashKey: packageConfigBytes == null
          ? null
          : sha256.convert(packageConfigBytes).toString(),
      _kStampPluginsDependenciesHashKey: _hashFileIfExists(project.flutterPluginsDependenciesFile),
      _kStampProjectPubspecHashKey: _hashFileIfExists(project.pubspecFile),
      _kStampReleaseModeKey: releaseMode,
    });
  }

  static String? _hashExtensionDillStamps(Directory extensionsDir) {
    final List<({File file, String relPath})> stampEntries;
    try {
      stampEntries = ErrorHandlingFileSystem.noExitOnFailure(() {
        if (!extensionsDir.existsSync()) {
          return const <({File file, String relPath})>[];
        }
        final FileSystem fileSystem = extensionsDir.fileSystem;
        return <({File file, String relPath})>[
          for (final FileSystemEntity entity in extensionsDir.listSync(
            recursive: true,
            followLinks: false,
          ))
            if (entity is File && entity.path.endsWith(_kDillStampFileSuffix))
              (
                file: entity,
                relPath: fileSystem.path
                    .split(fileSystem.path.relative(entity.path, from: extensionsDir.path))
                    .join('/'),
              ),
        ];
      });
    } on FileSystemException {
      return null;
    }
    if (stampEntries.isEmpty) {
      return null;
    }
    final List<({File file, String relPath})> sortedEntries = stampEntries.sortedBy(
      (({File file, String relPath}) entry) => entry.relPath,
    );
    final digestSink = AccumulatorSink<Digest>();
    final ByteConversionSink hashSink = sha256.startChunkedConversion(digestSink);
    var hasEntries = false;
    for (final (:File file, :String relPath) in sortedEntries) {
      final Uint8List? bytes = _readFileBytesIfExists(file);
      if (bytes == null) {
        continue;
      }
      hasEntries = true;
      hashSink
        ..add(utf8.encode('$relPath:${bytes.length}\n'))
        ..add(bytes)
        ..add(_kNewlineBytes);
    }
    hashSink.close();
    return hasEntries ? digestSink.events.single.toString() : null;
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
    String? pubCachePath;
    if (parsedConfig.extraData case {_kPubCacheExtraDataKey: final String rawPubCache}) {
      final Uri? pubCacheUri = Uri.tryParse(rawPubCache);
      if (pubCacheUri != null && pubCacheUri.isScheme('file') && pubCacheUri.hasAbsolutePath) {
        pubCachePath = fileSystem.path.normalize(fileSystem.directory(pubCacheUri).absolute.path);
      }
    }
    final List<Package> sortedPackages = parsedConfig.packages.sortedBy(
      (Package package) => package.name,
    );
    final entries = <String>[];
    for (final package in sortedPackages) {
      final Uri rootUri = package.root;
      if (!rootUri.isScheme('file') || !rootUri.hasAbsolutePath) {
        continue;
      }
      final Directory packageDir = fileSystem.directory(rootUri);
      if (pubCachePath != null) {
        final String packagePath = fileSystem.path.normalize(packageDir.absolute.path);
        if (fileSystem.path.isWithin(pubCachePath, packagePath) ||
            fileSystem.path.equals(pubCachePath, packagePath)) {
          continue;
        }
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

  static Directory _resolveRunnerDirectory(Directory projectDirectory, String runnerDir) {
    final FileSystem fileSystem = projectDirectory.fileSystem;
    return fileSystem.directory(
      fileSystem.path.joinAll(<String>[projectDirectory.path, ...runnerDir.split('/')]),
    );
  }

  static bool _existsBestEffort(FileSystemEntity entity) {
    try {
      return ErrorHandlingFileSystem.noExitOnFailure(entity.existsSync);
    } on FileSystemException {
      return false;
    }
  }

  static Uint8List? _readFileBytesIfExists(File file) {
    try {
      return ErrorHandlingFileSystem.noExitOnFailure(() {
        if (!file.existsSync()) {
          return null;
        }
        return file.readAsBytesSync();
      });
    } on FileSystemException {
      return null;
    }
  }

  static String? _hashFileIfExists(File file) {
    final Uint8List? bytes = _readFileBytesIfExists(file);
    return bytes == null ? null : sha256.convert(bytes).toString();
  }
}
