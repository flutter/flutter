// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../build_system/targets/extension.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../features.dart';
import 'extension_discovery.dart';
import 'extension_manager.dart';

/// A resolved tool extension artifact on the host filesystem.
@immutable
final class ResolvedExtensionArtifact {
  const ResolvedExtensionArtifact({required this.path, this.downloaded = false, this.stampFile});

  /// Normalized local filesystem path to the cached or local artifact file or
  /// directory, passed to the extension in `resolvedArtifacts`.
  final String path;

  /// Whether this artifact was downloaded during the resolving call, rather
  /// than served from the local cache or a [LocalArtifactDependency].
  final bool downloaded;

  /// Optional stamp [File] used by `flutter assemble` to track staleness for
  /// directory-based artifacts without walking the entire directory tree (the
  /// `.sha256` completion marker for extracted remote `.zip` archives, or
  /// [LocalArtifactDependency.stampUri] when provided).
  final File? stampFile;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ResolvedExtensionArtifact &&
          other.path == path &&
          other.downloaded == downloaded &&
          other.stampFile?.path == stampFile?.path);

  @override
  int get hashCode => Object.hash(path, downloaded, stampFile?.path);

  @override
  String toString() =>
      'ResolvedExtensionArtifact(path: $path, downloaded: $downloaded, stampFile: ${stampFile?.path})';
}

/// Manages querying, downloading, and verifying custom artifacts required by
/// tool extensions in a shared content-addressed cache.
class ExtensionArtifactManager {
  ExtensionArtifactManager({
    required this._extensionManager,
    required this._featureFlags,
    required this._toolContext,
    @visibleForTesting this._cacheDir,
    HttpClientFactory? httpClientFactory,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const String _dartDataHomeEnvKey = 'DART_DATA_HOME';
  static const String _localAppDataEnvKey = 'LOCALAPPDATA';
  static const String _userProfileEnvKey = 'USERPROFILE';
  static const String _homeEnvKey = 'HOME';
  static const String _extensionsCacheDirName = 'flutter_tool_extensions';
  static const String _hiddenExtensionsCacheDirName = '.flutter_tool_extensions';
  static const String _artifactsCacheSubdirName = 'artifacts';
  static const String _defaultEngineVersion = 'unknown';
  static const String _extractedDirName = 'extracted';
  static const String _sha256StampSuffix = '.sha256';
  static const String _lockFileSuffix = '.lock';
  static const int _ownerExecuteModeBit = 0x40; // POSIX 0100 (u+x)

  final ExtensionManager _extensionManager;
  final FeatureFlags _featureFlags;
  final ToolContext _toolContext;
  final Directory? _cacheDir;
  final HttpClientFactory _httpClientFactory;
  HttpClient? _httpClient;

  HttpClient _getHttpClient() => _httpClient ??= _httpClientFactory();

  /// Closes the lazily created [HttpClient], if one was instantiated.
  void dispose() {
    _httpClient?.close();
    _httpClient = null;
  }

  /// Tracks in-flight download futures keyed by destination path
  /// (`<cacheDir>/<extensionName>/<sha256>/<artifactName>`) to deduplicate
  /// concurrent artifact requests within the same process.
  final _inFlightDownloads = <String, Future<ResolvedExtensionArtifact>>{};

  /// The current Flutter content-aware engine hash from the tool cache
  /// (`Cache.engineRevision`, matching `engineContentHash` in
  /// `flutter --version --machine`), or [_defaultEngineVersion] (`'unknown'`)
  /// when the revision is empty.
  String get _engineVersion {
    final String revision = _toolContext.cache.engineRevision.trim();
    return revision.isNotEmpty ? revision : _defaultEngineVersion;
  }

  /// The current Flutter engine Git commit SHA from
  /// `FlutterVersion.engineRevision` (matching `engineRevision` in
  /// `flutter --version --machine`), or `null` when unavailable or empty.
  String? get _engineGitRevision {
    final String revision = _toolContext.flutterVersion.engineRevision.trim();
    return revision.isNotEmpty ? revision : null;
  }

  /// Returns the root shared content-addressed cache directory for tool extension artifacts.
  ///
  /// Resolution order:
  /// 1. Explicit `cacheDir` constructor override (used for hermetic testing).
  /// 2. `$DART_DATA_HOME/flutter_tool_extensions/artifacts` when `DART_DATA_HOME` is set.
  /// 3. `%LOCALAPPDATA%\flutter_tool_extensions\artifacts` (or
  ///    `%USERPROFILE%\.flutter_tool_extensions\artifacts`) on Windows, or
  ///    `$HOME/.flutter_tool_extensions/artifacts` on POSIX platforms.
  ///
  /// Throws a [ToolExit] if no cache directory override or home/data
  /// environment variable is available.
  // TODO(bkonyi): Prune unused cached artifact revisions, stale `.tmp_*`
  // staging directories, and `.lock` files, https://github.com/flutter/flutter/issues/190754.
  Directory get artifactsCacheDirectory {
    if (_cacheDir case final Directory dir) {
      return dir;
    }
    final ToolContext(:FileSystem fs, :Platform platform) = _toolContext;
    final candidates = <(String, String)>[
      (_dartDataHomeEnvKey, _extensionsCacheDirName),
      if (platform.isWindows) ...<(String, String)>[
        (_localAppDataEnvKey, _extensionsCacheDirName),
        (_userProfileEnvKey, _hiddenExtensionsCacheDirName),
      ],
      (_homeEnvKey, _hiddenExtensionsCacheDirName),
    ];
    for (final (String envKey, String dirName) in candidates) {
      final String? value = platform.environment[envKey]?.trim();
      if (value != null && value.isNotEmpty) {
        return fs.directory(fs.path.join(value, dirName, _artifactsCacheSubdirName));
      }
    }
    throwToolExit(
      'Unable to determine shared cache directory for tool extension artifacts: '
      'none of $_dartDataHomeEnvKey, $_homeEnvKey, $_localAppDataEnvKey, or $_userProfileEnvKey are set.',
    );
  }

  /// Queries active extensions implementing [ArtifactService] (or only the
  /// extension matching [extensionName] when specified) and ensures required
  /// artifacts for the current engine version, host platform, optional
  /// [targetPlatforms], optional [buildModes], and optional [artifactNames]
  /// filter are resolved on disk or downloaded and verified in the shared
  /// cache.
  ///
  /// When [artifactNames] is non-null, only artifacts whose
  /// [ArtifactDependency.name] is in [artifactNames] are resolved or downloaded
  /// (returning an empty map immediately without querying extensions when
  /// [artifactNames] is empty). When [targetPlatforms] is `null`, artifacts for
  /// all target platforms supported by each queried extension are requested.
  /// When [buildModes] is `null`, artifacts for all build modes are requested.
  ///
  /// Dependencies returned by an extension are deduplicated by
  /// `(name, normalizedTargetPlatform, buildMode)` so a logical artifact name
  /// can be reused across distinct target platforms and build modes without
  /// dropping variants during multi-target precaching.
  ///
  /// Returns a map from each resolved artifact's [ArtifactDependency.name] to
  /// its [ResolvedExtensionArtifact], or an empty map when tool extensions are
  /// disabled, [artifactNames] is empty, extension initialization fails, or no
  /// matching active extension implements [ArtifactService].
  ///
  /// When [extensionName] is specified (such as during a targeted `flutter build`
  /// or `flutter run`), any error thrown while querying
  /// [ArtifactService.listRequiredArtifacts] fails fast via [ToolExit] (using
  /// the extension's clean message for [ToolExtensionException]).
  ///
  /// When [extensionName] is `null` (such as during `flutter precache`),
  /// workspace member extensions are included during discovery, and all active
  /// extensions are processed before surfacing any [ToolExtensionException]
  /// failures via [ToolExit] (as well as unexpected RPC/payload errors when
  /// [failOnError] is `true`). When [failOnError] is `false`, unexpected
  /// non-[ToolExtensionException] errors log a warning and remaining extensions
  /// continue.
  /// Artifacts whose [ArtifactDependency.name] satisfies [isBuiltInArtifactName]
  /// log a warning and are skipped.
  ///
  /// When [force] is `true`, existing cached remote artifacts are re-downloaded
  /// and cached local zip archives are re-extracted.
  Future<Map<String, ResolvedExtensionArtifact>> ensureArtifactsDownloaded({
    Set<String>? artifactNames,
    Set<BuildMode>? buildModes,
    String? extensionName,
    bool failOnError = false,
    bool force = false,
    Set<String>? targetPlatforms,
  }) async {
    if (!_featureFlags.isToolExtensionsEnabled ||
        (artifactNames != null && artifactNames.isEmpty)) {
      return const <String, ResolvedExtensionArtifact>{};
    }
    final ToolContext(:Logger logger, :OperatingSystemUtils os) = _toolContext;
    final isTargeted = extensionName != null;

    try {
      await _extensionManager.ensureInitialized(
        includeWorkspaceMembers: !isTargeted,
        requiredServices: const <String>{ArtifactService.serviceNamespace},
      );
    } on ToolExit {
      rethrow;
    } on ToolExtensionException catch (e) {
      final String detail = e.message.trim();
      throwToolExit(
        detail.isNotEmpty
            ? 'Failed to initialize tool extensions for artifacts: $detail'
            : 'Failed to initialize tool extensions for artifacts.',
      );
    } on Object catch (e) {
      if (isTargeted || failOnError) {
        throwToolExit('Failed to initialize tool extensions for artifacts: $e');
      }
      logger.printTrace('Failed to initialize extension manager for artifacts: $e');
      return const <String, ResolvedExtensionArtifact>{};
    }

    final artifactExtensions = <ExtensionConnection>[
      for (final ext in _extensionManager.connections)
        if (ext.capabilities.services.contains(ArtifactService.serviceNamespace) &&
            (extensionName == null || ext.extensionName == extensionName))
          ext,
    ];

    if (artifactExtensions.isEmpty) {
      return const <String, ResolvedExtensionArtifact>{};
    }

    final HostPlatform currentHostPlatform = os.hostPlatform;
    final String engineVersion = _engineVersion;
    final String? engineGitRevision = _engineGitRevision;
    final queryErrors = <String>[];

    final resolvedArtifacts = <String, ResolvedExtensionArtifact>{};
    final resolvedSpecificity = <String, int>{};
    for (final ext in artifactExtensions) {
      if (!ArtifactDependency.isValidSinglePathSegment(ext.extensionName)) {
        logger.printWarning(
          'Skipping artifacts from extension with invalid name "${ext.extensionName}".',
        );
        continue;
      }
      final List<ArtifactDependency> dependencies = await _queryExtensionArtifacts(
        ext,
        buildModes: buildModes,
        currentHostPlatform: currentHostPlatform,
        engineGitRevision: engineGitRevision,
        engineVersion: engineVersion,
        failFast: isTargeted,
        failOnUnexpectedError: isTargeted || failOnError,
        logger: logger,
        recordedErrors: queryErrors,
        targetPlatforms: targetPlatforms,
      );

      final seenForExtension = <(String, String?, BuildMode?)>{};
      for (final dep in dependencies) {
        if (!dep.matchesPlatforms(
          currentHostPlatform: currentHostPlatform,
          targetPlatforms: targetPlatforms,
          buildModes: buildModes,
        )) {
          continue;
        }
        final String? normalizedTargetPlatform = dep.targetPlatform != null
            ? ArtifactDependency.normalizeTargetPlatform(dep.targetPlatform!)
            : null;
        if (!seenForExtension.add((dep.name, normalizedTargetPlatform, dep.buildMode))) {
          final platformSuffix = dep.targetPlatform != null
              ? ' for target platform "${dep.targetPlatform}"'
              : '';
          final modeSuffix = dep.buildMode != null
              ? ' for build mode "${dep.buildMode!.cliName}"'
              : '';
          logger.printWarning(
            'Extension "${ext.extensionName}" declared duplicate artifact "${dep.name}"'
            '$platformSuffix$modeSuffix; keeping the first declaration.',
          );
          continue;
        }
        if (isBuiltInArtifactName(dep.name)) {
          logger.printWarning(
            'Skipping custom artifact "${dep.name}" from extension '
            '(package:${ext.extensionName}) because it collides with a built-in artifact.',
          );
          continue;
        }
        if (artifactNames != null && !artifactNames.contains(dep.name)) {
          continue;
        }
        final ResolvedExtensionArtifact resolved = switch (dep) {
          final LocalArtifactDependency localDep => await _resolveLocalArtifact(
            ext.extensionName,
            localDep,
            force: force,
          ),
          final RemoteArtifactDependency remoteDep => await _ensureRemoteArtifactCached(
            ext.extensionName,
            remoteDep,
            force: force,
          ),
        };
        final int specificity = _matchSpecificity(
          dep,
          normalizedTargetPlatform: normalizedTargetPlatform,
          requestedTargetPlatforms: targetPlatforms,
        );
        final ResolvedExtensionArtifact? existing = resolvedArtifacts[dep.name];
        if (existing == null) {
          resolvedArtifacts[dep.name] = resolved;
          resolvedSpecificity[dep.name] = specificity;
        } else if (specificity > resolvedSpecificity[dep.name]!) {
          resolvedArtifacts[dep.name] = ResolvedExtensionArtifact(
            path: resolved.path,
            downloaded: existing.downloaded || resolved.downloaded,
            stampFile: resolved.stampFile,
          );
          resolvedSpecificity[dep.name] = specificity;
        } else if (!existing.downloaded && resolved.downloaded) {
          resolvedArtifacts[dep.name] = ResolvedExtensionArtifact(
            path: existing.path,
            downloaded: true,
            stampFile: existing.stampFile,
          );
        }
      }
    }
    if (queryErrors.isNotEmpty) {
      throwToolExit(queryErrors.join('\n'));
    }
    return resolvedArtifacts;
  }

  static int _matchSpecificity(
    ArtifactDependency dep, {
    required String? normalizedTargetPlatform,
    required Set<String>? requestedTargetPlatforms,
  }) {
    var score = 0;
    if (normalizedTargetPlatform != null) {
      final bool exactPlatformMatch =
          requestedTargetPlatforms != null &&
          requestedTargetPlatforms.any(
            (String p) => ArtifactDependency.normalizeTargetPlatform(p) == normalizedTargetPlatform,
          );
      score += exactPlatformMatch ? 4 : 2;
    }
    if (dep.buildMode != null) {
      score += 1;
    }
    return score;
  }

  /// Queries [ext] over JSON-RPC via [ArtifactService.listRequiredArtifactsMethod]
  /// for the list of [ArtifactDependency] descriptors required for the given
  /// [engineVersion] (content-aware engine hash), optional [engineGitRevision]
  /// (engine Git commit SHA), [currentHostPlatform], optional [targetPlatforms],
  /// and optional [buildModes].
  ///
  /// When [failFast] is `true`, throws a [ToolExit] immediately on any error.
  /// Otherwise, records [ToolExtensionException] failures (and unexpected
  /// errors when [failOnUnexpectedError] is `true`) in [recordedErrors] so
  /// remaining extensions can still complete before [ensureArtifactsDownloaded]
  /// exits via [ToolExit], and logs warnings for unexpected errors when
  /// [failOnUnexpectedError] is `false`.
  Future<List<ArtifactDependency>> _queryExtensionArtifacts(
    ExtensionConnection ext, {
    required Set<BuildMode>? buildModes,
    required HostPlatform currentHostPlatform,
    required String? engineGitRevision,
    required String engineVersion,
    required bool failFast,
    required bool failOnUnexpectedError,
    required Logger logger,
    required List<String> recordedErrors,
    required Set<String>? targetPlatforms,
  }) async {
    try {
      final Object? result = await ext.sendRequest(
        ArtifactService.listRequiredArtifactsMethod,
        params: <String, Object?>{
          ArtifactService.engineVersionParam: engineVersion,
          ArtifactService.engineGitRevisionParam: ?engineGitRevision,
          ArtifactService.hostPlatformParam: currentHostPlatform.cliName,
          if (targetPlatforms != null)
            ArtifactService.targetPlatformsParam: targetPlatforms.toList(),
          if (buildModes != null)
            ArtifactService.buildModesParam: buildModes.map((BuildMode m) => m.cliName).toList(),
        },
      );
      return ArtifactDependency.listFromJson(result);
    } on ToolExtensionException catch (e) {
      final String detail = e.message.trim();
      final message = detail.isNotEmpty
          ? 'Failed to query artifacts from extension (package:${ext.extensionName}): $detail'
          : 'Failed to query artifacts from extension (package:${ext.extensionName}).';
      if (failFast) {
        throwToolExit(message);
      }
      recordedErrors.add(message);
      return const <ArtifactDependency>[];
    } on Object catch (e) {
      final message = 'Failed to query artifacts from extension (package:${ext.extensionName}): $e';
      if (failFast) {
        throwToolExit(message);
      }
      if (failOnUnexpectedError) {
        recordedErrors.add(message);
      } else {
        logger.printWarning(message);
      }
      return const <ArtifactDependency>[];
    }
  }

  /// Resolves a [LocalArtifactDependency] on disk.
  ///
  /// For unpacked artifacts ([ArchiveFormat.none]), returns the normalized path
  /// directly without touching the shared cache (ensuring execute permissions
  /// on POSIX hosts when [LocalArtifactDependency.isExecutable] is `true`).
  ///
  /// For local `.zip` archives ([ArchiveFormat.zip]), computes the archive's
  /// SHA-256 digest and extracts it into the shared content-addressed cache
  /// under `<cacheDir>/<extensionName>/<sha256>/<dep.name>` with a `.sha256`
  /// stamp file and POSIX `chmod +x` applied to declared
  /// [LocalArtifactDependency.executables].
  ///
  /// Throws a [ToolExit] if [LocalArtifactDependency.localUri] or a non-null
  /// [LocalArtifactDependency.stampUri] does not exist on disk, has an
  /// unexpected entity type, or fails archive extraction or executable
  /// validation.
  Future<ResolvedExtensionArtifact> _resolveLocalArtifact(
    String extensionName,
    LocalArtifactDependency dep, {
    required bool force,
  }) async {
    final ToolContext(:FileSystem fs, :OperatingSystemUtils os, :Platform platform) = _toolContext;
    if (dep.isZipArchive) {
      final String localPath = _fromLocalFileUri(
        fs,
        dep.localUri,
        description: 'localUri for local artifact "${dep.name}" for extension "$extensionName"',
      );
      final String normalizedPath = fs.path.normalize(localPath);
      final FileSystemEntityType entityType = fs.typeSync(normalizedPath);
      if (entityType == FileSystemEntityType.directory) {
        throwToolExit(
          'Local zip artifact "${dep.name}" for extension "$extensionName" at "$localPath" '
          'must be a file, not a directory.',
        );
      }
      if (entityType != FileSystemEntityType.file) {
        throwToolExit(
          'Local artifact "${dep.name}" for extension "$extensionName" was not found at "$localPath".',
        );
      }
      final File localZipFile = fs.file(normalizedPath);
      final String contentSha = await _computeFileSha256(localZipFile, artifactName: dep.name);
      return _ensureLocalZipExtracted(
        extensionName,
        dep,
        localZipFile: localZipFile,
        contentSha: contentSha,
        force: force,
      );
    }

    File? stampFile;
    if (dep.stampUri case final Uri stampUri) {
      final String stampPath = _fromLocalFileUri(
        fs,
        stampUri,
        description: 'stampUri for local artifact "${dep.name}" for extension "$extensionName"',
      );
      final File resolvedStamp = fs.file(stampPath);
      if (!resolvedStamp.existsSync()) {
        throwToolExit(
          'Stamp file for local artifact "${dep.name}" for extension "$extensionName" was not found at "$stampPath".',
        );
      }
      stampFile = resolvedStamp;
    }
    final String localPath = _fromLocalFileUri(
      fs,
      dep.localUri,
      description: 'localUri for local artifact "${dep.name}" for extension "$extensionName"',
    );
    final String normalizedPath = fs.path.normalize(localPath);
    final FileSystemEntityType entityType = fs.typeSync(normalizedPath);
    if (entityType != FileSystemEntityType.file && entityType != FileSystemEntityType.directory) {
      throwToolExit(
        'Local artifact "${dep.name}" for extension "$extensionName" was not found at "$localPath".',
      );
    }
    if (dep.isExecutable) {
      if (entityType != FileSystemEntityType.file) {
        throwToolExit(
          'Executable local artifact "${dep.name}" for extension "$extensionName" at "$localPath" '
          'must be a file, not a directory.',
        );
      }
      final File localFile = fs.file(normalizedPath);
      if (!platform.isWindows && (localFile.statSync().mode & _ownerExecuteModeBit) == 0) {
        os.makeExecutable(localFile);
      }
    }
    return ResolvedExtensionArtifact(path: normalizedPath, stampFile: stampFile);
  }

  Future<String> _computeFileSha256(File file, {required String artifactName}) async {
    final digestSink = AccumulatorSink<Digest>();
    final ByteConversionSink hashSink = sha256.startChunkedConversion(digestSink);
    try {
      await file.openRead().forEach(hashSink.add);
    } on FileSystemException catch (e) {
      throwToolExit('Failed to read local artifact "$artifactName" from "${file.path}": $e');
    } finally {
      hashSink.close();
    }
    return digestSink.events.single.toString();
  }

  Future<String> _copyAndComputeFileSha256(
    File sourceFile,
    File destinationFile, {
    required String artifactName,
  }) async {
    final digestSink = AccumulatorSink<Digest>();
    final ByteConversionSink hashSink = sha256.startChunkedConversion(digestSink);
    try {
      final RandomAccessFile out = destinationFile.openSync(mode: FileMode.writeOnly);
      try {
        await for (final List<int> chunk in sourceFile.openRead()) {
          out.writeFromSync(chunk);
          hashSink.add(chunk);
        }
      } finally {
        out.closeSync();
      }
    } on FileSystemException catch (e) {
      throwToolExit('Failed to read local artifact "$artifactName" from "${sourceFile.path}": $e');
    } finally {
      hashSink.close();
    }
    return digestSink.events.single.toString();
  }

  Future<ResolvedExtensionArtifact> _ensureLocalZipExtracted(
    String extensionName,
    LocalArtifactDependency dep, {
    required File localZipFile,
    required String contentSha,
    required bool force,
  }) async {
    final Directory destDir = artifactsCacheDirectory
        .childDirectory(extensionName)
        .childDirectory(contentSha);
    final String destinationPath = destDir.fileSystem.path.join(destDir.path, dep.name);
    if (_inFlightDownloads[destinationPath] case final Future<ResolvedExtensionArtifact> existing) {
      return existing;
    }

    final ToolContext(:FileSystem fs, :Logger logger, :Platform platform) = _toolContext;
    final Directory artifactDir = destDir.childDirectory(dep.name);
    final File stampFile = destDir.childFile('.${dep.name}$_sha256StampSuffix');
    final String expectedStamp = _expectedStampContent(
      executables: dep.executables,
      expectedSha: contentSha,
    );
    final resolved = ResolvedExtensionArtifact(path: artifactDir.path, stampFile: stampFile);

    bool isCached() {
      if (!_isExtractedZipCached(
        artifactDir: artifactDir,
        stampFile: stampFile,
        expectedStamp: expectedStamp,
      )) {
        return false;
      }
      logger.printTrace(
        'Local zip artifact "${dep.name}" for extension "$extensionName" already extracted.',
      );
      return true;
    }

    if (!force && isCached()) {
      return resolved;
    }

    final Future<ResolvedExtensionArtifact> extractFuture = () async {
      destDir.createSync(recursive: true);
      final File lockFile = fs.file('${destDir.path}$_lockFileSuffix');
      await fs.runLocked<void>(
        lockPath: lockFile.path,
        logger: logger,
        platform: platform,
        warningMessage:
            'Waiting for another flutter command to finish extracting artifact "${dep.name}" '
            'for extension "$extensionName"...',
        scope: () async {
          if (!force && isCached()) {
            return;
          }
          final Directory stagingDir = destDir.createTempSync('.tmp_${dep.name}_');
          final Status status = logger.startProgress(
            'Extracting local artifact "${dep.name}" for extension "$extensionName"...',
          );
          try {
            // Stage a private copy while re-computing SHA-256 so concurrent
            // modifications to localZipFile cannot poison the content-addressed cache.
            final File stagedZip = stagingDir.childFile('archive.zip');
            final String stagedSha = await _copyAndComputeFileSha256(
              localZipFile,
              stagedZip,
              artifactName: dep.name,
            );
            if (stagedSha != contentSha) {
              throwToolExit(
                'Local zip artifact "${dep.name}" for extension "$extensionName" at '
                '"${localZipFile.path}" changed during extraction '
                '(expected SHA-256 $contentSha, actual $stagedSha). '
                'Retry once the archive is no longer being modified.',
              );
            }
            _installExtractedZip(
              artifactName: dep.name,
              destDir: destDir,
              executables: dep.executables,
              expectedStamp: expectedStamp,
              extensionName: extensionName,
              sourceDescription: '${dep.localUri}',
              stagingDir: stagingDir,
              zipFile: stagedZip,
            );
          } finally {
            status.stop();
            if (stagingDir.existsSync()) {
              stagingDir.deleteSync(recursive: true);
            }
          }
        },
      );
      return resolved;
    }();

    _inFlightDownloads[destinationPath] = extractFuture;
    try {
      return await extractFuture;
    } finally {
      unawaited(_inFlightDownloads.remove(destinationPath));
    }
  }

  String _fromLocalFileUri(FileSystem fs, Uri uri, {required String description}) {
    if (uri.host.isNotEmpty && fs.path.style.name != 'windows') {
      throwToolExit(
        'Invalid $description "$uri": host-bearing file URIs are only supported on Windows.',
      );
    }
    return fs.path.fromUri(uri);
  }

  /// Ensures [dep] is present and verified in the local cache under
  /// `<cacheDir>/<extensionName>/<sha256>/<dep.name>`, deduplicating
  /// concurrent in-process requests per destination via [_inFlightDownloads].
  ///
  /// Because the parent directory is keyed by [RemoteArtifactDependency.sha256],
  /// single-file artifacts are complete once atomically renamed into place,
  /// while extracted `.zip` archives also write a `.sha256` completion stamp
  /// file encoding the digest and declared [RemoteArtifactDependency.executables].
  Future<ResolvedExtensionArtifact> _ensureRemoteArtifactCached(
    String extensionName,
    RemoteArtifactDependency dep, {
    required bool force,
  }) async {
    final String expectedSha = dep.sha256.toLowerCase();
    final Directory destDir = artifactsCacheDirectory
        .childDirectory(extensionName)
        .childDirectory(expectedSha);
    final String destinationPath = destDir.fileSystem.path.join(destDir.path, dep.name);
    if (_inFlightDownloads[destinationPath] case final Future<ResolvedExtensionArtifact> existing) {
      return existing;
    }

    final ToolContext(
      :FileSystem fs,
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
    ) = _toolContext;
    final File artifactFile = destDir.childFile(dep.name);
    final Directory artifactDir = destDir.childDirectory(dep.name);
    final File stampFile = destDir.childFile('.${dep.name}$_sha256StampSuffix');
    final bool isZip = dep.isZipArchive;
    final String expectedStamp = _expectedStampContent(
      executables: dep.executables,
      expectedSha: expectedSha,
    );
    final resolved = ResolvedExtensionArtifact(
      path: isZip ? artifactDir.path : artifactFile.path,
      stampFile: isZip ? stampFile : null,
    );

    bool isArtifactCached() {
      if (isZip) {
        if (!_isExtractedZipCached(
          artifactDir: artifactDir,
          stampFile: stampFile,
          expectedStamp: expectedStamp,
        )) {
          return false;
        }
      } else {
        final FileStat stat = artifactFile.statSync();
        if (stat.type != FileSystemEntityType.file) {
          return false;
        }
        if (dep.isExecutable && !platform.isWindows && (stat.mode & _ownerExecuteModeBit) == 0) {
          os.makeExecutable(artifactFile);
        }
      }
      logger.printTrace('Artifact "${dep.name}" for extension "$extensionName" already cached.');
      return true;
    }

    if (!force && isArtifactCached()) {
      return resolved;
    }

    final Future<ResolvedExtensionArtifact> downloadFuture = () async {
      var downloaded = false;
      destDir.createSync(recursive: true);
      final File lockFile = fs.file('${destDir.path}$_lockFileSuffix');
      await fs.runLocked<void>(
        lockPath: lockFile.path,
        logger: logger,
        platform: platform,
        warningMessage:
            'Waiting for another flutter command to finish downloading artifact "${dep.name}" '
            'for extension "$extensionName"...',
        scope: () async {
          if (!force && isArtifactCached()) {
            return;
          }

          final Directory stagingDir = destDir.createTempSync('.tmp_${dep.name}_');
          final File stagingFile = stagingDir.childFile(dep.name);

          final Status status = logger.startProgress(
            'Downloading artifact "${dep.name}" for extension "$extensionName"...',
          );
          try {
            await _downloadAndVerifyToStagingFile(
              dep: dep,
              expectedSha: expectedSha,
              stagingFile: stagingFile,
            );
            _installStagedArtifact(
              dep: dep,
              destDir: destDir,
              extensionName: extensionName,
              stagingDir: stagingDir,
              stagingFile: stagingFile,
            );
            downloaded = true;
          } finally {
            status.stop();
            if (stagingDir.existsSync()) {
              stagingDir.deleteSync(recursive: true);
            }
          }
        },
      );
      return downloaded
          ? ResolvedExtensionArtifact(
              path: resolved.path,
              downloaded: true,
              stampFile: resolved.stampFile,
            )
          : resolved;
    }();

    _inFlightDownloads[destinationPath] = downloadFuture;
    try {
      return await downloadFuture;
    } finally {
      unawaited(_inFlightDownloads.remove(destinationPath));
    }
  }

  static String _expectedStampContent({
    required Set<String> executables,
    required String expectedSha,
  }) {
    if (executables.isEmpty) {
      return expectedSha;
    }
    final List<String> sortedExecutables = executables.toList()..sort();
    return '$expectedSha\n${sortedExecutables.join('\n')}';
  }

  static bool _isExtractedZipCached({
    required Directory artifactDir,
    required File stampFile,
    required String expectedStamp,
  }) {
    if (!artifactDir.existsSync() || !stampFile.existsSync()) {
      return false;
    }
    try {
      return stampFile.readAsStringSync() == expectedStamp;
    } on FileSystemException {
      return false;
    }
  }

  /// Streams the artifact from [RemoteArtifactDependency.url] into [stagingFile]
  /// while computing its SHA-256 digest incrementally.
  ///
  /// Throws a [ToolExit] if the HTTP request fails or the computed digest does
  /// not match [expectedSha].
  // TODO(bkonyi): Add a stall timeout and retries for extension artifact
  // downloads, https://github.com/flutter/flutter/issues/190754.
  Future<void> _downloadAndVerifyToStagingFile({
    required RemoteArtifactDependency dep,
    required String expectedSha,
    required File stagingFile,
  }) async {
    final digestSink = AccumulatorSink<Digest>();
    try {
      final HttpClientRequest request = await _getHttpClient().getUrl(dep.url);
      final HttpClientResponse response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throwToolExit(
          'Failed to download artifact "${dep.name}" from ${dep.url}: '
          'HTTP ${response.statusCode}',
        );
      }

      final RandomAccessFile randomAccessFile = stagingFile.openSync(mode: FileMode.writeOnly);
      final ByteConversionSink hashSink = sha256.startChunkedConversion(digestSink);
      try {
        await for (final List<int> chunk in response) {
          randomAccessFile.writeFromSync(chunk);
          hashSink.add(chunk);
        }
      } finally {
        randomAccessFile.closeSync();
        hashSink.close();
      }
    } on IOException catch (e) {
      throwToolExit('Failed to download artifact "${dep.name}" from ${dep.url}: $e');
    } on OSError catch (e) {
      throwToolExit('Failed to download artifact "${dep.name}" from ${dep.url}: $e');
    }

    final Digest actualDigest = digestSink.events.single;
    if (actualDigest.toString() != expectedSha) {
      throwToolExit('''
SHA-256 checksum mismatch for artifact "${dep.name}" from ${dep.url}.
Expected: $expectedSha
Actual:   $actualDigest''');
    }
  }

  /// Installs a verified [stagingFile] into its final cache destination under
  /// [destDir] and applies declared POSIX executable permissions.
  void _installStagedArtifact({
    required RemoteArtifactDependency dep,
    required Directory destDir,
    required String extensionName,
    required Directory stagingDir,
    required File stagingFile,
  }) {
    if (dep.isZipArchive) {
      _installExtractedZip(
        artifactName: dep.name,
        destDir: destDir,
        executables: dep.executables,
        expectedStamp: _expectedStampContent(
          executables: dep.executables,
          expectedSha: dep.sha256.toLowerCase(),
        ),
        extensionName: extensionName,
        sourceDescription: '${dep.url}',
        stagingDir: stagingDir,
        zipFile: stagingFile,
      );
      return;
    }
    final ToolContext(:FileSystem fs, :OperatingSystemUtils os) = _toolContext;
    final String targetPath = fs.path.join(destDir.path, dep.name);
    final File stampFile = destDir.childFile('.${dep.name}$_sha256StampSuffix');
    if (dep.isExecutable) {
      os.makeExecutable(stagingFile);
    }
    if (stampFile.existsSync()) {
      stampFile.deleteSync();
    }
    if (fs.typeSync(targetPath, followLinks: false) != FileSystemEntityType.file) {
      _deleteEntityIfExists(fs, targetPath);
    }
    stagingFile.renameSync(targetPath);
  }

  /// Extracts [zipFile] into a temporary directory under [stagingDir], applies
  /// declared POSIX [executables] permissions, and atomically installs the
  /// extracted directory and `.sha256` stamp file into [destDir].
  void _installExtractedZip({
    required String artifactName,
    required Directory destDir,
    required Set<String> executables,
    required String expectedStamp,
    required String extensionName,
    required String sourceDescription,
    required Directory stagingDir,
    required File zipFile,
  }) {
    final ToolContext(:FileSystem fs, :OperatingSystemUtils os) = _toolContext;
    final String targetPath = fs.path.join(destDir.path, artifactName);
    final File stampFile = destDir.childFile('.$artifactName$_sha256StampSuffix');
    final Directory extractedDir = stagingDir.childDirectory(_extractedDirName)
      ..createSync(recursive: true);
    try {
      os.unzip(zipFile, extractedDir);
    } on ToolExit {
      rethrow;
    } on Object catch (e) {
      throwToolExit('Failed to extract artifact "$artifactName" from $sourceDescription: $e');
    }
    _applyArchiveExecutablePermissions(
      artifactName: artifactName,
      executables: executables,
      extensionName: extensionName,
      extractedDir: extractedDir,
      fs: fs,
      os: os,
    );
    final File stagingStamp = stagingDir.childFile(_sha256StampSuffix)
      ..writeAsStringSync(expectedStamp);
    if (stampFile.existsSync()) {
      stampFile.deleteSync();
    }
    _deleteEntityIfExists(fs, targetPath);
    extractedDir.renameSync(targetPath);
    stagingStamp.renameSync(stampFile.path);
  }

  void _deleteEntityIfExists(FileSystem fs, String path) {
    switch (fs.typeSync(path, followLinks: false)) {
      case FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case FileSystemEntityType.link:
        fs.link(path).deleteSync();
      case FileSystemEntityType.notFound:
      case FileSystemEntityType.pipe:
      case FileSystemEntityType.unixDomainSock:
        break;
    }
  }

  /// Validates every entry in [executables] within [extractedDir] (rejecting
  /// missing files and symbolic links along any directory or file segment) and
  /// marks each file executable.
  void _applyArchiveExecutablePermissions({
    required String artifactName,
    required Set<String> executables,
    required String extensionName,
    required Directory extractedDir,
    required FileSystem fs,
    required OperatingSystemUtils os,
  }) {
    for (final relativePath in executables) {
      final List<String> segments = relativePath.split('/');
      String currentPath = extractedDir.path;
      for (var i = 0; i < segments.length - 1; i++) {
        currentPath = fs.path.join(currentPath, segments[i]);
        if (fs.isLinkSync(currentPath)) {
          throwToolExit(
            'Executable "$relativePath" in artifact "$artifactName" for extension '
            '"$extensionName" traverses a symbolic link.',
          );
        }
        if (!fs.directory(currentPath).existsSync()) {
          throwToolExit(
            'Executable "$relativePath" declared by artifact "$artifactName" for extension '
            '"$extensionName" was not found in the extracted archive.',
          );
        }
      }
      final String execPath = fs.path.join(currentPath, segments.last);
      if (fs.isLinkSync(execPath)) {
        throwToolExit(
          'Executable "$relativePath" in artifact "$artifactName" for extension '
          '"$extensionName" must not be a symbolic link.',
        );
      }
      final File execFile = fs.file(execPath);
      if (!execFile.existsSync()) {
        throwToolExit(
          'Executable "$relativePath" declared by artifact "$artifactName" for extension '
          '"$extensionName" was not found in the extracted archive.',
        );
      }
      os.makeExecutable(execFile);
    }
  }
}

/// Provides access to [ExtensionArtifactManager].
abstract interface class ExtensionArtifactManagerProvider {
  ExtensionArtifactManager? get extensionArtifactManager;
}
