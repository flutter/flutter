// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'java.dart';
library;

import 'package:meta/meta.dart';
import 'package:process/process.dart';

import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/utils.dart';
import '../base/version.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../ios/plist_parser.dart';

@visibleForTesting
const String kSpotlightMdfindCommand =
    r'( '
    r'  for ((i = 0; i < 30; i++)); do '
    r'    sleep .1; '
    r'    kill -0 $$ || exit 0; '
    r'  done; '
    r'  kill -9 $$; '
    r') 2>/dev/null & '
    'exec mdfind \'kMDItemCFBundleIdentifier="com.google.android.studio*"\'';

const _androidStudioTitle = 'Android Studio';
const _androidStudioId = 'AndroidStudio';
const _androidStudioPreviewTitle = 'Android Studio Preview';
const _androidStudioPreviewId = 'AndroidStudioPreview';

// Android Studio layout:

// Linux/Windows:
// $HOME/.AndroidStudioX.Y/system/.home
// $HOME/.cache/Google/AndroidStudioX.Y/.home

// macOS:
// /Applications/Android Studio.app/Contents/
// $HOME/Applications/Android Studio.app/Contents/

// Match Android Studio >= 4.1 base folder (AndroidStudio*.*)
// and < 4.1 (.AndroidStudio*.*)
final _dotHomeStudioVersionMatcher = RegExp(r'^\.?(AndroidStudio[^\d]*)([\d.]+)');

class AndroidStudio {
  /// A [version] value of null represents an unknown version.
  AndroidStudio(
    this.directory, {
    required this._toolContext,
    this.configuredPath,
    this.presetPluginsPath,
    this.studioAppName = _androidStudioId,
    this.version,
  });

  static AndroidStudio? fromMacOSBundle(
    String bundlePath, {
    required PlistParser plistParser,
    required ToolContext toolContext,
    String? configuredPath,
  }) {
    final ToolContext(:FileSystem fs, :FileSystemUtils fileSystemUtils) = toolContext;

    final String studioPath = fs.path.join(bundlePath, 'Contents');
    final String plistFile = fs.path.join(studioPath, 'Info.plist');
    final Map<String, Object> plistValues = plistParser.parseFile(plistFile);
    // If we've found a JetBrainsToolbox wrapper, ignore it.
    if (plistValues.containsKey('JetBrainsToolboxApp')) {
      return null;
    }

    final versionString = plistValues[PlistParser.kCFBundleShortVersionStringKey] as String?;

    Version? version;
    if (versionString != null) {
      version = _parseVersion(versionString);
    }

    String? pathsSelectorValue;
    if (castStringKeyedMap(plistValues['JVMOptions']) case final jvmOptions?) {
      if (castStringKeyedMap(jvmOptions['Properties']) case final jvmProperties?) {
        pathsSelectorValue = jvmProperties['idea.paths.selector'] as String?;
      }
    }

    final int? major = version?.major;
    final int? minor = version?.minor;
    String? presetPluginsPath;
    final String? homeDirPath = fileSystemUtils.homeDirPath;
    if (homeDirPath != null && pathsSelectorValue != null) {
      if (major != null && major >= 4 && minor != null && minor >= 1) {
        presetPluginsPath = fs.path.join(
          homeDirPath,
          'Library',
          'Application Support',
          'Google',
          pathsSelectorValue,
        );
      } else {
        presetPluginsPath = fs.path.join(
          homeDirPath,
          'Library',
          'Application Support',
          pathsSelectorValue,
        );
      }
    }
    return AndroidStudio(
      studioPath,
      configuredPath: configuredPath,
      presetPluginsPath: presetPluginsPath,
      toolContext: toolContext,
      version: version,
    );
  }

  static AndroidStudio? fromHomeDot(Directory homeDotDir, {required ToolContext toolContext}) {
    final FileSystem fs = toolContext.fs;
    final Match? versionMatch = _dotHomeStudioVersionMatcher.firstMatch(homeDotDir.basename);
    if (versionMatch?.groupCount != 2) {
      return null;
    }
    final Version? version = Version.parse(versionMatch![2]);
    final String? studioAppName = versionMatch[1];
    if (studioAppName == null || version == null) {
      return null;
    }

    final int major = version.major;
    final int minor = version.minor;

    // The install path is written in a .home text file,
    // it location is in <base dir>/.home for Android Studio >= 4.1
    // and <base dir>/system/.home for Android Studio < 4.1
    String dotHomeFilePath;

    if (major >= 4 && minor >= 1) {
      dotHomeFilePath = fs.path.join(homeDotDir.path, '.home');
    } else {
      dotHomeFilePath = fs.path.join(homeDotDir.path, 'system', '.home');
    }

    String? installPath;

    try {
      installPath = fs.file(dotHomeFilePath).readAsStringSync();
    } on Exception {
      // ignored, installPath will be null, which is handled below
    }

    if (installPath != null && fs.isDirectorySync(installPath)) {
      return AndroidStudio(
        installPath,
        studioAppName: studioAppName,
        toolContext: toolContext,
        version: version,
      );
    }
    return null;
  }

  final String directory;
  final String studioAppName;

  /// The version of Android Studio.
  ///
  /// A null value represents an unknown version.
  final Version? version;

  final String? configuredPath;
  final String? presetPluginsPath;

  final ToolContext _toolContext;

  String? _javaPath;
  bool _isValid = false;
  final _validationMessages = <String>[];
  bool _validated = false;

  void _ensureValidated() {
    if (_validated) {
      return;
    }
    _validated = true;
    _initAndValidate();
  }

  /// The path of the JDK bundled with Android Studio.
  ///
  /// This will be null if the bundled JDK could not be found or run.
  ///
  /// If you looking to invoke the java binary or add it to the system
  /// environment variables, consider using the [Java] class instead.
  String? get javaPath {
    _ensureValidated();
    return _javaPath;
  }

  bool get isValid {
    _ensureValidated();
    return _isValid;
  }

  String? get pluginsPath {
    if (presetPluginsPath != null) {
      return presetPluginsPath!;
    }

    final ToolContext(:FileSystem fs, :FileSystemUtils fileSystemUtils, :Platform platform) =
        _toolContext;

    // JetBrains Toolbox writes plugins to a sibling directory with a ".plugins" suffix.
    if (!platform.isMacOS) {
      final toolboxPluginsPath = '$directory.plugins';
      if (fs.directory(toolboxPluginsPath).existsSync()) {
        return toolboxPluginsPath;
      }
    }

    if (version == null) {
      return null;
    }

    final int major = version!.major;
    final int minor = version!.minor;
    final String? homeDirPath = fileSystemUtils.homeDirPath;
    if (homeDirPath == null) {
      return null;
    }
    if (platform.isMacOS) {
      /// plugin path of Android Studio has been changed after version 4.1.
      if (major >= 4 && minor >= 1) {
        return fs.path.join(
          homeDirPath,
          'Library',
          'Application Support',
          'Google',
          'AndroidStudio$major.$minor',
        );
      } else {
        return fs.path.join(
          homeDirPath,
          'Library',
          'Application Support',
          'AndroidStudio$major.$minor',
        );
      }
    } else {
      if (major >= 4 && minor >= 1 && platform.isLinux) {
        return fs.path.join(
          homeDirPath,
          '.local',
          'share',
          'Google',
          '$studioAppName$major.$minor',
        );
      }

      return fs.path.join(homeDirPath, '.$studioAppName$major.$minor', 'config', 'plugins');
    }
  }

  List<String> get validationMessages {
    _ensureValidated();
    return _validationMessages;
  }

  /// Locates the newest, valid version of Android Studio.
  ///
  /// In the case that `--android-studio-dir` is configured, the version of
  /// Android Studio found at that location is always returned, even if it is
  /// invalid.
  static AndroidStudio? latestValid({required ToolContext toolContext, PlistParser? plistParser}) {
    final ToolContext(:Config config, :FileSystem fs) = toolContext;
    final Directory? configuredStudioDir = _configuredDir(config: config, fileSystem: fs);

    // Find all available Studio installations.
    final List<AndroidStudio> studios = allInstalled(
      plistParser: plistParser,
      toolContext: toolContext,
    );
    if (studios.isEmpty) {
      return null;
    }

    final AndroidStudio? manuallyConfigured = studios
        .where(
          (AndroidStudio studio) =>
              studio.configuredPath != null &&
              configuredStudioDir != null &&
              _pathsAreEqual(studio.configuredPath!, configuredStudioDir.path, fileSystem: fs),
        )
        .firstOrNull;

    if (manuallyConfigured != null) {
      return manuallyConfigured;
    }

    final sortedStudios = List<AndroidStudio>.of(studios)..sort(_compareCandidates);

    for (final studio in sortedStudios) {
      if (studio.isValid) {
        return studio;
      }
    }

    return null;
  }

  static int _compareCandidates(AndroidStudio a, AndroidStudio b) {
    if (a.version != null && b.version == null) {
      return -1;
    }
    if (a.version == null && b.version != null) {
      return 1;
    }
    if (a.version != null && b.version != null) {
      final int versionComparison = b.version!.compareTo(a.version!);
      if (versionComparison != 0) {
        return versionComparison;
      }
    }
    return b.directory.compareTo(a.directory);
  }

  static List<AndroidStudio> allInstalled({
    required ToolContext toolContext,
    PlistParser? plistParser,
  }) {
    return toolContext.platform.isMacOS
        ? _allMacOS(plistParser: plistParser, toolContext: toolContext)
        : _allLinuxOrWindows(toolContext: toolContext);
  }

  static List<AndroidStudio> _allMacOS({
    required ToolContext toolContext,
    PlistParser? plistParser,
  }) {
    final ToolContext(
      :Config config,
      :FileSystem fs,
      :FileSystemUtils fileSystemUtils,
      :Logger logger,
      :ProcessManager processManager,
    ) = toolContext;
    final PlistParser resolvedPlistParser =
        plistParser ?? PlistParser(fileSystem: fs, logger: logger, processManager: processManager);
    final candidatePaths = <FileSystemEntity>[];

    void checkForStudio(String path) {
      if (!fs.isDirectorySync(path)) {
        return;
      }
      try {
        final Iterable<Directory> directories = fs
            .directory(path)
            .listSync(followLinks: false)
            .whereType<Directory>();
        for (final directory in directories) {
          final String name = directory.basename;
          // An exact match, or something like 'Android Studio 3.0 Preview.app'.
          if (name.startsWith('Android Studio') && name.endsWith('.app')) {
            candidatePaths.add(directory);
          } else if (!directory.path.endsWith('.app')) {
            checkForStudio(directory.path);
          }
        }
      } on Exception catch (e) {
        logger.printTrace('Exception while looking for Android Studio: $e');
      }
    }

    checkForStudio('/Applications');
    final String? homeDirPath = fileSystemUtils.homeDirPath;
    if (homeDirPath != null) {
      checkForStudio(fs.path.join(homeDirPath, 'Applications'));
    }

    Directory? configuredStudioDir = _configuredDir(config: config, fileSystem: fs);
    if (configuredStudioDir != null) {
      if (configuredStudioDir.basename == 'Contents') {
        configuredStudioDir = configuredStudioDir.parent;
      }
      if (!candidatePaths.any(
        (FileSystemEntity e) => _pathsAreEqual(e.path, configuredStudioDir!.path, fileSystem: fs),
      )) {
        candidatePaths.add(configuredStudioDir);
      }
    }

    // Query Spotlight for unexpected installation locations.
    // Spotlight (mds_stores/mdworker) can become unresponsive or hang during heavy indexing on macOS.
    // Wrap mdfind in a shell execution with a 3-second timeout to prevent flutter doctor
    // and flutter daemon from hanging indefinitely (https://github.com/flutter/flutter/issues/189177).
    var spotlightQueryResult = '';
    try {
      final ProcessResult spotlightResult = processManager.runSync(<String>[
        'sh',
        '-c',
        // com.google.android.studio, com.google.android.studio-EAP
        kSpotlightMdfindCommand,
      ]);
      if (spotlightResult.exitCode != 0) {
        logger.printTrace(
          'Spotlight mdfind query failed or timed out with exit code ${spotlightResult.exitCode}',
        );
      }
      spotlightQueryResult = spotlightResult.stdout as String;
    } on ProcessException {
      // The Spotlight query is a nice-to-have, continue checking known installation locations.
    }
    for (final String studioPath in LineSplitter.split(spotlightQueryResult)) {
      final Directory appBundle = fs.directory(studioPath);
      if (!candidatePaths.any((FileSystemEntity e) => e.path == studioPath)) {
        candidatePaths.add(appBundle);
      }
    }

    return candidatePaths
        .map<AndroidStudio?>((FileSystemEntity e) {
          if (configuredStudioDir == null) {
            return AndroidStudio.fromMacOSBundle(
              e.path,
              plistParser: resolvedPlistParser,
              toolContext: toolContext,
            );
          }

          return AndroidStudio.fromMacOSBundle(
            e.path,
            configuredPath: _pathsAreEqual(configuredStudioDir.path, e.path, fileSystem: fs)
                ? configuredStudioDir.path
                : null,
            plistParser: resolvedPlistParser,
            toolContext: toolContext,
          );
        })
        .whereType<AndroidStudio>()
        .toList();
  }

  static const _idToTitle = <String, String>{
    _androidStudioId: _androidStudioTitle,
    _androidStudioPreviewId: _androidStudioPreviewTitle,
  };

  static List<AndroidStudio> _allLinuxOrWindows({required ToolContext toolContext}) {
    final ToolContext(
      :Config config,
      :FileSystem fs,
      :FileSystemUtils fileSystemUtils,
      :Platform platform,
    ) = toolContext;
    final studios = <AndroidStudio>[];

    bool alreadyFoundStudioAt(String path, {Version? newerThan}) {
      return studios.any((AndroidStudio studio) {
        if (studio.directory != path) {
          return false;
        }
        if (newerThan != null) {
          if (studio.version == null) {
            return false;
          }
          return studio.version!.compareTo(newerThan) >= 0;
        }
        return true;
      });
    }

    // Read all $HOME/.AndroidStudio*/system/.home
    // or $HOME/.cache/Google/AndroidStudio*/.home files.
    // There may be several pointing to the same installation,
    // so we grab only the latest one.
    final String? homeDirPath = fileSystemUtils.homeDirPath;

    if (homeDirPath != null && fs.directory(homeDirPath).existsSync()) {
      // >=4.1 has new install location at $HOME/.cache/Google
      final String cacheDirPath = fs.path.join(homeDirPath, '.cache', 'Google');
      final directoriesToSearch = <Directory>[
        fs.directory(homeDirPath),
        if (fs.isDirectorySync(cacheDirPath)) fs.directory(cacheDirPath),
      ];

      final entities = <Directory>[];

      for (final baseDir in directoriesToSearch) {
        final Iterable<Directory> directories = baseDir
            .listSync(followLinks: false)
            .whereType<Directory>();
        entities.addAll(
          directories.where(
            (Directory directory) => _dotHomeStudioVersionMatcher.hasMatch(directory.basename),
          ),
        );
      }

      for (final entity in entities) {
        final AndroidStudio? studio = AndroidStudio.fromHomeDot(entity, toolContext: toolContext);
        if (studio != null && !alreadyFoundStudioAt(studio.directory, newerThan: studio.version)) {
          studios.removeWhere((AndroidStudio other) => other.directory == studio.directory);
          studios.add(studio);
        }
      }
    }

    // Discover Android Studio > 4.1
    if (platform.isWindows && platform.environment.containsKey('LOCALAPPDATA')) {
      final Directory cacheDir = fs.directory(
        fs.path.join(platform.environment['LOCALAPPDATA']!, 'Google'),
      );
      if (!cacheDir.existsSync()) {
        return studios;
      }
      for (final Directory dir in cacheDir.listSync().whereType<Directory>()) {
        final String name = fs.path.basename(dir.path);
        _idToTitle.forEach((String id, String title) {
          if (name.startsWith(id)) {
            final String version = name.substring(id.length);
            String? installPath;

            try {
              installPath = fs.file(fs.path.join(dir.path, '.home')).readAsStringSync();
            } on FileSystemException {
              // ignored
            }
            if (installPath != null && fs.isDirectorySync(installPath)) {
              final studio = AndroidStudio(
                installPath,
                studioAppName: title,
                toolContext: toolContext,
                version: Version.parse(version),
              );
              if (!alreadyFoundStudioAt(studio.directory, newerThan: studio.version)) {
                studios.removeWhere(
                  (AndroidStudio other) =>
                      _pathsAreEqual(other.directory, studio.directory, fileSystem: fs),
                );
                studios.add(studio);
              }
            }
          }
        });
      }
    }

    final configuredStudioDir = config.getValue('android-studio-dir') as String?;
    if (configuredStudioDir != null) {
      final AndroidStudio? matchingAlreadyFoundInstall = studios
          .where(
            (AndroidStudio other) =>
                _pathsAreEqual(configuredStudioDir, other.directory, fileSystem: fs),
          )
          .firstOrNull;
      if (matchingAlreadyFoundInstall != null) {
        studios.remove(matchingAlreadyFoundInstall);
        studios.add(
          AndroidStudio(
            configuredStudioDir,
            configuredPath: configuredStudioDir,
            toolContext: toolContext,
            version: matchingAlreadyFoundInstall.version,
          ),
        );
      } else {
        studios.add(
          AndroidStudio(
            configuredStudioDir,
            configuredPath: configuredStudioDir,
            toolContext: toolContext,
          ),
        );
      }
    }

    if (platform.isLinux) {
      void checkWellKnownPath(String path) {
        if (fs.isDirectorySync(path) && !alreadyFoundStudioAt(path)) {
          studios.add(AndroidStudio(path, toolContext: toolContext));
        }
      }

      // Add /opt/android-studio and $HOME/android-studio, if they exist.
      checkWellKnownPath('/opt/android-studio');
      checkWellKnownPath('${fileSystemUtils.homeDirPath}/android-studio');
    }
    return studios;
  }

  /// Gets the Android Studio install directory set by the user, if it is configured.
  ///
  /// The returned [Directory], if not null, is guaranteed to have existed during
  /// this function's execution.
  static Directory? _configuredDir({required Config config, required FileSystem fileSystem}) {
    final configuredPath = config.getValue('android-studio-dir') as String?;
    if (configuredPath == null) {
      return null;
    }
    final Directory result = fileSystem.directory(configuredPath);

    bool? configuredStudioPathExists;
    String? exceptionMessage;
    try {
      configuredStudioPathExists = result.existsSync();
    } on FileSystemException catch (e) {
      exceptionMessage = e.toString();
    }

    if (configuredStudioPathExists == false || exceptionMessage != null) {
      throwToolExit('''
Could not find the Android Studio installation at the manually configured path "$configuredPath".
${exceptionMessage == null ? '' : 'Encountered exception: $exceptionMessage\n\n'}
Please verify that the path is correct and update it by running this command: flutter config --android-studio-dir '<path>'
To have flutter search for Android Studio installations automatically, remove
the configured path by running this command: flutter config --android-studio-dir
''');
    }

    return result;
  }

  static String? extractStudioPlistValueWithMatcher(String plistValue, RegExp keyMatcher) {
    return keyMatcher.stringMatch(plistValue)?.split('=').last.trim().replaceAll('"', '');
  }

  void _initAndValidate() {
    final ToolContext(
      :FileSystem fs,
      :Platform platform,
      :ProcessManager processManager,
      :ProcessUtils processUtils,
    ) = _toolContext;
    _isValid = false;
    _validationMessages.clear();

    if (configuredPath != null) {
      _validationMessages.add('android-studio-dir = $configuredPath');
    }

    if (!fs.isDirectorySync(directory)) {
      _validationMessages.add('Android Studio not found at $directory');
      return;
    }

    final String javaPath;
    if (platform.isMacOS) {
      if (version != null && version!.major < 2020) {
        javaPath = fs.path.join(directory, 'jre', 'jdk', 'Contents', 'Home');
      } else if (version != null && version!.major < 2022) {
        javaPath = fs.path.join(directory, 'jre', 'Contents', 'Home');
        // See https://github.com/flutter/flutter/issues/125246 for more context.
      } else {
        javaPath = fs.path.join(directory, 'jbr', 'Contents', 'Home');
      }
    } else {
      if (version != null && version!.major < 2022) {
        javaPath = fs.path.join(directory, 'jre');
      } else {
        javaPath = fs.path.join(directory, 'jbr');
      }
    }
    final String javaExecutable = fs.path.join(javaPath, 'bin', 'java');
    if (!processManager.canRun(javaExecutable)) {
      _validationMessages.add('Unable to find bundled Java version.');
    } else {
      RunResult? result;
      try {
        result = processUtils.runSync(<String>[javaExecutable, '-version']);
      } on ProcessException catch (e) {
        _validationMessages.add('Failed to run Java: $e');
      }
      if (result != null && result.exitCode == 0) {
        final List<String> versionLines = result.stderr.split('\n');
        final String javaVersion = versionLines.length >= 2 ? versionLines[1] : versionLines[0];
        _validationMessages.add('Java version $javaVersion');
        _javaPath = javaPath;
        _isValid = true;
      } else {
        _validationMessages.add('Unable to determine bundled Java version.');
      }
    }
  }

  static Version? _parseVersion(String text) {
    // Matches the version string for Preview builds on macOS.
    // Example match: EAP AI-242.21829.142.2422.12358220
    // We try to capture "2422" here, which can be translated to a
    // more human-friendly "24.2.2".
    final eapVersionPattern = RegExp(r'EAP\s+[A-Z]{2}-\d+\.\d+\.\d+\.(\d+)\.\d+');
    final Match? eapVersionMatch = eapVersionPattern.firstMatch(text);

    if (eapVersionMatch == null) {
      return Version.parse(text);
    }

    final String? rawVersionMatch = eapVersionMatch.group(1);

    // length of 4 is because that how version is encrypted: first two digits
    // for year (part of major version), third for minor version, fourth for patch.
    if (rawVersionMatch == null || rawVersionMatch.length != 4) {
      return null;
    }

    final int? major = int.tryParse('20${rawVersionMatch[0]}${rawVersionMatch[1]}');
    final int? minor = int.tryParse(rawVersionMatch[2]);
    final int? patch = int.tryParse(rawVersionMatch[3]);
    if (major == null || minor == null || patch == null) {
      return null;
    }
    return Version(major, minor, patch);
  }

  @override
  String toString() => 'Android Studio ($version)';
}

bool _pathsAreEqual(String path, String other, {required FileSystem fileSystem}) {
  return fileSystem.path.canonicalize(path) == fileSystem.path.canonicalize(other);
}

/// Locates and caches the host [AndroidStudio], if installed.
abstract interface class AndroidStudioLocator {
  /// Creates a locator backed by a lazy [locate] callback (memoized on first read).
  factory AndroidStudioLocator(AndroidStudio? Function() locate) = _LazyAndroidStudioLocator;

  /// Creates a locator returning a fixed [androidStudio] value.
  const factory AndroidStudioLocator.fixed(AndroidStudio? androidStudio) =
      _FixedAndroidStudioLocator;

  /// The discovered [AndroidStudio], or `null` if none is installed.
  AndroidStudio? get androidStudio;
}

final class _LazyAndroidStudioLocator implements AndroidStudioLocator {
  _LazyAndroidStudioLocator(this._locate);

  final AndroidStudio? Function() _locate;

  @override
  late final AndroidStudio? androidStudio = _locate();
}

final class _FixedAndroidStudioLocator implements AndroidStudioLocator {
  const _FixedAndroidStudioLocator(this.androidStudio);

  @override
  final AndroidStudio? androidStudio;
}

/// Provides access to [AndroidStudioLocator] from a composable context.
abstract interface class AndroidStudioLocatorProvider {
  AndroidStudioLocator get androidStudioLocator;
}
