// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'android_sdk.dart';
library;

import 'package:process/process.dart';

import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../context/tool_context.dart';

/// Disk evidence for the base Android SDK license (`licenses/android-sdk-license`).
///
/// [present] is positive evidence that a readable, non-empty regular base
/// license file exists, not proof that every package license (or rotated
/// license hash) is current.
enum AndroidBaseLicenseStatus { present, missing, unreadable, invalidLayout }

/// Helper for locating and invoking Google's `android` CLI binary (`android` on
/// POSIX, `android.exe` on Windows), bundled in `cmdline-tools` or standalone.
final class AndroidCli {
  const AndroidCli(this.executablePath);

  /// Normalized absolute path to the `android` (or `android.exe`) launcher.
  ///
  /// Final binary symlinks (e.g. Homebrew or winget shims) are preserved.
  final String executablePath;

  static const String _baseLicenseFileName = 'android-sdk-license';
  static const List<String> _legacyPosixToolsMarkers = <String>[
    'source.properties',
    'package.xml',
    'bin/sdkmanager',
    'lib/sdkmanager.jar',
  ];

  static final RegExp _posixSafeArg = RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$');
  // Excludes PowerShell metacharacters (`,`, `@`, `$`, `` ` ``, `%`, spaces, ASCII and curly quotes).
  static final RegExp _powerShellSafeArg = RegExp(r'^[A-Za-z0-9_+=:./\\-]+$');
  // PowerShell also treats Unicode curly single quotes as single-quote delimiters.
  static final RegExp _powerShellSingleQuote = RegExp("['\u2018\u2019\u201a\u201b]");

  /// Platform-specific executable name for the Android CLI.
  static String executableName(Platform platform) => platform.isWindows ? 'android.exe' : 'android';

  /// Locates a runnable standalone `android` CLI binary on `PATH`, or `null` if
  /// none is found.
  ///
  /// Usable even when no [AndroidSdk] has been located yet. Note that
  /// [AndroidSdkLocator] memoizes `null`, so initial-setup callers should call
  /// this before forcing the locator (or re-locate/use a fresh context after
  /// provisioning).
  ///
  /// Skips missing/unreadable files, broken symlinks, Windows matches outside
  /// `PATH` (since `where.exe` searches the current working directory first),
  /// deprecated POSIX `<sdk>/tools/android` scripts carrying legacy SDK
  /// markers, unresolvable `..` paths, and non-runnable binaries.
  static AndroidCli? locateStandalone({required ToolContext toolContext}) {
    final ToolContext(
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
      :ProcessManager processManager,
    ) = toolContext;

    final List<File> candidates;
    try {
      candidates = os.whichAll(executableName(platform));
    } on ToolExit catch (error) {
      // On Windows, `where` throws ToolExit when unavailable (e.g. System32
      // missing from PATH). Discovery of an optional tool must not fail builds.
      logger.printTrace('Unable to search PATH for Android CLI: $error');
      return null;
    } on ProcessException catch (error) {
      // On minimal POSIX hosts without `which`, `runSync` throws ProcessException.
      logger.printTrace('Unable to search PATH for Android CLI: $error');
      return null;
    }

    for (final candidate in candidates) {
      final bool? exists = ErrorHandlingFileSystem.noExitOnFailure<bool?>(() {
        try {
          return candidate.existsSync();
        } on FileSystemException catch (error) {
          logger.printTrace(
            'Skipping unreadable Android CLI candidate (${candidate.path}): ${_formatFsError(error)}',
          );
          return null;
        }
      });
      if (exists != true) {
        if (exists == false) {
          logger.printTrace('Skipping missing Android CLI candidate: ${candidate.path}');
        }
        continue;
      }
      if (platform.isWindows && !_isInWindowsPath(candidate.parent, platform)) {
        logger.printTrace(
          'Skipping Android CLI candidate outside PATH (e.g. current directory): ${candidate.path}',
        );
        continue;
      }
      final String? resolvedPath = ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
        try {
          return candidate.resolveSymbolicLinksSync();
        } on FileSystemException catch (error) {
          logger.printTrace(
            'Skipping Android CLI candidate with broken symlink (${candidate.path}): ${_formatFsError(error)}',
          );
          return null;
        }
      });
      if (resolvedPath == null) {
        continue;
      }
      if (_isLegacyPosixToolsScript(
        resolvedPath,
        fileSystem: candidate.fileSystem,
        platform: platform,
      )) {
        logger.printTrace(
          'Skipping deprecated Android SDK tools script: ${candidate.path} -> $resolvedPath',
        );
        continue;
      }
      final String? launcherPath = tryAbsoluteLauncherPath(candidate, logger: logger);
      if (launcherPath == null) {
        continue;
      }
      if (!canRunSafely(processManager, launcherPath, logger: logger)) {
        continue;
      }
      return AndroidCli(launcherPath);
    }
    return null;
  }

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
    final String abs = file.absolute.path;
    if (!fs.path.split(abs).contains('..')) {
      return fs.path.normalize(abs);
    }
    return ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        return fs.path.join(file.parent.resolveSymbolicLinksSync(), file.basename);
      } on FileSystemException catch (error) {
        logger.printTrace(
          'Unable to resolve Android CLI launcher path "$abs": ${_formatFsError(error)}',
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
    final String abs = sdkDirectory.absolute.path;
    if (!fs.path.split(abs).contains('..')) {
      return fs.path.normalize(abs);
    }
    return ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        return sdkDirectory.resolveSymbolicLinksSync();
      } on FileSystemException catch (error) {
        logger.printTrace(
          'Unable to resolve Android SDK directory "$abs": ${_formatFsError(error)}',
        );
        return null;
      }
    });
  }

  /// Returns a lexically normalized absolute path for a not-yet-existing
  /// [sdkDirectory] (e.g. initial SDK setup before the directory is created).
  static String normalizeSdkRootForSetup(Directory sdkDirectory) =>
      sdkDirectory.fileSystem.path.normalize(sdkDirectory.absolute.path);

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

  /// Builds a programmatic `android` CLI invocation with root flags placed
  /// before subcommand [args]. Always passes `--no-metrics`.
  ///
  /// When provided, [sdkRoot] should be normalized via
  /// [tryNormalizeExistingSdkRoot] or [normalizeSdkRootForSetup]. Do **not**
  /// pass an unchecked nullable [tryNormalizeExistingSdkRoot] result here:
  /// passing `null` intentionally omits `--sdk` and lets Android CLI choose its
  /// default SDK.
  List<String> command(List<String> args, {String? sdkRoot}) {
    return <String>[executablePath, '--no-metrics', if (sdkRoot != null) '--sdk=$sdkRoot', ...args];
  }

  /// Formats a copy-pasteable `android --sdk=<sdkRoot> sdk install platform-tools`
  /// command (omitting the internal `--no-metrics` flag used for programmatic
  /// invocations).
  ///
  /// On Windows this produces PowerShell syntax (`& ...` with single-quoted
  /// arguments, so `$`, `` ` ``, and `%` are not expanded and quoted executable
  /// paths are invoked rather than parsed as string expressions). Callers must
  /// label Windows output as PowerShell and print it with `wrap: false`.
  String formatInstallExample({required String sdkRoot, required Platform platform}) {
    final args = <String>[executablePath, '--sdk=$sdkRoot', 'sdk', 'install', 'platform-tools'];
    final String joined = args
        .map((String arg) => quoteForShell(arg, platform: platform))
        .join(' ');
    return platform.isWindows ? '& $joined' : joined;
  }

  /// Quotes a single argument for POSIX `sh` (on POSIX) or PowerShell (on Windows).
  static String quoteForShell(String arg, {required Platform platform}) {
    if (platform.isWindows) {
      if (arg.isNotEmpty && _powerShellSafeArg.hasMatch(arg)) {
        return arg;
      }
      return "'${arg.replaceAllMapped(_powerShellSingleQuote, (Match m) => '${m[0]}${m[0]}')}'";
    }
    if (arg.isNotEmpty && _posixSafeArg.hasMatch(arg)) {
      return arg;
    }
    return "'${arg.replaceAll("'", r"'\''")}'";
  }

  static String _formatFsError(FileSystemException error) {
    final String? osMessage = error.osError?.message;
    if (osMessage != null && osMessage.isNotEmpty) {
      return '${error.message}: $osMessage';
    }
    return error.message;
  }

  static bool _isInWindowsPath(Directory parentDir, Platform platform) {
    final FileSystem fs = parentDir.fileSystem;
    String? pathValue;
    for (final MapEntry<String, String> entry in platform.environment.entries) {
      if (entry.key.toLowerCase() == 'path') {
        pathValue = entry.value;
        break;
      }
    }
    if (pathValue == null || pathValue.isEmpty) {
      return false;
    }
    String unquote(String raw) {
      final String trimmed = raw.trim();
      if (trimmed.length >= 2 && trimmed.startsWith('"') && trimmed.endsWith('"')) {
        return trimmed.substring(1, trimmed.length - 1);
      }
      return trimmed;
    }

    final String target = fs.path.normalize(parentDir.absolute.path).toLowerCase();
    for (final String rawSegment in pathValue.split(';')) {
      final String entry = unquote(rawSegment);
      if (entry.isEmpty || fs.path.normalize(entry) == '.') {
        continue;
      }
      final String normalized = fs.path.normalize(fs.directory(entry).absolute.path).toLowerCase();
      if (normalized == target) {
        return true;
      }
    }
    return false;
  }

  static bool _isLegacyPosixToolsScript(
    String resolvedPath, {
    required FileSystem fileSystem,
    required Platform platform,
  }) {
    // The deprecated Windows SDK shipped `tools\android.bat`, never `android.exe`.
    if (platform.isWindows) {
      return false;
    }
    final File resolvedFile = fileSystem.file(fileSystem.path.normalize(resolvedPath));
    final Directory parent = resolvedFile.parent;
    if (parent.basename != 'tools') {
      return false;
    }
    return _legacyPosixToolsMarkers.any(
      (String marker) => fileSystem.isFileSync(fileSystem.path.join(parent.path, marker)),
    );
  }
}
