// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:collection';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/time.dart';
import '../base/utils.dart';
import '../convert.dart';
import 'hash.dart';

/// An encoded representation of all file hashes.
class FileStorage {
  FileStorage(this.version, this.files);

  factory FileStorage.fromBuffer(Uint8List buffer) {
    final Map<String, dynamic>? json = castStringKeyedMap(jsonDecode(utf8.decode(buffer)));
    if (json == null) {
      throw Exception('File storage format invalid');
    }
    final version = json['version'] as int;
    final List<Map<String, dynamic>> rawCachedFiles = (json['files'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final cachedFiles = <FileHash>[
      for (final Map<String, dynamic> rawFile in rawCachedFiles) FileHash._fromJson(rawFile),
    ];
    return FileStorage(version, cachedFiles);
  }

  final int version;
  final List<FileHash> files;

  List<int> toBuffer() {
    final json = <String, Object>{
      'version': version,
      'files': <Object>[for (final FileHash file in files) file.toJson()],
    };
    return utf8.encode(jsonEncode(json));
  }
}

typedef _FileMetadata = ({int size, int modified, int changed});

/// A stored file hash, path, and optional filesystem metadata.
class FileHash {
  FileHash(this.path, this.hash) : _metadata = null;

  FileHash._withMetadata(this.path, this.hash, this._metadata);

  factory FileHash._fromJson(Map<String, dynamic> json) {
    if (!json.containsKey('path') || !json.containsKey('hash')) {
      throw Exception('File storage format invalid');
    }
    final _FileMetadata? metadata = switch (json) {
      {'size': final int size, 'modified': final int modified, 'changed': final int changed} => (
        size: size,
        modified: modified,
        changed: changed,
      ),
      _ => null,
    };
    return FileHash._withMetadata(json['path']! as String, json['hash']! as String, metadata);
  }

  final String path;
  final String hash;
  final _FileMetadata? _metadata;

  Object toJson() {
    return <String, Object>{
      'path': path,
      'hash': hash,
      'size': ?_metadata?.size,
      'modified': ?_metadata?.modified,
      'changed': ?_metadata?.changed,
    };
  }
}

/// The strategy used by [FileStore] to determine if a file has been
/// invalidated.
enum FileStoreStrategy {
  /// The [FileStore] will compute an md5 hash of the file contents or reuse a
  /// cached hash when a large file's metadata has not changed.
  hash,

  /// The [FileStore] will check for differences in the file's last modified
  /// timestamp.
  timestamp,
}

/// A globally accessible cache of files.
///
/// In cases where multiple targets read the same source files as inputs, we
/// avoid recomputing or storing multiple copies of hashes by delegating
/// through this class.
///
/// This class uses either timestamps or file hashes depending on the
/// provided [FileStoreStrategy]. All information is held in memory during
/// a build operation, and may be persisted to cache in the root build
/// directory.
///
/// The format of the file store is subject to change and not part of its API.
class FileStore {
  FileStore({
    required this._cacheFile,
    required this._logger,
    this._strategy = FileStoreStrategy.hash,
    this._platform = const LocalPlatform(),
    this._clock = const SystemClock(),
  });

  final File _cacheFile;
  final Logger _logger;
  final FileStoreStrategy _strategy;
  final Platform _platform;
  final SystemClock _clock;

  final previousAssetKeys = HashMap<String, String>();
  final currentAssetKeys = HashMap<String, String>();
  final _previousMetadata = HashMap<String, _FileMetadata>();
  final _currentMetadata = HashMap<String, _FileMetadata>();

  // The name of the file which stores the file hashes.
  static const kFileCache = '.filecache';

  // The current version of the file cache storage format.
  static const _kVersion = 2;

  /// Read file hashes from disk.
  void initialize() {
    _logger.printTrace('Initializing file store');
    if (!_cacheFile.existsSync()) {
      return;
    }
    Uint8List data;
    try {
      data = _cacheFile.readAsBytesSync();
    } on FileSystemException catch (err) {
      _logger.printError(
        'Failed to read file store at ${_cacheFile.path} due to $err.\n'
        'Build artifacts will not be cached. Try clearing the cache directories '
        'with "flutter clean"',
      );
      return;
    }

    FileStorage fileStorage;
    try {
      fileStorage = FileStorage.fromBuffer(data);
    } on Exception catch (err) {
      _logger.printTrace('Filestorage format changed: $err');
      _cacheFile.deleteSync();
      return;
    }
    if (fileStorage.version != _kVersion) {
      _logger.printTrace('file cache format updating, clearing old hashes.');
      _cacheFile.deleteSync();
      return;
    }
    for (final FileHash fileHash in fileStorage.files) {
      previousAssetKeys[fileHash.path] = fileHash.hash;
      if (fileHash._metadata case final _FileMetadata metadata
          when _strategy == FileStoreStrategy.hash) {
        _previousMetadata[fileHash.path] = metadata;
      } else {
        _previousMetadata.remove(fileHash.path);
      }
    }
    _logger.printTrace('Done initializing file store');
  }

  /// Persist file marks to disk for a non-incremental build.
  void persist() {
    _logger.printTrace('Persisting file store');
    if (!_cacheFile.existsSync()) {
      _cacheFile.createSync(recursive: true);
    }
    final fileHashes = <FileHash>[];
    for (final MapEntry<String, String> entry in currentAssetKeys.entries) {
      fileHashes.add(FileHash._withMetadata(entry.key, entry.value, _currentMetadata[entry.key]));
    }
    final fileStorage = FileStorage(_kVersion, fileHashes);
    final List<int> buffer = fileStorage.toBuffer();
    try {
      _cacheFile.writeAsBytesSync(buffer);
    } on FileSystemException catch (err) {
      _logger.printError(
        'Failed to persist file store at ${_cacheFile.path} due to $err.\n'
        'Build artifacts will not be cached. Try clearing the cache directories '
        'with "flutter clean"',
      );
    }
    _logger.printTrace('Done persisting file store');
  }

  /// Reset `previousMarks` for an incremental build.
  void persistIncremental() {
    previousAssetKeys.clear();
    previousAssetKeys.addAll(currentAssetKeys);
    currentAssetKeys.clear();
    _previousMetadata
      ..clear()
      ..addAll(_currentMetadata);
    _currentMetadata.clear();
  }

  /// Computes a diff of the provided files and returns a list of files
  /// that were dirty.
  ///
  /// Set [useCachedHashes] to false for files just produced by a target.
  List<File> diffFileList(List<File> files, {bool useCachedHashes = true}) {
    final dirty = <File>[];
    switch (_strategy) {
      case FileStoreStrategy.hash:
        for (final file in files) {
          _hashFile(file, dirty, useCachedHashes: useCachedHashes);
        }
      case FileStoreStrategy.timestamp:
        for (final file in files) {
          _checkModification(file, dirty);
        }
    }
    return dirty;
  }

  void _checkModification(File file, List<File> dirty) {
    final String absolutePath = file.path;
    final String? previousTime = previousAssetKeys[absolutePath];

    // If the file is missing it is assumed to be dirty.
    if (!file.existsSync()) {
      currentAssetKeys.remove(absolutePath);
      previousAssetKeys.remove(absolutePath);
      dirty.add(file);
      return;
    }
    final modifiedTime = file.lastModifiedSync().toString();
    if (modifiedTime != previousTime) {
      dirty.add(file);
    }
    currentAssetKeys[absolutePath] = modifiedTime;
  }

  // 64k is the same sized buffer used by dart:io for `File.openRead`.
  static final _readBuffer = Uint8List(64 * 1024);

  // Keep hashing small files, where re-reading is cheap and same-size edits
  // within coarse timestamp resolution are more likely (e.g. Dart sources).
  @visibleForTesting
  static const int minCachedHashSize = 1024 * 1024;

  static _FileMetadata _metadataFor(FileStat stat) => (
    size: stat.size,
    modified: stat.modified.microsecondsSinceEpoch,
    changed: stat.changed.microsecondsSinceEpoch,
  );

  void _hashFile(File file, List<File> dirty, {required bool useCachedHashes}) {
    final String absolutePath = file.path;
    final String? previousHash = previousAssetKeys[absolutePath];
    final FileStat stat = file.statSync();
    // If the file is missing or no longer a regular file, it is dirty.
    if (stat.type != FileSystemEntityType.file) {
      currentAssetKeys.remove(absolutePath);
      previousAssetKeys.remove(absolutePath);
      _previousMetadata.remove(absolutePath);
      _currentMetadata.remove(absolutePath);
      dirty.add(file);
      return;
    }

    final int fileBytes = stat.size;
    // Use the status change time as well as the modification time so we can
    // detect files replaced or rewritten with a preserved modification time.
    // On Windows, FileStat.changed is creation time, so always hash instead.
    final _FileMetadata? metadata = !_platform.isWindows && fileBytes >= minCachedHashSize
        ? _metadataFor(stat)
        : null;
    if (useCachedHashes &&
        previousHash != null &&
        metadata != null &&
        metadata == _previousMetadata[absolutePath]) {
      currentAssetKeys[absolutePath] = previousHash;
      _currentMetadata[absolutePath] = metadata;
      return;
    }

    _currentMetadata.remove(absolutePath);
    // Do not cache a freshly written file: a same-size rewrite can land in
    // the same timestamp tick even after the post-read stat. Allow for the
    // two-second granularity of FAT modification times.
    final bool canCache;
    if (metadata == null) {
      canCache = false;
    } else {
      final DateTime cutoff = _clock.ago(const Duration(seconds: 2));
      canCache = stat.modified.isBefore(cutoff) && stat.changed.isBefore(cutoff);
    }
    final hash = Md5Hash();
    RandomAccessFile? openFile;
    var bytes = 0;
    try {
      openFile = file.openSync();
      while (bytes < fileBytes) {
        final int bytesRead = openFile.readIntoSync(_readBuffer);
        if (bytesRead == 0) {
          break;
        }
        hash.addChunk(_readBuffer, bytesRead);
        bytes += bytesRead;
      }
    } finally {
      openFile?.closeSync();
    }
    final digest = Digest(hash.finalize().buffer.asUint8List());
    final currentHash = digest.toString();
    if (currentHash != previousHash) {
      dirty.add(file);
    }
    currentAssetKeys[absolutePath] = currentHash;
    // Only trust the metadata for future builds if the file stayed stable
    // while its contents were being read.
    if (canCache && metadata != null && bytes == fileBytes) {
      final FileStat after = file.statSync();
      if (after.type == FileSystemEntityType.file && _metadataFor(after) == metadata) {
        _currentMetadata[absolutePath] = metadata;
      }
    }
  }
}
