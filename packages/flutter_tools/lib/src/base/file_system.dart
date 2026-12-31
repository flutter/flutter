// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:file/local.dart' as local_fs;
import 'package:meta/meta.dart';

import 'common.dart';
import 'io.dart';
import 'logger.dart';
import 'platform.dart';
import 'process.dart';
import 'signals.dart';
import 'terminal.dart';

// package:file/local.dart must not be exported. This exposes LocalFileSystem,
// which we override to ensure that temporary directories are cleaned up when
// the tool is killed by a signal.
export 'package:file/file.dart';

/// Exception indicating that a file that was expected to exist was not found.
class FileNotFoundException implements IOException {
  const FileNotFoundException(this.path);

  final String path;

  @override
  String toString() => 'File not found: $path';
}

/// Various convenience file system methods.
class FileSystemUtils {
  FileSystemUtils({required this._fileSystem, required this._platform});

  final FileSystem _fileSystem;

  final Platform _platform;

  /// Appends a number to a filename in order to make it unique under a
  /// directory.
  File getUniqueFile(Directory dir, String baseName, String ext) {
    return _getUniqueFile(dir, baseName, ext);
  }

  /// Appends a number to a directory name in order to make it unique under a
  /// directory.
  Directory getUniqueDirectory(Directory dir, String baseName) {
    final FileSystem fs = dir.fileSystem;
    var i = 1;

    while (true) {
      final name = '${baseName}_${i.toString().padLeft(2, '0')}';
      final Directory directory = fs.directory(_fileSystem.path.join(dir.path, name));
      if (!directory.existsSync()) {
        return directory;
      }
      i += 1;
    }
  }

  /// Escapes [path].
  ///
  /// On Windows it replaces all '\' with '\\'. On other platforms, it returns the
  /// path unchanged.
  String escapePath(String path) {
    if (_platform.isWindows) {
      path = path.replaceAll(r'\', r'\\');
      if (path.startsWith(RegExp('[a-z]:'))) {
        // ensure that the drive letter is upper case see
        // https://youtrack.jetbrains.com/issue/IDEA-329756/Importing-symlinked-Gradle-included-build-fails#focus=Comments-27-11721320.0-0
        return path[0].toUpperCase() + path.substring(1);
      }
    }
    return path;
  }

  /// Returns true if the file system [entity] has not been modified since the
  /// latest modification to [referenceFile].
  ///
  /// Returns true, if [entity] does not exist.
  ///
  /// Returns false, if [entity] exists, but [referenceFile] does not.
  bool isOlderThanReference({required FileSystemEntity entity, required File referenceFile}) {
    if (!entity.existsSync()) {
      return true;
    }
    if (!referenceFile.existsSync()) {
      return false;
    }

    final DateTime referenceModified = referenceFile.statSync().modified;
    final DateTime entityModified = entity.statSync().modified;

    return referenceModified.isAfter(entityModified);
  }

  /// Return the absolute path of the user's home directory.
  String? get homeDirPath {
    String? path = _platform.isWindows
        ? _platform.environment['USERPROFILE']
        : _platform.environment['HOME'];
    if (path != null) {
      path = _fileSystem.path.absolute(path);
    }
    return path;
  }
}

/// Return a relative path if [fullPath] is contained by the cwd, else return an
/// absolute path.
String getDisplayPath(String fullPath, FileSystem fileSystem) {
  final String cwd = fileSystem.currentDirectory.path + fileSystem.path.separator;
  return fullPath.startsWith(cwd) ? fullPath.substring(cwd.length) : fullPath;
}

/// Creates `destDir` if needed, then recursively copies `srcDir` to
/// `destDir`, invoking [onFileCopied], if specified, for each
/// source/destination file pair.
///
/// Skips files if [shouldCopyFile] returns `false`.
/// Does not recurse over directories if [shouldCopyDirectory] returns `false`.
///
/// If [followLinks] is false, then any symbolic links found are reported as
/// [Link] objects, rather than as directories or files, and are not recursed into.
///
/// If [followLinks] is true, then working links are reported as directories or
/// files, depending on what they point to.
void copyDirectory(
  Directory srcDir,
  Directory destDir, {
  bool Function(File srcFile, File destFile)? shouldCopyFile,
  bool Function(Directory)? shouldCopyDirectory,
  void Function(File srcFile, File destFile)? onFileCopied,
  bool followLinks = true,
}) {
  if (!srcDir.existsSync()) {
    throw Exception('Source directory "${srcDir.path}" does not exist, nothing to copy');
  }

  if (!destDir.existsSync()) {
    destDir.createSync(recursive: true);
  }

  for (final FileSystemEntity entity in srcDir.listSync(followLinks: followLinks)) {
    final String newPath = destDir.fileSystem.path.join(destDir.path, entity.basename);
    if (entity is Link) {
      final Link newLink = destDir.fileSystem.link(newPath);
      newLink.createSync(entity.targetSync());
    } else if (entity is File) {
      final File newFile = destDir.fileSystem.file(newPath);
      if (shouldCopyFile != null && !shouldCopyFile(entity, newFile)) {
        continue;
      }
      newFile.writeAsBytesSync(entity.readAsBytesSync());
      onFileCopied?.call(entity, newFile);
    } else if (entity is Directory) {
      if (shouldCopyDirectory != null && !shouldCopyDirectory(entity)) {
        continue;
      }
      copyDirectory(
        entity,
        destDir.fileSystem.directory(newPath),
        shouldCopyFile: shouldCopyFile,
        onFileCopied: onFileCopied,
        followLinks: followLinks,
        shouldCopyDirectory: shouldCopyDirectory,
      );
    } else {
      throw Exception('${entity.path} is neither File nor Directory, was ${entity.runtimeType}');
    }
  }
}

File _getUniqueFile(Directory dir, String baseName, String ext) {
  final FileSystem fs = dir.fileSystem;
  var i = 1;

  while (true) {
    final name = '${baseName}_${i.toString().padLeft(2, '0')}.$ext';
    final File file = fs.file(dir.fileSystem.path.join(dir.path, name));
    if (!file.existsSync()) {
      file.createSync(recursive: true);
      return file;
    }
    i += 1;
  }
}

/// Appends a number to a filename in order to make it unique under a
/// directory.
File getUniqueFile(Directory dir, String baseName, String ext) {
  return _getUniqueFile(dir, baseName, ext);
}

/// This class extends [local_fs.LocalFileSystem] in order to clean up
/// directories and files that the tool creates under the system temporary
/// directory when the tool exits either normally or when killed by a signal.
class LocalFileSystem extends local_fs.LocalFileSystem {
  LocalFileSystem(this._signals, this._fatalSignals, this.shutdownHooks);

  @visibleForTesting
  LocalFileSystem.test({
    required Signals signals,
    List<ProcessSignal> fatalSignals = Signals.defaultExitSignals,
  }) : this(signals, fatalSignals, ShutdownHooks());

  Directory? _systemTemp;
  final _signalTokens = <ProcessSignal, Object>{};

  final ShutdownHooks shutdownHooks;

  // Indicates that `dispose()` has been invoked or some shutdown hook has executed,
  // resulting in the underlying temporary directory being cleaned up.
  bool get disposed => _disposed;
  var _disposed = false;

  Future<void> dispose() async {
    _tryToDeleteTemp();
    for (final MapEntry<ProcessSignal, Object> signalToken in _signalTokens.entries) {
      await _signals.removeHandler(signalToken.key, signalToken.value);
    }
    _signalTokens.clear();
  }

  final Signals _signals;
  final List<ProcessSignal> _fatalSignals;
  var _registeredShutdownHook = false;

  void _tryToDeleteTemp() {
    _disposed = true;
    try {
      if (_systemTemp?.existsSync() ?? false) {
        _systemTemp?.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // ignore
    }
    _systemTemp = null;
  }

  // This getter returns a fresh entry under /tmp, like
  // /tmp/flutter_tools.abcxyz, then the rest of the tool creates /tmp entries
  // under that, like /tmp/flutter_tools.abcxyz/flutter_build_stuff.123456.
  // Right before exiting because of a signal or otherwise, we delete
  // /tmp/flutter_tools.abcxyz, not the whole of /tmp.
  @override
  Directory get systemTempDirectory {
    if (_systemTemp == null || !_systemTemp!.existsSync()) {
      if (!superSystemTempDirectory.existsSync()) {
        throwToolExit(
          'Your system temp directory (${superSystemTempDirectory.path}) does not exist. '
          'Did you set an invalid override in your environment? See issue https://github.com/flutter/flutter/issues/74042 for more context.',
        );
      }
      _systemTemp = superSystemTempDirectory.createTempSync('flutter_tools.')
        ..createSync(recursive: true);
      if (_signalTokens.isEmpty) {
        // Make sure that the temporary directory is cleaned up if the tool is
        // killed by a signal.
        for (final ProcessSignal signal in _fatalSignals) {
          final Object token = _signals.addHandler(signal, (ProcessSignal _) {
            _tryToDeleteTemp();
          });
          _signalTokens[signal] = token;
        }
      }
      if (!_registeredShutdownHook) {
        _registeredShutdownHook = true;
        // Make sure that the temporary directory is cleaned up when the tool
        // exits normally.
        shutdownHooks.addShutdownHook(_tryToDeleteTemp);
      }
    }
    return _systemTemp!;
  }

  // This only exist because the memory file system does not support a systemTemp that does not exists #74042
  @visibleForTesting
  Directory get superSystemTempDirectory => super.systemTempDirectory;
}

// POSIX fcntl(F_SETLK) lock-contention errno values.
const _kLinuxEagain = 11;
const _kPosixEacces = 13;
const _kMacOSEagain = 35;

// Win32 LockFileEx lock-contention error codes.
const _kWindowsSharingViolation = 32;
const _kWindowsLockViolation = 33;

extension FileSystemLocking on FileSystem {
  /// Runs [scope] while holding an exclusive file lock on the file at [lockPath].
  ///
  /// The lock is released after [scope] completes, even if it throws.
  ///
  /// If the lock cannot be acquired immediately because another process holds
  /// it, it will retry every 50ms. If locking fails for a reason other than
  /// contention (for example, on network filesystems such as SMB that do not
  /// support advisory file locking), [scope] runs without holding a lock.
  Future<T> runLocked<T>({
    required String lockPath,
    required Platform platform,
    required FutureOr<T> Function() scope,
    Logger? logger,
    String? traceMessage,
    String? warningMessage,
  }) async {
    final File lockFile = file(lockPath);
    var printed = false;
    RandomAccessFile? openedFile;
    while (true) {
      try {
        lockFile.parent.createSync(recursive: true);
        openedFile = lockFile.openSync(mode: FileMode.write);
        openedFile.lockSync();
        break;
      } on UnimplementedError {
        logger?.printTrace(traceMessage ?? 'Locking not supported (UnimplementedError).');
        break;
      } on UnsupportedError {
        logger?.printTrace(traceMessage ?? 'Locking not supported (UnsupportedError).');
        break;
      } on FileSystemException catch (e) {
        final lockFailed = openedFile != null;
        if (openedFile != null) {
          try {
            openedFile.closeSync();
          } on FileSystemException {
            // Best-effort cleanup before retrying or proceeding without lock.
          }
          openedFile = null;
        }
        if (lockFailed) {
          final int? errorCode = e.osError?.errorCode;
          // Only proceed without the lock for errors known not to be contention. When
          // the OS error code is missing or the platform is unrecognized, keep retrying
          // as before.
          final bool shouldRetry = switch (errorCode) {
            null || OSError.noErrorCode => true,
            _ when platform.isMacOS => errorCode == _kPosixEacces || errorCode == _kMacOSEagain,
            _ when platform.isLinux => errorCode == _kLinuxEagain || errorCode == _kPosixEacces,
            _ when platform.isWindows =>
              errorCode == _kWindowsSharingViolation || errorCode == _kWindowsLockViolation,
            _ => true,
          };
          if (!shouldRetry) {
            logger?.printTrace(
              'Unable to acquire lock for ${lockFile.path} ($e); proceeding without lock.',
            );
            break;
          }
        }
        if (!printed) {
          final details = lockFailed ? '' : ' (Error: $e)';
          logger?.printTrace(
            traceMessage ?? 'Waiting to obtain lock of directory: ${lockFile.path}$details',
          );
          logger?.printWarning(
            warningMessage ?? 'Waiting for another flutter command to release the lock...',
            color: TerminalColor.grey,
            fatal: false,
          );
          printed = true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    try {
      return await scope();
    } finally {
      if (openedFile != null) {
        try {
          openedFile.closeSync();
        } on FileSystemException {} // ignore: empty_catches
      }
    }
  }
}

/// Provides access to [FileSystem].
abstract interface class FileSystemProvider {
  FileSystem get fs;
}

/// Provides access to [FileSystemUtils].
abstract interface class FileSystemUtilsProvider {
  FileSystemUtils get fileSystemUtils;
}
