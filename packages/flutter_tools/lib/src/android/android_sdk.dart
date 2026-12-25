// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'application_package.dart';
library;

import 'package:process/process.dart';
// Legacy fallback for cmdline-tools < 23 (used by `_readPackageXmlRevision`).
import 'package:xml/xml.dart';

import '../base/common.dart';
import '../base/config.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/version.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import 'android_cli.dart';
import 'java.dart';

// ANDROID_SDK_ROOT is deprecated.
// See https://developer.android.com/studio/command-line/variables.html#envar
const kAndroidSdkRoot = 'ANDROID_SDK_ROOT';
const kAndroidHome = 'ANDROID_HOME';

// No official environment variable for the NDK root is documented:
// https://developer.android.com/tools/variables#envar
// The follow three seem to be most commonly used.
const kAndroidNdkHome = 'ANDROID_NDK_HOME';
const kAndroidNdkPath = 'ANDROID_NDK_PATH';
const kAndroidNdkRoot = 'ANDROID_NDK_ROOT';

final _numberedAndroidPlatformRe = RegExp(r'^android-([0-9]+)$');
final _sdkVersionRe = RegExp(r'^ro.build.version.sdk=([0-9]+)$');
// Legacy fallback for cmdline-tools < 23 (package revision & shim detection helpers).
// Matches e.g. `Pkg.Revision=23.0` or `Pkg.Revision = 19.0.1` in `source.properties`.
final _pkgRevisionRe = RegExp(r'^\s*Pkg\.Revision\s*=\s*(.+?)\s*$');
// Matches plain numeric version folder names like `23` or `23.0` (excluding
// archive build IDs such as `11076708` or suffixed names like `2024-backup`).
final _numericVersionDirRe = RegExp(r'^\d{1,3}(?:\.\d+)*$');
const _minAndroidCliCmdlineToolsMajor = 23;

enum _CmdlineToolsRevision { knownPre23, knownModern, unknown }

/// Reason a bundled `cmdline-tools` 23+ Android CLI installation cannot be run.
enum AndroidCliUnusableReason { notExecutable, incompleteInstallation }

/// SDK package-management tool selected for an [AndroidSdk].
sealed class AndroidSdkTool {
  const AndroidSdkTool();
}

/// A runnable Android CLI binary bundled in `cmdline-tools`.
final class AndroidCliTool extends AndroidSdkTool {
  const AndroidCliTool(this.cli);

  final AndroidCli cli;
}

/// Legacy `cmdline-tools` < 23 `sdkmanager` fallback.
///
/// Remove once the minimum supported `cmdline-tools` version is >= 23.
final class LegacySdkManagerTool extends AndroidSdkTool {
  const LegacySdkManagerTool(this.path);

  final String path;
}

/// A bundled `cmdline-tools` 23+ Android CLI installation that exists on disk
/// but cannot be run (and no runnable fallback was found).
final class UnusableAndroidCliTool extends AndroidSdkTool {
  const UnusableAndroidCliTool(this.path, this.reason);

  final String path;
  final AndroidCliUnusableReason reason;
}

// Android SDK layout:

// $ANDROID_HOME/platform-tools/adb

// $ANDROID_HOME/build-tools/19.1.0/aapt, dx, zipalign
// $ANDROID_HOME/build-tools/22.0.1/aapt
// $ANDROID_HOME/build-tools/23.0.2/aapt
// $ANDROID_HOME/build-tools/24.0.0-preview/aapt
// $ANDROID_HOME/build-tools/25.0.2/apksigner

// $ANDROID_HOME/platforms/android-22/android.jar
// $ANDROID_HOME/platforms/android-23/android.jar
// $ANDROID_HOME/platforms/android-N/android.jar
class AndroidSdk {
  AndroidSdk(Directory directory, {required this._toolContext, this._java})
    : directory = _anchorRootRelativeDirectory(directory);

  static String _anchorPathIfNeeded(FileSystem fs, String path) {
    if (!fs.path.isAbsolute(path) || fs.path.isRootRelative(path)) {
      return ErrorHandlingFileSystem.noExitOnFailure<String>(() {
        try {
          return fs.path.absolute(path);
        } on FileSystemException {
          return path;
        }
      });
    }
    return path;
  }

  static Directory _anchorRootRelativeDirectory(Directory directory) {
    final FileSystem fs = directory.fileSystem;
    if (!fs.path.isRootRelative(directory.path)) {
      return directory;
    }
    return fs.directory(_anchorPathIfNeeded(fs, directory.path));
  }

  /// The Android SDK root directory.
  final Directory directory;

  final Java? _java;
  final ToolContext _toolContext;

  FileSystem get _fileSystem => directory.fileSystem;

  var _sdkVersions = <AndroidSdkVersion>[];
  AndroidSdkVersion? _latestVersion;
  bool _reinitialized = false;

  void _ensureInitialized() {
    if (_reinitialized) {
      return;
    }
    _reinitialized = true;
    reinitialize();
  }

  /// Whether the `cmdline-tools` directory exists in the Android SDK.
  ///
  /// This is required to use the newest SDK manager which only works with
  /// the newer JDK.
  bool get cmdlineToolsAvailable => directory.childDirectory('cmdline-tools').existsSync();

  /// Whether the `platform-tools` or `cmdline-tools` directory exists in the Android SDK.
  ///
  /// It is possible to have an Android SDK folder that is missing this with
  /// the expectation that it will be downloaded later, e.g. by gradle or the
  /// sdkmanager. The [licensesAvailable] property should be used to determine
  /// whether the licenses are at least possibly accepted.
  bool get platformToolsAvailable =>
      cmdlineToolsAvailable || directory.childDirectory('platform-tools').existsSync();

  /// Whether the `licenses` directory exists in the Android SDK.
  ///
  /// The existence of this folder normally indicates that the SDK licenses have
  /// been accepted, e.g. via the sdkmanager, Android Studio, or by copying them
  /// from another workstation such as in CI scenarios. If these files are valid
  /// gradle or the sdkmanager will be able to download and use other parts of
  /// the SDK on demand.
  bool get licensesAvailable => directory.childDirectory('licenses').existsSync();

  static AndroidSdk? locateAndroidSdk({required ToolContext toolContext}) {
    final ToolContext(
      :Config config,
      :FileSystem fs,
      :FileSystemUtils fileSystemUtils,
      :Logger logger,
      :OperatingSystemUtils os,
      :Platform platform,
    ) = toolContext;

    String? findAndroidHomeDir() {
      String? androidHomeDir;
      if (config.containsKey('android-sdk')) {
        androidHomeDir = config.getValue('android-sdk') as String?;
      } else if (platform.environment.containsKey(kAndroidHome)) {
        androidHomeDir = platform.environment[kAndroidHome];
      } else if (platform.environment.containsKey(kAndroidSdkRoot)) {
        androidHomeDir = platform.environment[kAndroidSdkRoot];
      } else if (platform.isLinux) {
        if (fileSystemUtils.homeDirPath != null) {
          androidHomeDir = fs.path.join(fileSystemUtils.homeDirPath!, 'Android', 'Sdk');
        }
      } else if (platform.isMacOS) {
        if (fileSystemUtils.homeDirPath != null) {
          androidHomeDir = fs.path.join(fileSystemUtils.homeDirPath!, 'Library', 'Android', 'sdk');
        }
      } else if (platform.isWindows) {
        if (fileSystemUtils.homeDirPath != null) {
          androidHomeDir = fs.path.join(
            fileSystemUtils.homeDirPath!,
            'AppData',
            'Local',
            'Android',
            'sdk',
          );
        }
      }

      if (androidHomeDir != null) {
        final String candidateDir = _anchorPathIfNeeded(fs, androidHomeDir);
        if (validSdkDirectory(candidateDir, fileSystem: fs)) {
          return candidateDir;
        }
        final String subSdkDir = fs.path.join(candidateDir, 'sdk');
        if (validSdkDirectory(subSdkDir, fileSystem: fs)) {
          return subSdkDir;
        }
      }

      // in build-tools/$version/aapt
      for (File aaptBin in os.whichAll('aapt')) {
        if (!aaptBin.existsSync()) {
          continue;
        }
        // Make sure we're using the aapt from the SDK.
        aaptBin = fs.file(aaptBin.resolveSymbolicLinksSync());
        final String dir = aaptBin.parent.parent.parent.path;
        if (validSdkDirectory(dir, fileSystem: fs)) {
          return dir;
        }
      }

      // in platform-tools/adb
      for (File adbBin in os.whichAll('adb')) {
        if (!adbBin.existsSync()) {
          continue;
        }
        // Make sure we're using the adb from the SDK.
        adbBin = fs.file(adbBin.resolveSymbolicLinksSync());
        final String dir = adbBin.parent.parent.path;
        if (validSdkDirectory(dir, fileSystem: fs)) {
          return dir;
        }
      }

      return null;
    }

    final String? androidHomeDir = findAndroidHomeDir();
    if (androidHomeDir == null) {
      // No dice.
      logger.printTrace('Unable to locate an Android SDK.');
      return null;
    }

    return AndroidSdk(
      fs.directory(_anchorPathIfNeeded(fs, androidHomeDir)),
      toolContext: toolContext,
    );
  }

  static bool validSdkDirectory(String dir, {required FileSystem fileSystem}) {
    return sdkDirectoryHasLicenses(dir, fileSystem: fileSystem) ||
        sdkDirectoryHasPlatformTools(dir, fileSystem: fileSystem);
  }

  static bool sdkDirectoryHasPlatformTools(String dir, {required FileSystem fileSystem}) {
    return fileSystem.isDirectorySync(fileSystem.path.join(dir, 'platform-tools'));
  }

  static bool sdkDirectoryHasLicenses(String dir, {required FileSystem fileSystem}) {
    return fileSystem.isDirectorySync(fileSystem.path.join(dir, 'licenses'));
  }

  List<AndroidSdkVersion> get sdkVersions {
    _ensureInitialized();
    return _sdkVersions;
  }

  AndroidSdkVersion? get latestVersion {
    _ensureInitialized();
    return _latestVersion;
  }

  late final String? adbPath = getPlatformToolsPath(
    _toolContext.platform.isWindows ? 'adb.exe' : 'adb',
  );

  String? get emulatorPath => getEmulatorPath();

  String? get avdManagerPath => getAvdManagerPath();

  /// Locate the path for storing AVD emulator images. Returns null if none found.
  String? getAvdPath() {
    final Platform platform = _toolContext.platform;
    final String? avdHome = platform.environment['ANDROID_AVD_HOME'];
    final String? home = platform.environment['HOME'];
    final searchPaths = <String>[
      ?avdHome,
      if (home != null) _fileSystem.path.join(home, '.android', 'avd'),
    ];

    if (platform.isWindows) {
      final String? homeDrive = platform.environment['HOMEDRIVE'];
      final String? homePath = platform.environment['HOMEPATH'];

      if (homeDrive != null && homePath != null) {
        // Can't use path.join for HOMEDRIVE/HOMEPATH
        // https://github.com/dart-lang/path/issues/37
        final String home = homeDrive + homePath;
        searchPaths.add(_fileSystem.path.join(home, '.android', 'avd'));
      }
    }

    for (final searchPath in searchPaths) {
      if (_fileSystem.directory(searchPath).existsSync()) {
        return searchPath;
      }
    }
    return null;
  }

  Directory get _platformsDir => directory.childDirectory('platforms');

  Iterable<Directory> get _platforms {
    Iterable<Directory> platforms = <Directory>[];
    if (_platformsDir.existsSync()) {
      platforms = _platformsDir.listSync().whereType<Directory>();
    }
    return platforms;
  }

  /// Validate the Android SDK. This returns an empty list if there are no
  /// issues; otherwise, it returns a list of issues found.
  List<String> validateSdkWellFormed() {
    final ProcessManager processManager = _toolContext.processManager;
    if (adbPath == null || !processManager.canRun(adbPath)) {
      return <String>['Android SDK file not found: ${adbPath ?? 'adb'}.'];
    }

    if (sdkVersions.isEmpty || latestVersion == null) {
      final msg = StringBuffer('No valid Android SDK platforms found in ${_platformsDir.path}.');
      if (_platforms.isEmpty) {
        msg.write(' Directory was empty.');
      } else {
        msg.write(' Candidates were:\n');
        msg.write(_platforms.map((Directory dir) => '  - ${dir.basename}').join('\n'));
      }
      return <String>[msg.toString()];
    }

    if (directory.absolute.path.contains(' ')) {
      final androidSdkSpaceWarning =
          'Android SDK location currently '
          'contains spaces, which is not supported by the Android SDK as it '
          'causes problems with NDK tools. Try moving it from '
          '${directory.absolute.path} to a path without spaces.';
      return <String>[androidSdkSpaceWarning];
    }

    return latestVersion!.validateSdkWellFormed();
  }

  String? getPlatformToolsPath(String binaryName) {
    final File cmdlineToolsBinary = directory.childDirectory('cmdline-tools').childFile(binaryName);
    if (cmdlineToolsBinary.existsSync()) {
      return cmdlineToolsBinary.path;
    }
    final File platformToolBinary = directory
        .childDirectory('platform-tools')
        .childFile(binaryName);
    if (platformToolBinary.existsSync()) {
      return platformToolBinary.path;
    }
    return null;
  }

  String? getEmulatorPath() {
    final Platform platform = _toolContext.platform;
    final binaryName = platform.isWindows ? 'emulator.exe' : 'emulator';
    // Emulator now lives inside "emulator" but used to live inside "tools" so
    // try both.
    final searchFolders = <String>['emulator', 'tools'];
    for (final folder in searchFolders) {
      final File file = directory.childDirectory(folder).childFile(binaryName);
      if (file.existsSync()) {
        return file.path;
      }
    }
    return null;
  }

  String? getCmdlineToolsPath(
    String binaryName, {
    bool skipOldTools = false,
    bool Function(File)? where,
  }) {
    bool matches(File file) => file.existsSync() && (where == null || where(file));

    // First look for the latest version of the command-line tools
    final File cmdlineToolsLatestBinary = directory
        .childDirectory('cmdline-tools')
        .childDirectory('latest')
        .childDirectory('bin')
        .childFile(binaryName);
    if (matches(cmdlineToolsLatestBinary)) {
      return cmdlineToolsLatestBinary.path;
    }

    // Next look for the highest version of the command-line tools
    final Directory cmdlineToolsDir = directory.childDirectory('cmdline-tools');
    if (cmdlineToolsDir.existsSync()) {
      final cmdlineTools = <Version>[
        ...cmdlineToolsDir.listSync().whereType<Directory>().map((Directory subDirectory) {
          try {
            return Version.parse(subDirectory.basename);
          } on Exception {
            return null;
          }
        }).whereType<Version>(),
      ]..sort();

      for (final Version cmdlineToolsVersion in cmdlineTools.reversed) {
        final File cmdlineToolsBinary = directory
            .childDirectory('cmdline-tools')
            .childDirectory(cmdlineToolsVersion.toString())
            .childDirectory('bin')
            .childFile(binaryName);
        if (matches(cmdlineToolsBinary)) {
          return cmdlineToolsBinary.path;
        }
      }
    }
    if (skipOldTools) {
      return null;
    }

    // Finally fallback to the old SDK tools
    final File toolsBinary = directory
        .childDirectory('tools')
        .childDirectory('bin')
        .childFile(binaryName);
    if (matches(toolsBinary)) {
      return toolsBinary.path;
    }

    return null;
  }

  String? getAvdManagerPath() {
    final Platform platform = _toolContext.platform;
    return getCmdlineToolsPath(platform.isWindows ? 'avdmanager.bat' : 'avdmanager');
  }

  /// From https://developer.android.com/ndk/guides/other_build_systems.
  static const _llvmHostDirectoryName = <String, String>{
    'macos': 'darwin-x86_64',
    'linux': 'linux-x86_64',
    'windows': 'windows-x86_64',
  };

  /// Locates the binary path for an NDK binary.
  ///
  /// The order of resolution is as follows:
  ///
  /// 1. If [Config] defines an `'android-ndk'` use that.
  /// 2. If the environment variable `ANDROID_NDK_HOME` is defined, use that.
  /// 3. If the environment variable `ANDROID_NDK_PATH` is defined, use that.
  /// 4. If the environment variable `ANDROID_NDK_ROOT` is defined, use that.
  /// 5. Look for the default install location inside the Android SDK:
  ///    [directory]/ndk/\<version\>/. If multiple versions exist, use the
  ///    newest.
  Iterable<Directory> getNdkDirectoriesInResolutionOrder() {
    final ToolContext(:Config config, :Platform platform) = _toolContext;
    final ndkDirectories = <Directory>[];
    String? androidNdkHomeDir;
    if (config.containsKey('android-ndk')) {
      androidNdkHomeDir = config.getValue('android-ndk') as String?;
    } else if (platform.environment.containsKey(kAndroidNdkHome)) {
      androidNdkHomeDir = platform.environment[kAndroidNdkHome];
    } else if (platform.environment.containsKey(kAndroidNdkPath)) {
      androidNdkHomeDir = platform.environment[kAndroidNdkPath];
    } else if (platform.environment.containsKey(kAndroidNdkRoot)) {
      androidNdkHomeDir = platform.environment[kAndroidNdkRoot];
    }
    if (androidNdkHomeDir != null) {
      ndkDirectories.add(directory.fileSystem.directory(androidNdkHomeDir));
    }

    // Look for the default install location of the NDK inside the Android
    // SDK when installed through `sdkmanager` or Android studio.
    final Directory ndk = directory.childDirectory('ndk');
    if (!ndk.existsSync()) {
      return ndkDirectories;
    }
    final ndkVersions = <Version>[
      ...ndk.listSync().map((FileSystemEntity entity) {
        try {
          return Version.parse(entity.basename);
        } on Exception {
          return null;
        }
      }).whereType<Version>(),
      // Use latest NDK first.
    ]..sort((Version a, Version b) => -a.compareTo(b));
    for (final ndkVersion in ndkVersions) {
      ndkDirectories.add(ndk.childDirectory(ndkVersion.toString()));
    }
    return ndkDirectories;
  }

  String? getNdkBinaryPath(String binaryName) {
    final Platform platform = _toolContext.platform;
    for (final Directory androidNdkHomeDir in getNdkDirectoriesInResolutionOrder()) {
      final File executable = androidNdkHomeDir
          .childDirectory('toolchains')
          .childDirectory('llvm')
          .childDirectory('prebuilt')
          .childDirectory(_llvmHostDirectoryName[platform.operatingSystem]!)
          .childDirectory('bin')
          .childFile(binaryName);
      if (executable.existsSync()) {
        // LLVM missing in this NDK version.
        return executable.path;
      }
    }
    return null;
  }

  String? getNdkClangPath() {
    final Platform platform = _toolContext.platform;
    return getNdkBinaryPath(platform.isWindows ? 'clang.exe' : 'clang');
  }

  String? getNdkArPath() {
    final Platform platform = _toolContext.platform;
    return getNdkBinaryPath(platform.isWindows ? 'llvm-ar.exe' : 'llvm-ar');
  }

  String? getNdkLdPath() {
    final Platform platform = _toolContext.platform;
    return getNdkBinaryPath(platform.isWindows ? 'ld.lld.exe' : 'ld.lld');
  }

  /// Sets up various paths used internally.
  ///
  /// This method should be called in a case where the tooling may have updated
  /// SDK artifacts, such as after running a gradle build.
  void reinitialize() {
    final ProcessManager processManager = _toolContext.processManager;
    _reinitialized = true;
    var buildTools = <Version>[]; // 19.1.0, 22.0.1, ...

    final Directory buildToolsDir = directory.childDirectory('build-tools');
    if (buildToolsDir.existsSync()) {
      buildTools = buildToolsDir
          .listSync()
          .map((FileSystemEntity entity) {
            try {
              return Version.parse(entity.basename);
            } on Exception {
              return null;
            }
          })
          .whereType<Version>()
          .toList();
    }

    // Match up platforms with the best corresponding build-tools.
    _sdkVersions = _platforms
        .map<AndroidSdkVersion?>((Directory platformDir) {
          final String platformName = platformDir.basename;
          int platformVersion;

          try {
            final Match? numberedVersion = _numberedAndroidPlatformRe.firstMatch(platformName);
            if (numberedVersion != null) {
              platformVersion = int.parse(numberedVersion.group(1)!);
            } else {
              final String buildProps = platformDir.childFile('build.prop').readAsStringSync();
              final Iterable<Match> versionMatches = const LineSplitter()
                  .convert(buildProps)
                  .map<RegExpMatch?>(_sdkVersionRe.firstMatch)
                  .whereType<Match>();

              if (versionMatches.isEmpty) {
                return null;
              }

              final String? versionString = versionMatches.first.group(1);
              if (versionString == null) {
                return null;
              }
              platformVersion = int.parse(versionString);
            }
          } on Exception {
            return null;
          }

          Version? buildToolsVersion = Version.primary(
            buildTools.where((Version version) {
              return version.major == platformVersion;
            }).toList(),
          );

          buildToolsVersion ??= Version.primary(buildTools);

          if (buildToolsVersion == null) {
            return null;
          }

          return AndroidSdkVersion._(
            this,
            buildToolsVersion: buildToolsVersion,
            fileSystem: directory.fileSystem,
            platformName: platformName,
            processManager: processManager,
            sdkLevel: platformVersion,
          );
        })
        .whereType<AndroidSdkVersion>()
        .toList();

    _sdkVersions.sort();

    _latestVersion = _sdkVersions.isEmpty ? null : _sdkVersions.last;
  }

  String? _safeCmdlineToolsPath(String binaryName, {bool Function(File)? where}) {
    return ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        return getCmdlineToolsPath(binaryName, skipOldTools: true, where: where);
      } on FileSystemException catch (error) {
        _toolContext.logger.printTrace('Unable to search cmdline-tools for "$binaryName": $error');
        return null;
      }
    });
  }

  ({AndroidCli? runnable, String? unrunnablePath}) _findBundledAndroidCli() {
    final Platform platform = _toolContext.platform;
    final ProcessManager processManager = _toolContext.processManager;
    final Logger logger = _toolContext.logger;
    AndroidCli? runnable;
    String? unrunnablePath;
    _safeCmdlineToolsPath(
      AndroidCli.executableName(platform),
      where: (File file) {
        // cmdline-tools < 23 (e.g. 22.0) can ship a preview `android` binary
        // alongside the real Java `sdkmanager`. Keep confirmed pre-23 packages
        // on legacy `sdkmanager` rather than selecting their preview launcher.
        if (_classifyCmdlineToolsPackage(file.parent.parent) == _CmdlineToolsRevision.knownPre23) {
          return false;
        }
        final String? launcherPath = AndroidCli.tryAbsoluteLauncherPath(file, logger: logger);
        if (launcherPath == null) {
          return false;
        }
        if (AndroidCli.canRunSafely(processManager, launcherPath, logger: logger)) {
          runnable = AndroidCli(launcherPath);
          return true;
        }
        unrunnablePath ??= launcherPath;
        return false;
      },
    );
    return (runnable: runnable, unrunnablePath: unrunnablePath);
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  _CmdlineToolsRevision _classifyCmdlineToolsPackage(Directory pkgDir) {
    // 1. Package revision metadata outranks folder-name and companion heuristics.
    final _CmdlineToolsRevision sourcePropsRevision = _readSourcePropertiesRevision(pkgDir);
    final _CmdlineToolsRevision packageXmlRevision = _readPackageXmlRevision(pkgDir);
    if (sourcePropsRevision == _CmdlineToolsRevision.knownModern ||
        packageXmlRevision == _CmdlineToolsRevision.knownModern) {
      return _CmdlineToolsRevision.knownModern;
    }
    if (sourcePropsRevision == _CmdlineToolsRevision.knownPre23 ||
        packageXmlRevision == _CmdlineToolsRevision.knownPre23) {
      return _CmdlineToolsRevision.knownPre23;
    }

    // 2. Folder-name fallback when metadata is missing/unusable. Check the
    //    lexical directory name first, then its resolved symlink target (so a
    //    symlinked `latest -> 23.0` or `latest -> 22.0` is classified accurately
    //    without dereferencing the launcher binary itself).
    final _CmdlineToolsRevision? lexicalRevision = _parseVersionDirName(pkgDir.basename);
    if (lexicalRevision != null) {
      return lexicalRevision;
    }
    final String? resolvedPkgPath = ErrorHandlingFileSystem.noExitOnFailure<String?>(() {
      try {
        return pkgDir.resolveSymbolicLinksSync();
      } on FileSystemException {
        return null;
      }
    });
    if (resolvedPkgPath != null) {
      final _CmdlineToolsRevision? resolvedRevision = _parseVersionDirName(
        pkgDir.fileSystem.path.basename(resolvedPkgPath),
      );
      if (resolvedRevision != null) {
        return resolvedRevision;
      }
    }
    return _CmdlineToolsRevision.unknown;
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  _CmdlineToolsRevision? _parseVersionDirName(String dirName) {
    if (!_numericVersionDirRe.hasMatch(dirName)) {
      return null;
    }
    final Version? dirVersion = Version.parse(dirName);
    if (dirVersion == null) {
      return null;
    }
    return dirVersion.major >= _minAndroidCliCmdlineToolsMajor
        ? _CmdlineToolsRevision.knownModern
        : _CmdlineToolsRevision.knownPre23;
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  bool _hasCompanionAndroidLauncher(Directory binDir) {
    final Platform platform = _toolContext.platform;
    final FileSystem fs = binDir.fileSystem;
    final String cliExecutable = AndroidCli.executableName(platform);
    return ErrorHandlingFileSystem.noExitOnFailure<bool>(() {
      try {
        if (fs.typeSync(binDir.childFile(cliExecutable).path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          return true;
        }
        if (platform.isWindows &&
            fs.typeSync(binDir.childFile('android.bat').path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          return true;
        }
        return false;
      } on FileSystemException {
        return false;
      }
    });
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  bool _isModernCmdlineToolsShim(File sdkManagerFile) {
    final Directory binDir = sdkManagerFile.parent;
    final Directory pkgDir = binDir.parent;
    return switch (_classifyCmdlineToolsPackage(pkgDir)) {
      _CmdlineToolsRevision.knownModern => true,
      _CmdlineToolsRevision.knownPre23 => false,
      _CmdlineToolsRevision.unknown => _hasCompanionAndroidLauncher(binDir),
    };
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  _CmdlineToolsRevision _readSourcePropertiesRevision(Directory pkgDir) {
    final File propsFile = pkgDir.childFile('source.properties');
    return ErrorHandlingFileSystem.noExitOnFailure<_CmdlineToolsRevision>(() {
      try {
        if (!propsFile.existsSync()) {
          return _CmdlineToolsRevision.unknown;
        }
        for (final String line in propsFile.readAsLinesSync()) {
          final RegExpMatch? match = _pkgRevisionRe.firstMatch(line);
          if (match == null) {
            continue;
          }
          final Version? version = Version.parse(match.group(1));
          if (version == null) {
            return _CmdlineToolsRevision.unknown;
          }
          return version.major >= _minAndroidCliCmdlineToolsMajor
              ? _CmdlineToolsRevision.knownModern
              : _CmdlineToolsRevision.knownPre23;
        }
        return _CmdlineToolsRevision.unknown;
      } on FileSystemException {
        return _CmdlineToolsRevision.unknown;
      } on FormatException {
        return _CmdlineToolsRevision.unknown;
      }
    });
  }

  // Legacy helper for cmdline-tools < 23 fallback.
  _CmdlineToolsRevision _readPackageXmlRevision(Directory pkgDir) {
    final File xmlFile = pkgDir.childFile('package.xml');
    return ErrorHandlingFileSystem.noExitOnFailure<_CmdlineToolsRevision>(() {
      try {
        if (!xmlFile.existsSync()) {
          return _CmdlineToolsRevision.unknown;
        }
        final document = XmlDocument.parse(xmlFile.readAsStringSync());
        for (final XmlElement localPackage in document.findAllElements(
          'localPackage',
          namespace: '*',
        )) {
          final String? majorText = localPackage
              .getElement('revision', namespace: '*')
              ?.getElement('major', namespace: '*')
              ?.innerText
              .trim();
          final int? major = majorText == null ? null : int.tryParse(majorText);
          if (major != null) {
            return major >= _minAndroidCliCmdlineToolsMajor
                ? _CmdlineToolsRevision.knownModern
                : _CmdlineToolsRevision.knownPre23;
          }
        }
        return _CmdlineToolsRevision.unknown;
      } on FileSystemException {
        return _CmdlineToolsRevision.unknown;
      } on FormatException {
        return _CmdlineToolsRevision.unknown;
      } on XmlException {
        return _CmdlineToolsRevision.unknown;
      }
    });
  }

  /// Resolves the SDK tool for NDK provisioning in precedence order:
  /// 1. Runnable `android` CLI bundled in `cmdline-tools` >= 23 (`latest`, then
  ///    descending version).
  /// 2. Runnable legacy `sdkmanager` (`cmdline-tools` < 23), excluding
  ///    `cmdline-tools` 23+ shims.
  ///
  /// Returns [UnusableAndroidCliTool] if a bundled `cmdline-tools` 23+ Android
  /// CLI exists but cannot be run (and step 2 found nothing), or `null` if
  /// no SDK management tool is available.
  AndroidSdkTool? resolveSdkTool() {
    final ({AndroidCli? runnable, String? unrunnablePath}) bundled = _findBundledAndroidCli();
    if (bundled.runnable case final AndroidCli cli) {
      return AndroidCliTool(cli);
    }
    // Legacy fallback for cmdline-tools < 23.
    final Platform platform = _toolContext.platform;
    final ProcessManager processManager = _toolContext.processManager;
    final Logger logger = _toolContext.logger;
    final sdkManagerExecutable = platform.isWindows ? 'sdkmanager.bat' : 'sdkmanager';
    File? firstSkippedShim;
    final String? legacySdkManager = _safeCmdlineToolsPath(
      sdkManagerExecutable,
      where: (File file) {
        if (_isModernCmdlineToolsShim(file)) {
          firstSkippedShim ??= file;
          return false;
        }
        return AndroidCli.canRunSafely(
          processManager,
          _anchorPathIfNeeded(_fileSystem, file.path),
          logger: logger,
        );
      },
    );
    if (legacySdkManager != null) {
      return LegacySdkManagerTool(_anchorPathIfNeeded(_fileSystem, legacySdkManager));
    }
    if (bundled.unrunnablePath case final String launcherPath) {
      return UnusableAndroidCliTool(launcherPath, AndroidCliUnusableReason.notExecutable);
    }
    if (firstSkippedShim case final File shim) {
      return UnusableAndroidCliTool(
        shim.parent.parent.path,
        AndroidCliUnusableReason.incompleteInstallation,
      );
    }
    return null;
  }

  /// Returns the filesystem path of the Android SDK manager tool.
  ///
  /// Legacy `sdkmanager` lookup (does not filter `cmdline-tools` >= 23 shims).
  /// Prefer [resolveSdkTool] when selecting between Android CLI and legacy
  /// `sdkmanager`; remove once minimum `cmdline-tools` is >= 23.
  String? get sdkManagerPath {
    final Platform platform = _toolContext.platform;
    final executable = platform.isWindows ? 'sdkmanager.bat' : 'sdkmanager';
    return getCmdlineToolsPath(executable, skipOldTools: true);
  }

  /// Returns the version of the Android SDK manager tool or null if not found.
  ///
  /// Legacy `sdkmanager` lookup (does not filter `cmdline-tools` >= 23 shims).
  /// Prefer [resolveSdkTool] when selecting between Android CLI and legacy
  /// `sdkmanager`; remove once minimum `cmdline-tools` is >= 23.
  String? get sdkManagerVersion {
    final ToolContext(:Logger logger, :ProcessManager processManager, :ProcessUtils processUtils) =
        _toolContext;
    if (sdkManagerPath == null || !processManager.canRun(sdkManagerPath)) {
      throwToolExit(
        'Android sdkmanager not found. Update to the latest Android SDK and ensure that '
        'the cmdline-tools are installed to resolve this.',
      );
    }
    final RunResult result = processUtils.runSync(<String>[
      sdkManagerPath!,
      '--version',
    ], environment: _java?.environment);
    if (result.exitCode != 0) {
      logger.printTrace(
        'sdkmanager --version failed: exitCode: ${result.exitCode} stdout: ${result.stdout} stderr: ${result.stderr}',
      );
      return null;
    }
    return result.stdout.trim();
  }

  @override
  String toString() => 'AndroidSdk: $directory';
}

class AndroidSdkVersion implements Comparable<AndroidSdkVersion> {
  AndroidSdkVersion._(
    this.sdk, {
    required this.buildToolsVersion,
    required this._fileSystem,
    required this.platformName,
    required this._processManager,
    required this.sdkLevel,
  });

  final AndroidSdk sdk;
  final int sdkLevel;
  final String platformName;
  final Version buildToolsVersion;

  final FileSystem _fileSystem;
  final ProcessManager _processManager;

  String get buildToolsVersionName => buildToolsVersion.toString();

  String get androidJarPath => getPlatformsPath('android.jar');

  /// Return the path to the android application package tool.
  ///
  /// This is used to dump the xml in order to launch built android applications.
  ///
  /// See also:
  ///   * [AndroidApk.fromApk], which depends on this to determine application identifiers.
  String get aaptPath => getBuildToolsPath('aapt');

  List<String> validateSdkWellFormed() {
    final String? existsAndroidJarPath = _exists(androidJarPath);
    if (existsAndroidJarPath != null) {
      return <String>[existsAndroidJarPath];
    }

    final String? canRunAaptPath = _canRun(aaptPath);
    if (canRunAaptPath != null) {
      return <String>[canRunAaptPath];
    }

    return <String>[];
  }

  String getPlatformsPath(String itemName) {
    return sdk.directory
        .childDirectory('platforms')
        .childDirectory(platformName)
        .childFile(itemName)
        .path;
  }

  String getBuildToolsPath(String binaryName) {
    return sdk.directory
        .childDirectory('build-tools')
        .childDirectory(buildToolsVersionName)
        .childFile(binaryName)
        .path;
  }

  @override
  int compareTo(AndroidSdkVersion other) => sdkLevel - other.sdkLevel;

  @override
  String toString() =>
      '[${sdk.directory}, SDK version $sdkLevel, build-tools $buildToolsVersionName]';

  String? _exists(String path) {
    if (!_fileSystem.isFileSync(path)) {
      return 'Android SDK file not found: $path.';
    }
    return null;
  }

  String? _canRun(String path) {
    if (!_processManager.canRun(path)) {
      return 'Android SDK file not found: $path.';
    }
    return null;
  }
}

/// Locates and caches the host [AndroidSdk], if installed.
abstract interface class AndroidSdkLocator {
  /// Creates a locator backed by a lazy [locate] callback (memoized on first read).
  factory AndroidSdkLocator(AndroidSdk? Function() locate) = _LazyAndroidSdkLocator;

  /// Creates a locator returning a fixed [androidSdk] value.
  const factory AndroidSdkLocator.fixed(AndroidSdk? androidSdk) = _FixedAndroidSdkLocator;

  /// The discovered [AndroidSdk], or `null` if none is installed.
  AndroidSdk? get androidSdk;
}

final class _LazyAndroidSdkLocator implements AndroidSdkLocator {
  _LazyAndroidSdkLocator(this._locate);

  final AndroidSdk? Function() _locate;

  @override
  late final AndroidSdk? androidSdk = _locate();
}

final class _FixedAndroidSdkLocator implements AndroidSdkLocator {
  const _FixedAndroidSdkLocator(this.androidSdk);

  @override
  final AndroidSdk? androidSdk;
}

/// Provides access to [AndroidSdkLocator] from a composable context.
abstract interface class AndroidSdkLocatorProvider {
  AndroidSdkLocator get androidSdkLocator;
}
