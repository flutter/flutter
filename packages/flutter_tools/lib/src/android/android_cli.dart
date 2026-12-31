// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';

/// Disk evidence for the base Android SDK license (`licenses/android-sdk-license`).
///
/// [present] is positive evidence that a readable, non-empty regular base
/// license file exists, not proof that every package license (or rotated
/// license hash) is current.
enum AndroidBaseLicenseStatus { present, missing, unreadable, invalidLayout }

/// Helper for Google's `android` CLI binary (`android` on POSIX, `android.exe`
/// on Windows) bundled in `cmdline-tools`.
final class AndroidCli {
  const AndroidCli(this.executablePath);

  /// Normalized absolute path to the `android` (or `android.exe`) launcher.
  ///
  /// Final binary symlinks are preserved.
  final String executablePath;

  static const String _baseLicenseFileName = 'android-sdk-license';

  /// Platform-specific executable name for the Android CLI.
  static String executableName(Platform platform) => platform.isWindows ? 'android.exe' : 'android';

  /// Checks `processManager.canRun(executablePath)` inside
  /// [ErrorHandlingFileSystem.noExitOnFailure], converting [FileSystemException]
  /// and [ToolExit] into `false` with a trace log.
  static bool canRunSafely(
    ProcessManager processManager,
    String executablePath, {
    required Logger logger,
  }) {
    return ErrorHandlingFileSystem.noExitOnFailure<bool>(() {
      try {
        final bool runnable = processManager.canRun(executablePath);
        if (!runnable) {
          logger.printTrace('Skipping non-runnable executable: $executablePath');
        }
        return runnable;
      } on FileSystemException catch (error) {
        logger.printTrace(
          'Skipping executable whose runnability check failed ($executablePath): ${_formatFsError(error)}',
        );
        return false;
      } on ToolExit catch (error) {
        logger.printTrace(
          'Skipping executable whose runnability check failed ($executablePath): ${error.message}',
        );
        return false;
      }
    });
  }

  /// Returns an absolute, normalized path for [file] without dereferencing the
  /// final executable symlink. When `..` segments are present, resolves the
  /// parent directory so symlinks followed by `..` preserve OS semantics;
  /// returns `null` if resolution fails rather than silently collapsing to a
  /// potentially different lexical path.
  static String? tryAbsoluteLauncherPath(File file, {required Logger logger}) {
    final FileSystem fs = file.fileSystem;
    return ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        final String abs = fs.path.absolute(file.path);
        if (!fs.path.split(abs).contains('..')) {
          return fs.path.normalize(abs);
        }
        return fs.path.join(fs.file(abs).parent.resolveSymbolicLinksSync(), file.basename);
      } on FileSystemException catch (error) {
        logger.printTrace(
          'Unable to resolve Android CLI launcher path "${file.path}": ${_formatFsError(error)}',
        );
        return null;
      }
    });
  }

  /// Returns an absolute, normalized path for an existing [sdkDirectory],
  /// suitable for `--sdk=<path>` (older Android CLI releases crash in `Unzipper`
  /// when `--sdk` contains `.` or `..` segments).
  ///
  /// When `..` is present, resolves symlinks so `symlink/..` points to the same
  /// target the OS sees. Returns `null` if resolution fails (never silently
  /// falls back to a potentially different lexical path). Benign already-absolute
  /// paths without `..` (e.g. `/var/...` on macOS) are not dereferenced.
  static String? tryNormalizeExistingSdkRoot(Directory sdkDirectory, {required Logger logger}) {
    final FileSystem fs = sdkDirectory.fileSystem;
    return ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        final String abs = fs.path.absolute(sdkDirectory.path);
        if (!fs.path.split(abs).contains('..')) {
          return fs.path.normalize(abs);
        }
        return fs.directory(abs).resolveSymbolicLinksSync();
      } on FileSystemException catch (error) {
        logger.printTrace(
          'Unable to resolve Android SDK directory "${sdkDirectory.path}": ${_formatFsError(error)}',
        );
        return null;
      }
    });
  }

  /// Checks whether [sdkDirectory] contains a readable, non-empty regular
  /// `licenses/android-sdk-license` file (following symlinks to regular files).
  ///
  /// Opens the file and reads 1 byte so a stat-able but unreadable file (e.g.
  /// mode 000 inside a `0755` directory on POSIX) reports
  /// [AndroidBaseLicenseStatus.unreadable] rather than
  /// [AndroidBaseLicenseStatus.present]. Note: if an ancestor directory prevents
  /// stat-ing [sdkDirectory] itself, `typeSync` returns `notFound` and reports
  /// [AndroidBaseLicenseStatus.missing].
  static ({AndroidBaseLicenseStatus status, String? error}) checkBaseLicense(
    Directory sdkDirectory, {
    required Logger logger,
  }) {
    final FileSystem fs = sdkDirectory.fileSystem;
    final Directory licensesDir = sdkDirectory.childDirectory('licenses');
    final File licenseFile = licensesDir.childFile(_baseLicenseFileName);
    return ErrorHandlingFileSystem.noExitOnFailure<
      ({AndroidBaseLicenseStatus status, String? error})
    >(() {
      try {
        final FileSystemEntityType sdkType = fs.typeSync(sdkDirectory.path);
        if (sdkType == FileSystemEntityType.notFound) {
          if (fs.typeSync(sdkDirectory.path, followLinks: false) == FileSystemEntityType.link) {
            return (
              status: AndroidBaseLicenseStatus.invalidLayout,
              error: '"${sdkDirectory.path}" is a broken symbolic link.',
            );
          }
          return (status: AndroidBaseLicenseStatus.missing, error: null);
        }
        if (sdkType != FileSystemEntityType.directory) {
          return (
            status: AndroidBaseLicenseStatus.invalidLayout,
            error: 'Expected "${sdkDirectory.path}" to be a directory.',
          );
        }
        final FileSystemEntityType licensesType = fs.typeSync(licensesDir.path);
        if (licensesType == FileSystemEntityType.notFound) {
          if (fs.typeSync(licensesDir.path, followLinks: false) == FileSystemEntityType.link) {
            return (
              status: AndroidBaseLicenseStatus.invalidLayout,
              error: '"${licensesDir.path}" is a broken symbolic link.',
            );
          }
          // Probe sdkDirectory so an unreadable SDK root (e.g. chmod 000) or a
          // readable but non-searchable root (e.g. chmod 0444) containing
          // `licenses` reports `unreadable` instead of `missing`.
          final List<FileSystemEntity> sdkEntries = sdkDirectory.listSync();
          if (sdkEntries.any((FileSystemEntity entity) => entity.basename == 'licenses')) {
            return (
              status: AndroidBaseLicenseStatus.unreadable,
              error: 'Directory "${sdkDirectory.path}" is not searchable.',
            );
          }
          return (status: AndroidBaseLicenseStatus.missing, error: null);
        }
        if (licensesType != FileSystemEntityType.directory) {
          return (
            status: AndroidBaseLicenseStatus.invalidLayout,
            error: 'Expected "${licensesDir.path}" to be a directory.',
          );
        }
        final FileSystemEntityType licenseType = fs.typeSync(licenseFile.path);
        if (licenseType == FileSystemEntityType.file) {
          final RandomAccessFile handle = licenseFile.openSync();
          try {
            final int firstByte = handle.readByteSync();
            return (
              status: firstByte != -1
                  ? AndroidBaseLicenseStatus.present
                  : AndroidBaseLicenseStatus.missing,
              error: null,
            );
          } finally {
            handle.closeSync();
          }
        }
        if (licenseType == FileSystemEntityType.notFound) {
          if (fs.typeSync(licenseFile.path, followLinks: false) == FileSystemEntityType.link) {
            return (
              status: AndroidBaseLicenseStatus.invalidLayout,
              error: '"${licenseFile.path}" is a broken symbolic link.',
            );
          }
          // Probe licensesDir so an unreadable dir (e.g. chmod 000) or a
          // readable but non-searchable dir (e.g. chmod 0444) containing the
          // base license file reports `unreadable` instead of `missing`.
          final List<FileSystemEntity> entries = licensesDir.listSync();
          if (entries.any((FileSystemEntity entity) => entity.basename == _baseLicenseFileName)) {
            return (
              status: AndroidBaseLicenseStatus.unreadable,
              error: 'Directory "${licensesDir.path}" is not searchable.',
            );
          }
          return (status: AndroidBaseLicenseStatus.missing, error: null);
        }
        return (
          status: AndroidBaseLicenseStatus.invalidLayout,
          error: 'Expected "${licenseFile.path}" to be a regular file.',
        );
      } on FileSystemException catch (error) {
        final String detail = _formatFsError(error);
        logger.printTrace('Failed to read Android SDK license file: $detail');
        return (status: AndroidBaseLicenseStatus.unreadable, error: detail);
      }
    });
  }

  static String _formatFsError(FileSystemException error) {
    final String? osMessage = error.osError?.message;
    if (osMessage != null && osMessage.isNotEmpty) {
      return '${error.message}: $osMessage';
    }
    return error.message;
  }
}
