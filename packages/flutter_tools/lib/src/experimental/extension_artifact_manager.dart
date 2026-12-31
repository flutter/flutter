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
  /// [ArtifactService.listRequiredArtifacts] exits via [ToolExit] (using the
  /// extension's clean message for [ToolExtensionException]); when
  /// [extensionName] is `null` (such as during aggregate `flutter precache`),
  /// workspace member extensions are included during discovery, the error is
  /// logged as a warning, and remaining extensions continue.
  /// Artifacts whose [ArtifactDependency.name] satisfies [isBuiltInArtifactName]
  /// log a warning and are skipped.
  ///
  /// When [force] is `true`, existing cached remote artifacts are re-downloaded.
  Future<Map<String, ResolvedExtensionArtifact>> ensureArtifactsDownloaded({
    Set<String>? artifactNames,
    Set<BuildMode>? buildModes,
    String? extensionName,
    bool force = false,
    Set<String>? targetPlatforms,
  }) async {
    if (!_featureFlags.isToolExtensionsEnabled ||
        (artifactNames != null && artifactNames.isEmpty)) {
      return const <String, ResolvedExtensionArtifact>{};
    }
    final ToolContext(:Logger logger, :OperatingSystemUtils os) = _toolContext;

    try {
      await _extensionManager.ensureInitialized(
        includeWorkspaceMembers: extensionName == null,
        requiredServices: const <String>{ArtifactService.serviceNamespace},
      );
    } on Object catch (e) {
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
        failOnError: extensionName != null,
        logger: logger,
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
          final LocalArtifactDependency localDep => _resolveLocalArtifact(
            ext.extensionName,
            localDep,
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
  /// When [ArtifactService.listRequiredArtifacts] fails (including a
  /// [ToolExtensionException], RPC failure, or malformed payload), throws a
  /// [ToolExit] if [failOnError] is `true`, or logs a warning and returns an
  /// empty list otherwise so a single failing extension does not abort artifact
  /// resolution for other extensions.
  Future<List<ArtifactDependency>> _queryExtensionArtifacts(
    ExtensionConnection ext, {
    required Set<BuildMode>? buildModes,
    required HostPlatform currentHostPlatform,
    required String? engineGitRevision,
    required String engineVersion,
    required bool failOnError,
    required Logger logger,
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
      if (failOnError) {
        throwToolExit(message);
      }
      logger.printWarning(message);
      return const <ArtifactDependency>[];
    } on Object catch (e) {
      final message = 'Failed to query artifacts from extension (package:${ext.extensionName}): $e';
      if (failOnError) {
        throwToolExit(message);
      }
      logger.printWarning(message);
      return const <ArtifactDependency>[];
    }
  }

  /// Resolves a [LocalArtifactDependency] directly to its unpacked local
  /// filesystem path after verifying that [LocalArtifactDependency.localUri]
  /// (and optional [LocalArtifactDependency.stampUri]) exist on disk.
  ///
  /// Throws a [ToolExit] if [LocalArtifactDependency.localUri] or a non-null
  /// [LocalArtifactDependency.stampUri] does not exist on disk.
  ResolvedExtensionArtifact _resolveLocalArtifact(
    String extensionName,
    LocalArtifactDependency dep,
  ) {
    final FileSystem fs = _toolContext.fs;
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
    return ResolvedExtensionArtifact(path: normalizedPath, stampFile: stampFile);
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
    final String expectedStamp = _expectedStampContent(dep, expectedSha);
    final resolved = ResolvedExtensionArtifact(
      path: isZip ? artifactDir.path : artifactFile.path,
      stampFile: isZip ? stampFile : null,
    );

    bool isArtifactCached() {
      if (isZip) {
        if (!artifactDir.existsSync() || !stampFile.existsSync()) {
          return false;
        }
        try {
          if (stampFile.readAsStringSync() != expectedStamp) {
            return false;
          }
        } on FileSystemException {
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

  String _expectedStampContent(RemoteArtifactDependency dep, String expectedSha) {
    if (dep.executables.isEmpty) {
      return expectedSha;
    }
    final List<String> sortedExecutables = dep.executables.toList()..sort();
    return '$expectedSha\n${sortedExecutables.join('\n')}';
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
    final ToolContext(:FileSystem fs, :OperatingSystemUtils os) = _toolContext;
    final String targetPath = fs.path.join(destDir.path, dep.name);
    final File stampFile = destDir.childFile('.${dep.name}$_sha256StampSuffix');
    final FileSystemEntity stagedEntity;
    File? stagingStamp;
    if (dep.isZipArchive) {
      final Directory extractedDir = stagingDir.childDirectory(_extractedDirName)
        ..createSync(recursive: true);
      try {
        os.unzip(stagingFile, extractedDir);
      } on ToolExit {
        rethrow;
      } on Object catch (e) {
        throwToolExit('Failed to extract artifact "${dep.name}" from ${dep.url}: $e');
      }
      _applyArchiveExecutablePermissions(
        dep: dep,
        extensionName: extensionName,
        extractedDir: extractedDir,
        fs: fs,
        os: os,
      );
      stagingStamp = stagingDir.childFile(_sha256StampSuffix)
        ..writeAsStringSync(_expectedStampContent(dep, dep.sha256.toLowerCase()));
      stagedEntity = extractedDir;
    } else {
      if (dep.isExecutable) {
        os.makeExecutable(stagingFile);
      }
      stagedEntity = stagingFile;
    }
    if (stampFile.existsSync()) {
      stampFile.deleteSync();
    }
    if (dep.isZipArchive ||
        fs.typeSync(targetPath, followLinks: false) != FileSystemEntityType.file) {
      _deleteEntityIfExists(fs, targetPath);
    }
    stagedEntity.renameSync(targetPath);
    stagingStamp?.renameSync(stampFile.path);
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

  /// Validates every entry in [RemoteArtifactDependency.executables] within
  /// [extractedDir] (rejecting missing files and symbolic links along any
  /// directory or file segment) and marks each file executable.
  void _applyArchiveExecutablePermissions({
    required RemoteArtifactDependency dep,
    required String extensionName,
    required Directory extractedDir,
    required FileSystem fs,
    required OperatingSystemUtils os,
  }) {
    for (final String relativePath in dep.executables) {
      final List<String> segments = relativePath.split('/');
      String currentPath = extractedDir.path;
      for (var i = 0; i < segments.length - 1; i++) {
        currentPath = fs.path.join(currentPath, segments[i]);
        if (fs.isLinkSync(currentPath)) {
          throwToolExit(
            'Executable "$relativePath" in artifact "${dep.name}" for extension '
            '"$extensionName" traverses a symbolic link.',
          );
        }
        if (!fs.directory(currentPath).existsSync()) {
          throwToolExit(
            'Executable "$relativePath" declared by artifact "${dep.name}" for extension '
            '"$extensionName" was not found in the extracted archive.',
          );
        }
      }
      final String execPath = fs.path.join(currentPath, segments.last);
      if (fs.isLinkSync(execPath)) {
        throwToolExit(
          'Executable "$relativePath" in artifact "${dep.name}" for extension '
          '"$extensionName" must not be a symbolic link.',
        );
      }
      final File execFile = fs.file(execPath);
      if (!execFile.existsSync()) {
        throwToolExit(
          'Executable "$relativePath" declared by artifact "${dep.name}" for extension '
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
