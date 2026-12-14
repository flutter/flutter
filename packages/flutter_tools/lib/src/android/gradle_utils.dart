// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:archive/archive.dart';
import 'package:io/io.dart' show shellSplit;
import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/utils.dart';
import '../base/version.dart';
import '../base/version_range.dart';
import '../build_info.dart';
import '../cache.dart';
import '../convert.dart';
import '../project.dart';
import 'android_sdk.dart';

// These are the versions used in the project templates.
//
// In general, Flutter aims to default to the latest stable version.
// However, this currently requires to migrate existing integration tests to the
// latest supported values.
//
// Please see the README before changing any of these values.

// When bumping, also update:
//  * Gradle warn version in packages/flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt
// See https://gradle.org/releases
const templateDefaultGradleVersion = '9.5.0';

// When bumping, also update:
//  * AGP warn version in packages/flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt
//  * AGP test constants in packages/flutter_tools/gradle/src/test/kotlin/FlutterPluginUtilsTest.kt
// See https://mvnrepository.com/artifact/com.android.tools.build/gradle
const templateAndroidGradlePluginVersion = '9.3.1';
const templateAndroidGradlePluginVersionForModule = '9.3.1';

// When bumping, also update:
//  * KGP version constants in packages/flutter_tools/gradle/build.gradle.kts
//  * KGP warn version in packages/flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt
// See https://kotlinlang.org/docs/releases.html#release-details
const templateKotlinGradlePluginVersion = '2.4.20';

// The Flutter Gradle Plugin is only applied to app projects, and modules that
// are built from source using (`include_flutter.groovy`). The remaining
// projects are: plugins, and modules compiled as AARs. In modules, the
// ephemeral directory `.android` is always regenerated after `flutter pub get`,
// so new versions are picked up after a Flutter upgrade.
//
// Please see the README before changing any of these values.
const compileSdkVersionInt = 36;
const compileSdkVersion = '$compileSdkVersionInt';
const minSdkVersionInt = 24;
const minSdkVersion = '$minSdkVersionInt';
const targetSdkVersion = '36';
// When bumping, also update:
//  * ndkVersion constant in this file
//  * ndkVersion in FlutterExtension in packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt
const ndkVersion = '28.2.13676358';
final minBuildToolsVersion = Version(28, 0, 3);
// Align with packages/flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt.
final errorJavaMinVersionAndroid = Version(17, 0, 0);
final warnJavaMinVersionAndroid = Version(17, 0, 0);

// Update these when new major versions of Java are supported by new Gradle
// versions that we support.
// Source of truth: https://docs.gradle.org/current/userguide/compatibility.html
const oneMajorVersionHigherJavaVersion = '26';

// Update this when new versions of Gradle come out including minor versions
// and should correspond to the maximum Gradle version we test in CI.
//
// Supported here means supported by the tooling for
// flutter analyze --suggestions and does not imply broader flutter support.
const maxKnownAndSupportedGradleVersion = '9.5.0';

// Update this with new KGP versions come out including minor versions.
//
// Supported here means supported by the tooling for
// flutter analyze --suggestions and does not imply broader flutter support.
const maxKnownAndSupportedKgpVersion = '2.4.20';

// Update this when new versions of AGP come out.
//
// Supported here means tooling is aware of this version's Java <-> AGP
// compatibility.
@visibleForTesting
const maxKnownAndSupportedAgpVersion = '9.4';

// Update this when new versions of AGP with Kotlin support come out.
//
// Supported here means supported by the tooling for
// flutter analyze --suggestions and does not imply broader flutter support.
const maxKnownAgpVersionWithFullKotlinSupport = '9.3.1';

// Update this when new versions of AGP come out.
const maxKnownAgpVersion = '9.4';

// Supported here means tooling is aware of this versions
// Java <-> AGP compatibility and does not imply broader flutter support.
// For use in flutter see the code in:
// flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt
@visibleForTesting
const oldestConsideredAgpVersion = '3.3.0';

// Supported here means tooling is aware of this versions
// gradle compatibility and does not imply broader flutter support.
@visibleForTesting
const oldestConsideredGradleVersion = '4.10.1';

// Supported here means tooling is aware of this versions
// gradle/AGP compatibility and does not imply broader flutter support.
@visibleForTesting
const oldestDocumentedKgpCompatabilityVersion = '1.6.20';

// Oldest documented version of AGP that has a listed minimum
// compatible Java version.
const oldestDocumentedJavaAgpCompatibilityVersion = '4.2';

// Constant used in [_buildAndroidGradlePluginRegExp] and
// [_settingsAndroidGradlePluginRegExp] and [_kotlinGradlePluginRegExpFromId]
// to identify the version section.
const _versionGroupName = 'version';

// AGP can be defined in the dependencies block of [build.gradle] or [build.gradle.kts].
// Expected content (covers both classpath and compileOnly cases):
// Groovy DSL with single quotes - 'com.android.tools.build:gradle:{{agpVersion}}'
// Groovy DSL with double quotes - "com.android.tools.build:gradle:{{agpVersion}}"
// Kotlin DSL - ("com.android.tools.build.gradle:{{agpVersion}}")
// `(?<=^[^/]*)` is a positive look behind to ensure that the line is not commented out.
// `?<version>` is used to name the version group which helps with extraction.
// `\k<quote>` takes advanatage of the precviously declared `(?<quote>['"])` for reuse.
final _androidGradlePluginRegExpFromDependencies = RegExp(
  r"""\b(?:classpath|compileOnly)\b(?<=^[^/]*)\s*\(?(?<quote>['"])com\.android\.tools\.build:gradle:(?<version>\d+(?:.\d+){1,2}).*\k<quote>""",
  multiLine: true,
);

// AGP can be defined in the plugins block of [build.gradle],
// [build.gradle.kts], [settings.gradle], or [settings.gradle.kts].
// Expected content:
// Groovy DSL with single quotes - id 'com.android.application' version '{{agpVersion}}'
// Groovy DSL with double quotes - id "com.android.application" version "{{agpVersion}}"
// Kotlin DSL - id("com.android.application") version "{{agpVersion}}"
// `(?<=^[^/]*)` is a positive look behind to ensure that the line is not commented out.
// `?<version>` is used to name the version group which helps with extraction.
// `\k<quote>` takes advanatage of the precviously declared `(?<quote>['"])` for reuse.
final _androidGradlePluginRegExpFromId = RegExp(
  r"""\b(?:id)\b(?<=^[^/]*)\s*\(?(?<quote>['"])com\.android\.application\k<quote>\)?\s+version\s+\k<quote>(?<version>\d+(\.\d+){1,2})\)?""",
  multiLine: true,
);

// KGP is defined in several places this code only checks in plugins block
// of [settings.gradle] and [settings.gradle.kts].
// Expected content:
// Groovy DSL - id "org.jetbrains.kotlin.android" version "{{kgpVersion}}"
// Kotlin DSL - id("org.jetbrains.kotlin.android") version "{{kgpVersion}}"
// `(?<=^[^/]*)` is a positive look behind to ensure that the line is not commented out.
// `?<version>` is used to name the version group which helps with extraction.
// `\k<quote>` takes advanatage of the precviously declared `(?<quote>['"])` for reuse.
final _kotlinGradlePluginRegExpFromId = RegExp(
  r"""\b(?:id)\b(?<=^[^/]*)\s*\(?(?<quote>['"])org\.jetbrains\.kotlin\.android\k<quote>\)?\s+version\s+\k<quote>(?<version>\d+(\.\d+){1,2})\)?""",
  multiLine: true,
);

// Expected content format (with lines above and below).
// Version can have 2 or 3 numbers.
// 'distributionUrl=https\://services.gradle.org/distributions/gradle-7.4.2-all.zip'
// '^\s*' protects against commented out lines.
final distributionUrlRegex = RegExp(r'^\s*distributionUrl\s*=\s*.*\.zip', multiLine: true);

// Modified version of the gradle distribution url match designed to only match
// gradle.org urls so that we can guarantee any modifications to the url
// still points to a hosted zip.
final gradleOrgVersionMatch = RegExp(
  r'^\s*distributionUrl\s*=\s*https\\://services\.gradle\.org/distributions/gradle-([\d.]+)-(.*)\.zip',
  multiLine: true,
);

// This matches uncommented minSdkVersion lines in the module-level build.gradle
// file which have minSdkVersion 16, 17, 18, 19, 20, 21, 22, 23 set with space syntax,
// equals syntax and when using minSdk or minSdkVersion.
// Matches uncommented minSdkVersion lines using equals syntax (=)
final tooOldMinSdkVersionEqualsMatch = RegExp(
  r'(?<=^\s*)minSdk(Version)?\s*=\s*(1[6789]|2[0123])(?=\s*(?://|$))',
  multiLine: true,
);

// Matches uncommented minSdkVersion lines using space syntax (no =)
final tooOldMinSdkVersionSpaceMatch = RegExp(
  r'(?<=^\s*)minSdk(Version)?\s+(1[6789]|2[0123])(?=\s*(?://|$))',
  multiLine: true,
);

// From https://docs.gradle.org/current/userguide/command_line_interface.html#command_line_interface
// Flag to print the versions for gradle, kotlin dsl, groovy, etc.
const gradleVersionsFlag = r'--version';

// Directory under android/ that gradle uses to store gradle information.
// Regularly used with [gradleWrapperDirectory] and
// [gradleWrapperPropertiesFilename].
// Different from the directory of gradle files stored in
// `_cache.getArtifactDirectory('gradle_wrapper')`
const gradleDirectoryName = 'gradle';
const gradleWrapperDirectoryName = 'wrapper';
const gradleWrapperPropertiesFilename = 'gradle-wrapper.properties';

/// Provides utilities to run a Gradle task, such as finding the Gradle executable
/// or constructing a Gradle project.
class GradleUtils {
  GradleUtils({
    required this._platform,
    required this._logger,
    required this._cache,
    required this._operatingSystemUtils,
  });

  final Cache _cache;
  final Platform _platform;
  final Logger _logger;
  final OperatingSystemUtils _operatingSystemUtils;

  /// Gets the Gradle executable path and prepares the Gradle project.
  /// This is the `gradlew` or `gradlew.bat` script in the `android/` directory.
  String getExecutable(FlutterProject project) {
    final Directory androidDir = project.android.hostAppGradleRoot;
    injectGradleWrapperIfNeeded(androidDir);

    final File gradle = androidDir.childFile(getGradlewFileName(_platform));

    if (gradle.existsSync()) {
      _logger.printTrace('Using gradle from ${gradle.absolute.path}.');
      // If the Gradle executable doesn't have execute permission,
      // then attempt to set it.
      _operatingSystemUtils.makeExecutable(gradle);
      return gradle.absolute.path;
    }
    throwToolExit(
      'Unable to locate gradlew script. Please check that ${gradle.path} '
      'exists or that ${gradle.dirname} can be read.',
    );
  }

  /// Injects the Gradle wrapper files if any of these files don't exist in [directory].
  void injectGradleWrapperIfNeeded(Directory directory) {
    copyDirectory(
      _cache.getArtifactDirectory('gradle_wrapper'),
      directory,
      shouldCopyFile: (File sourceFile, File destinationFile) {
        // Don't override the existing files in the project.
        return !destinationFile.existsSync();
      },
      onFileCopied: (File source, File dest) {
        _operatingSystemUtils.makeExecutable(dest);
      },
    );
    // Add the `gradle-wrapper.properties` file if it doesn't exist.
    final Directory propertiesDirectory = directory
        .childDirectory(gradleDirectoryName)
        .childDirectory(gradleWrapperDirectoryName);
    final File propertiesFile = propertiesDirectory.childFile(gradleWrapperPropertiesFilename);

    if (propertiesFile.existsSync()) {
      return;
    }
    propertiesDirectory.createSync(recursive: true);
    final String gradleVersion = getGradleVersionForAndroidPlugin(directory, _logger);
    final propertyContents =
        '''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https\\://services.gradle.org/distributions/gradle-$gradleVersion-all.zip
''';
    propertiesFile.writeAsStringSync(propertyContents);
  }
}

/// Returns the Gradle version that the current Android plugin depends on when found,
/// otherwise it returns a default version.
///
/// The Android plugin version is specified in the `build.gradle`,
/// `build.gradle.kts`, `settings.gradle`, or `settings.gradle.kts` file within
/// the project's Android directory.
String getGradleVersionForAndroidPlugin(Directory directory, Logger logger) {
  final String? androidPluginVersion = getAgpVersion(directory, logger);
  if (androidPluginVersion == null) {
    logger.printTrace(
      'AGP version cannot be determined, assuming Gradle version: $templateDefaultGradleVersion',
    );
    return templateDefaultGradleVersion;
  }
  return getGradleVersionFor(androidPluginVersion);
}

/// Returns the gradle file from the top level directory.
/// The returned file is not guaranteed to be present.
File getGradleWrapperFile(Directory directory) {
  return directory
      .childDirectory(gradleDirectoryName)
      .childDirectory(gradleWrapperDirectoryName)
      .childFile(gradleWrapperPropertiesFilename);
}

// Matches the file name of a Gradle distribution, for example
// 'gradle-7.4.2-all.zip', 'gradle-8.1-rc-3-bin.zip',
// 'gradle-9.6-20261201000000+0000-bin.zip' or the Maven-style
// 'gradle-bin-7.4.zip'. Only the last path segment is considered, because
// hosts and directories (mirrors, GitHub releases) can contain hyphens and
// version-like text.
final _gradleDistributionFileNameRegex = RegExp(
  r'(?:^|[/\\]|=\s*)gradle-(?:bin-|all-)?(\d+(?:\.\d+){1,2})(?:-[^/\\?#]*)?\.zip(?:[?#].*)?$',
);

/// Parses the gradle wrapper distribution url to return a string containing
/// the version number.
///
/// Expected input is of the form '...gradle-7.4.2-all.zip', and the output
/// would be of the form '7.4.2'. Pre-release qualifiers are dropped, so
/// '...gradle-8.1-rc-3-all.zip' returns '8.1'.
///
/// Returns `null` if [distributionUrl] is `null` or its file name is not a
/// recognized Gradle distribution file name.
String? parseGradleVersionFromDistributionUrl(String? distributionUrl) {
  if (distributionUrl == null) {
    return null;
  }
  return _gradleDistributionFileNameRegex.firstMatch(distributionUrl.trim())?.group(1);
}

String? _nonEmpty(String? value) => (value != null && value.isNotEmpty) ? value : null;

/// Matches backslash escape sequences in Java `.properties` values, such as
/// `https\://` and `C\:\\gradle`.
final _propertyEscapeRegex = RegExp(r'\\(.)');

/// Matches leading path separators to mirror Java's `new File(base, child)`
/// behavior, where a leading `/` in `child` does not discard `base`.
final _leadingPathSeparatorsRegex = RegExp(r'^[/\\]+');

/// Parses Java `.properties` text (`key=value` lines, `#` comments, and
/// backslash escapes such as `https\://` and `C\:\\gradle`).
Map<String, String> _parseSimpleProperties(String contents) {
  return <String, String>{
    for (final MapEntry<String, String>(:String key, :String value) in SettingsFile.parse(
      contents,
    ).values.entries)
      key.trim(): value.trim().replaceAllMapped(_propertyEscapeRegex, (Match m) => m[1]!),
  };
}

Map<String, String> _readSimpleProperties(File file) =>
    _parseSimpleProperties(file.readAsStringSync());

/// Splits `JAVA_OPTS`/`GRADLE_OPTS` on Windows using MSVC C/C++ argv rules
/// (matching `gradlew.bat` passing `%JAVA_OPTS% %GRADLE_OPTS%` to `java.exe`):
/// `2n` backslashes before `"` emit `n` backslashes and toggle quotes; `2n+1`
/// backslashes before `"` emit `n` backslashes and a literal `"`.
///
/// Throws a [FormatException] if a double quote is unclosed.
List<String> _splitWindowsJvmOptions(String options) {
  final tokens = <String>[];
  final current = StringBuffer();
  var inQuotes = false;
  var hasToken = false;
  var i = 0;
  while (i < options.length) {
    final String ch = options[i];
    if (ch == r'\') {
      var backslashes = 0;
      while (i < options.length && options[i] == r'\') {
        backslashes++;
        i++;
      }
      if (i < options.length && options[i] == '"') {
        current.write(r'\' * (backslashes ~/ 2));
        if (backslashes.isOdd) {
          current.write('"');
        } else {
          inQuotes = !inQuotes;
        }
        hasToken = true;
        i++;
      } else {
        current.write(r'\' * backslashes);
        hasToken = true;
      }
    } else if (ch == '"') {
      inQuotes = !inQuotes;
      hasToken = true;
      i++;
    } else if (!inQuotes && (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n')) {
      if (hasToken) {
        tokens.add(current.toString());
        current.clear();
        hasToken = false;
      }
      i++;
    } else {
      current.write(ch);
      hasToken = true;
      i++;
    }
  }
  if (inQuotes) {
    throw const FormatException('Unclosed quote in Windows JVM options.');
  }
  if (hasToken) {
    tokens.add(current.toString());
  }
  return tokens;
}

/// Splits `JAVA_TOOL_OPTIONS` / `JDK_JAVA_OPTIONS` using OpenJDK's
/// `parse_options_buffer` rules: supports both `'...'` and `"..."` quotes
/// without `#` comment stripping or shell `\` escaping.
///
/// Throws a [FormatException] if a quote is unclosed.
List<String> _splitOpenJdkJvmOptions(String options) {
  final tokens = <String>[];
  final current = StringBuffer();
  String? quoteChar;
  var hasToken = false;
  for (var i = 0; i < options.length; i++) {
    final String ch = options[i];
    if (quoteChar != null) {
      if (ch == quoteChar) {
        quoteChar = null;
      } else {
        current.write(ch);
      }
      hasToken = true;
    } else if (ch == '"' || ch == "'") {
      quoteChar = ch;
      hasToken = true;
    } else if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f') {
      if (hasToken) {
        tokens.add(current.toString());
        current.clear();
        hasToken = false;
      }
    } else {
      current.write(ch);
      hasToken = true;
    }
  }
  if (quoteChar != null) {
    throw const FormatException('Unclosed quote in JVM options.');
  }
  if (hasToken) {
    tokens.add(current.toString());
  }
  return tokens;
}

/// Extracts the last `-Dgradle.user.home` and `-Duser.home` system properties
/// across JVM option environment variables in a single pass.
({String? gradleUserHome, String? userHome}) _extractJvmHomeProperties(Platform platform) {
  final Map<String, String> env = platform.environment;
  const gradleHomePrefix = '-Dgradle.user.home=';
  const userHomePrefix = '-Duser.home=';
  String? gradleUserHome;
  String? userHome;

  // Ordered from lowest to highest precedence, matching the JVM and `gradlew`.
  final sources = <(String?, List<String> Function(String))>[
    (env['JAVA_TOOL_OPTIONS'], _splitOpenJdkJvmOptions),
    (env['JDK_JAVA_OPTIONS'], _splitOpenJdkJvmOptions),
    (env['JAVA_OPTS'], platform.isWindows ? _splitWindowsJvmOptions : shellSplit),
    (env['GRADLE_OPTS'], platform.isWindows ? _splitWindowsJvmOptions : shellSplit),
  ];
  for (final (String? rawOptions, List<String> Function(String) split) in sources) {
    if (rawOptions == null) {
      continue;
    }
    for (final String token in split(rawOptions)) {
      if (token.startsWith(gradleHomePrefix)) {
        gradleUserHome = token.substring(gradleHomePrefix.length);
      } else if (token.startsWith(userHomePrefix)) {
        userHome = token.substring(userHomePrefix.length);
      }
    }
  }
  return (gradleUserHome: gradleUserHome, userHome: userHome);
}

/// Resolves the Gradle user home that the Gradle wrapper of [androidDirectory]
/// uses when Flutter runs `gradlew`.
///
/// Flutter passes neither `-g` nor `-Dgradle.user.home` to `gradlew`, so this
/// follows the wrapper's lookup (`org.gradle.wrapper.GradleWrapperMain` and
/// `org.gradle.wrapper.GradleUserHomeLookup`; see
/// https://docs.gradle.org/current/userguide/gradle_wrapper.html) in order:
///  1. `systemProp.gradle.user.home` in the project's `gradle.properties`
///     (Gradle wrapper 9.4 and newer).
///  2. `-Dgradle.user.home` in JVM options (`JAVA_TOOL_OPTIONS`,
///     `JDK_JAVA_OPTIONS`, `JAVA_OPTS`, `GRADLE_OPTS`).
///  3. The `GRADLE_USER_HOME` environment variable.
///  4. `.gradle` in the user's home directory (`-Duser.home`, `USERPROFILE` on
///     Windows, or `HOME` on POSIX).
Directory? _wrapperGradleUserHome(Directory androidDirectory, Platform platform) {
  final FileSystem fs = androidDirectory.fileSystem;
  final Map<String, String> env = platform.environment;
  final File projectProperties = androidDirectory.childFile('gradle.properties');

  Directory resolveAgainstAndroid(String path) => path.isEmpty
      ? androidDirectory
      : fs.directory(fs.path.normalize(fs.path.join(androidDirectory.path, path)));

  if (projectProperties.existsSync()) {
    final Map<String, String> props = _readSimpleProperties(projectProperties);
    if (props.containsKey('systemProp.gradle.user.home')) {
      return resolveAgainstAndroid(props['systemProp.gradle.user.home']!);
    }
  }

  final (:String? gradleUserHome, :String? userHome) = _extractJvmHomeProperties(platform);
  if (gradleUserHome != null) {
    return resolveAgainstAndroid(gradleUserHome);
  }
  if (env.containsKey('GRADLE_USER_HOME')) {
    return resolveAgainstAndroid(env['GRADLE_USER_HOME']!);
  }
  final String? home =
      _nonEmpty(userHome) ?? _nonEmpty(platform.isWindows ? env['USERPROFILE'] : env['HOME']);
  if (home == null) {
    return null;
  }
  return fs.directory(fs.path.normalize(fs.path.join(androidDirectory.path, home, '.gradle')));
}

/// Matches the jar in a Gradle distribution's `lib` directory that contains
/// `org/gradle/build-receipt.properties`, for example
/// `gradle-base-services-9.5.0.jar` but not `gradle-base-services-groovy-9.5.0.jar`.
final _gradleBaseServicesJarRegex = RegExp(r'^gradle-base-services-\d[^/\\]*\.jar$');

/// Reads `versionNumber` from `org/gradle/build-receipt.properties` inside a
/// Gradle distribution's `gradle-base-services-*.jar`.
String? _readBuildReceiptVersion(File jar, Logger logger) {
  try {
    final ArchiveFile? receipt = ZipDecoder()
        .decodeBytes(jar.readAsBytesSync())
        .findFile('org/gradle/build-receipt.properties');
    if (receipt == null) {
      return null;
    }
    final String contents = utf8AllowMalformed.decode(receipt.content as List<int>);
    return _nonEmpty(_parseSimpleProperties(contents)['versionNumber']);
  } on Exception catch (e) {
    logger.printTrace('Could not read Gradle build receipt from ${jar.path}: $e');
    return null;
  } on RangeError catch (e) {
    // Truncated or malformed jar bytes can trigger RangeError in package:archive.
    logger.printTrace('Could not read Gradle build receipt from ${jar.path}: $e');
    return null;
  }
}

/// Reads the version of the Gradle distribution that the Gradle wrapper of
/// [androidDirectory] has already downloaded and unpacked, or `null` when it
/// can't be read.
///
/// The wrapper (`org.gradle.wrapper.PathAssembler` and
/// `org.gradle.wrapper.Install`; see
/// https://docs.gradle.org/current/userguide/gradle_wrapper.html) unpacks a
/// distribution to
/// `<distributionBase>/<distributionPath>/<zip name without extension>/<hash>/`
/// and, when the unpack completes, writes `<zip name>.ok` to the matching
/// `<hash>` directory of the zip store. Flutter does not compute the wrapper's
/// hash of the URL. Instead, it reads the version only when exactly one
/// `<hash>` directory has the `.ok` marker and exactly one distribution
/// directory, the same single-directory rule the wrapper itself checks.
String? _getGradleVersionFromInstalledDistribution(
  Directory androidDirectory,
  Logger logger, {
  required Platform platform,
}) {
  try {
    final FileSystem fs = androidDirectory.fileSystem;
    final File wrapperPropertiesFile = getGradleWrapperFile(androidDirectory);
    if (!wrapperPropertiesFile.existsSync()) {
      return null;
    }
    final Map<String, String> wrapper = _readSimpleProperties(wrapperPropertiesFile);
    final String? distributionUrl = wrapper['distributionUrl'];
    final Uri? distributionUri = distributionUrl == null ? null : Uri.tryParse(distributionUrl);
    if (distributionUri == null) {
      return null;
    }
    // Extract the distribution file name the same way Gradle's
    // PathAssembler.getDistName(URI) does: percent-decode the path first, then
    // take the substring after the last '/'.
    // For example: '.../custom-build.zip' -> zipName: 'custom-build.zip',
    // distName: 'custom-build'.
    final String decodedPath = Uri.decodeComponent(distributionUri.path);
    final int lastSlash = decodedPath.lastIndexOf('/');
    final String zipName = lastSlash < 0 ? decodedPath : decodedPath.substring(lastSlash + 1);
    if (zipName.isEmpty ||
        zipName == '.' ||
        zipName == '..' ||
        zipName.contains('/') ||
        zipName.contains(r'\')) {
      return null;
    }
    final int extension = zipName.lastIndexOf('.');
    final String distName = extension < 0 ? zipName : zipName.substring(0, extension);
    if (distName.isEmpty || distName == '.' || distName == '..') {
      return null;
    }

    Directory? gradleUserHome;
    Directory? baseDirectory(String base) => switch (base) {
      'GRADLE_USER_HOME' => gradleUserHome ??= _wrapperGradleUserHome(androidDirectory, platform),
      'PROJECT' => androidDirectory,
      _ => null,
    };
    final Directory? distributionBase = baseDirectory(
      _nonEmpty(wrapper['distributionBase']) ?? 'GRADLE_USER_HOME',
    );
    if (distributionBase == null) {
      return null;
    }
    final Directory? zipBase = baseDirectory(
      _nonEmpty(wrapper['zipStoreBase']) ?? 'GRADLE_USER_HOME',
    );
    if (zipBase == null) {
      return null;
    }
    String relativeWrapperPath(String? rawPath) {
      final String? value = _nonEmpty(rawPath);
      if (value == null) {
        return 'wrapper/dists';
      }
      return value.replaceFirst(_leadingPathSeparatorsRegex, '');
    }

    final Directory distributions = fs.directory(
      fs.path.join(
        distributionBase.path,
        relativeWrapperPath(wrapper['distributionPath']),
        distName,
      ),
    );
    final String zipStore = fs.path.join(
      zipBase.path,
      relativeWrapperPath(wrapper['zipStorePath']),
      distName,
    );
    if (!distributions.existsSync()) {
      logger.printTrace('No unpacked Gradle distribution at ${distributions.path}.');
      return null;
    }
    final installs = <Directory>[
      for (final Directory hashDirectory in distributions.listSync().whereType<Directory>())
        if (fs.file(fs.path.join(zipStore, hashDirectory.basename, '$zipName.ok')).existsSync())
          hashDirectory,
    ];
    if (installs.length != 1) {
      logger.printTrace(
        'Found ${installs.length} completed installs of $distName in ${distributions.path}; '
        'expected exactly 1.',
      );
      return null;
    }
    final List<Directory> roots = installs.single.listSync().whereType<Directory>().toList();
    if (roots.length != 1) {
      return null;
    }
    final Directory lib = roots.single.childDirectory('lib');
    final List<File> jars = lib.existsSync()
        ? lib
              .listSync()
              .whereType<File>()
              .where((File f) => _gradleBaseServicesJarRegex.hasMatch(f.basename))
              .toList()
        : <File>[];
    if (jars.length != 1) {
      return null;
    }
    return _readBuildReceiptVersion(jars.single, logger);
  } on Exception catch (e) {
    // A layout or option format this code does not expect; fall back to the
    // distribution URL instead.
    logger.printTrace('Could not read the unpacked Gradle distribution: $e');
    return null;
  }
}

/// Gets the Gradle version that the Gradle wrapper of [directory] uses.
///
/// Reads the version from the distribution that the wrapper has unpacked (which
/// preserves pre-release qualifiers such as `9.5.0-rc-1`). When that can't be
/// read, parses it from `distributionUrl` in `gradle-wrapper.properties`.
///
/// If the Gradle version is not found, `null` is returned.
/// [directory] should be an android directory.
Future<String?> getGradleVersionFromFile(
  Directory directory,
  Logger logger, {
  Platform platform = const LocalPlatform(),
}) async {
  final String? installedVersion = _getGradleVersionFromInstalledDistribution(
    directory,
    logger,
    platform: platform,
  );
  if (installedVersion != null) {
    return installedVersion;
  }
  final File propertiesFile = getGradleWrapperFile(directory);

  if (propertiesFile.existsSync()) {
    final String wrapperFileContent = propertiesFile.readAsStringSync();

    final RegExpMatch? distributionUrl = distributionUrlRegex.firstMatch(wrapperFileContent);
    if (distributionUrl != null) {
      final String? gradleVersion = parseGradleVersionFromDistributionUrl(distributionUrl.group(0));
      if (gradleVersion != null) {
        return gradleVersion;
      } else {
        // Did not find gradle zip url. Likely this is a bug in our parsing.
        logger.printWarning(_formatParseWarning(wrapperFileContent, type: 'gradle'));
      }
    } else {
      // If no distributionUrl log then treat as if there was no propertiesFile.
      logger.printTrace('$propertiesFile does not provide a Gradle version.');
    }
  } else {
    // Could not find properties file.
    logger.printTrace('$propertiesFile does not exist.');
  }
  return null;
}

/// Returns either the gradle-wrapper.properties value from the passed in
/// [directory] or if not present the version available in local path.
///
/// If gradle version is not found null is returned.
/// [directory] should be an android directory with a build.gradle file.
Future<String?> getGradleVersion(
  Directory directory,
  Logger logger,
  ProcessManager processManager, {
  Platform platform = const LocalPlatform(),
}) async {
  final String? gradleVersion = await getGradleVersionFromFile(
    directory,
    logger,
    platform: platform,
  );
  if (gradleVersion != null) {
    return gradleVersion;
  }
  logger.printTrace('Falling back to system gradle');
  // System installed Gradle version.
  // TODO(reidbaker): Modify this gradle execution to use gradlew.
  if (processManager.canRun('gradle')) {
    final gradleVersionsVerbose =
        (await processManager.run(<String>['gradle', gradleVersionsFlag])).stdout as String;
    // Expected format:
    /*

------------------------------------------------------------
Gradle 7.6
------------------------------------------------------------

Build time:   2022-11-25 13:35:10 UTC
Revision:     daece9dbc5b79370cc8e4fd6fe4b2cd400e150a8

Kotlin:       1.7.10
Groovy:       3.0.13
Ant:          Apache Ant(TM) version 1.10.11 compiled on July 10 2021
JVM:          17.0.6 (Homebrew 17.0.6+0)
OS:           Mac OS X 13.2.1 aarch64
    */
    // Observation shows that the version can have 2 or 3 numbers.
    // Inner parentheticals `(\.\d+)?` denote the optional third value.
    // Outer parentheticals `Gradle (...)` denote a grouping used to extract
    // the version number.
    final gradleVersionRegex = RegExp(r'Gradle\s+(\d+\.\d+(?:\.\d+)?)');
    final RegExpMatch? version = gradleVersionRegex.firstMatch(gradleVersionsVerbose);
    if (version == null) {
      // Most likely a bug in our parse implementation/regex.
      logger.printWarning(_formatParseWarning(gradleVersionsVerbose, type: 'gradle'));
      return null;
    }
    return version.group(1);
  } else {
    logger.printTrace('Could not run system gradle');
    return null;
  }
}

/// Returns the Kotlin Gradle Plugin (KGP) version that the current project
/// depends on if found, `null` otherwise.
/// [androidDirectory] should be an android directory with a `build.gradle` file.
Future<String?> getKgpVersion(
  Directory androidDirectory,
  Logger logger,
  ProcessManager processManager, {
  Platform platform = const LocalPlatform(),
}) async {
  // Maintainers of the kotlin dsl and the kotlin gradle plugin are different.
  //
  // Android Docs refer to the kotlin gradle plugin with either the full name or KGP.
  // Kotlin docs refer to the kotlin gradle plugin as kotlin android plugin.
  //
  // gradle --version or ./gradlew --version will print the kotlin dsl version.
  // This version normally changes with the version of gradle.
  // https://github.com/gradle/gradle/blob/cefbee263181a924ac4efcaace6bda97a55bc0f7/platforms/core-runtime/gradle-cli/src/main/java/org/gradle/launcher/cli/DefaultCommandLineActionFactory.java#L260
  // This version is NOT the version of KGP that the project uses.
  //
  // Instead the kgpVersion task is a custom flutter task dynamically added that can
  // print the kgp version if gradle can run successfully.

  final String gradlew = androidDirectory.childFile(getGradlewFileName(platform)).path;
  if (processManager.canRun(gradlew, workingDirectory: androidDirectory.path)) {
    final ProcessResult command = await processManager.run(<String>[
      gradlew,
      'kgpVersion',
      '-q',
    ], workingDirectory: androidDirectory.path);
    if (command.exitCode == 0) {
      final kgpVersionOutput = command.stdout as String;

      // See expected output defined in
      // flutter/packages/flutter_tools/gradle/src/main/kotlin/FlutterPluginUtils.kt addTaskForKGPVersion
      final kotlinVersionRegex = RegExp(r'KGP Version:\s+(\d+\.\d+(?:\.\d+)?)');
      final RegExpMatch? version = kotlinVersionRegex.firstMatch(kgpVersionOutput);
      if (version != null) {
        return version.group(1);
      }
      // Most likely a bug in our parse implementation/regex.
      logger.printWarning(_formatParseWarning(kgpVersionOutput, type: 'kotlin'));
    } else {
      logger.printTrace('Non zero exit code from gradle task kgpVersion.');
    }
  } else {
    logger.printTrace('Could not run gradle task kgpVersion.');
  }

  // Project valiation code is regularly run on projects that can not build.
  // Because of that this code also attempts to search through known template
  // locations for kotlin versions.

  logger.printTrace('Checking settings for kgp version.');
  File settingsFile = androidDirectory.childFile('settings.gradle');
  if (!settingsFile.existsSync()) {
    settingsFile = androidDirectory.childFile('settings.gradle.kts');
  }

  if (settingsFile.existsSync()) {
    final String settingsFileContent = settingsFile.readAsStringSync();
    final RegExpMatch? settingsMatch = _kotlinGradlePluginRegExpFromId.firstMatch(
      settingsFileContent,
    );

    if (settingsMatch != null) {
      final String? kgpVersion = settingsMatch.namedGroup(_versionGroupName);
      logger.printTrace('$settingsFile provides KGP version: $kgpVersion');
      return kgpVersion;
    }
  } else {
    logger.printTrace('No settings.gradle.kts');
  }

  return null;
}

/// Returns the Android Gradle Plugin (AGP) version that the current project
/// depends on when found, null otherwise.
///
/// The Android plugin version is specified in the `build.gradle`,
/// `build.gradle.kts`, `settings.gradle, or `settings.gradle.kts`
/// files within the project's Android directory ([androidDirectory]).
String? getAgpVersion(Directory androidDirectory, Logger logger) {
  File buildFile = androidDirectory.childFile('build.gradle');
  if (!buildFile.existsSync()) {
    buildFile = androidDirectory.childFile('build.gradle.kts');
  }
  if (!buildFile.existsSync()) {
    logger.printTrace('Cannot find build.gradle/build.gradle.kts in $androidDirectory');
    return null;
  }
  final String buildFileContent = buildFile.readAsStringSync();
  final RegExpMatch? buildMatchClasspath = _androidGradlePluginRegExpFromDependencies.firstMatch(
    buildFileContent,
  );
  if (buildMatchClasspath != null) {
    final String? androidPluginVersion = buildMatchClasspath.namedGroup(_versionGroupName);
    logger.printTrace('$buildFile provides AGP version from classpath: $androidPluginVersion');
    return androidPluginVersion;
  }
  final RegExpMatch? buildMatchId = _androidGradlePluginRegExpFromId.firstMatch(buildFileContent);
  if (buildMatchId != null) {
    final String? androidPluginVersion = buildMatchId.namedGroup(_versionGroupName);
    logger.printTrace('$buildFile provides AGP version from plugin id: $androidPluginVersion');
    return androidPluginVersion;
  }

  logger.printTrace("$buildFile doesn't provide an AGP version. Checking settings.");
  File settingsFile = androidDirectory.childFile('settings.gradle');
  if (!settingsFile.existsSync()) {
    settingsFile = androidDirectory.childFile('settings.gradle.kts');
  }
  if (!settingsFile.existsSync()) {
    logger.printTrace('Cannot find settings.gradle/settings.gradle.kts in $androidDirectory');
    return null;
  }
  final String settingsFileContent = settingsFile.readAsStringSync();
  final RegExpMatch? settingsMatch = _androidGradlePluginRegExpFromId.firstMatch(
    settingsFileContent,
  );

  if (settingsMatch != null) {
    final String? androidPluginVersion = settingsMatch.namedGroup(_versionGroupName);
    logger.printTrace('$settingsFile provides AGP version: $androidPluginVersion');
    return androidPluginVersion;
  }
  logger.printTrace("$settingsFile doesn't provide an AGP version.");
  return null;
}

String _formatParseWarning(String content, {required String type}) {
  return 'Could not parse $type version from: \n'
      '$content \n'
      'If there is a version please look for an existing bug '
      'https://github.com/flutter/flutter/issues/'
      ' and if one does not exist file a new issue.';
}

// Validate that KGP and Gradle are compatible with each other.
//
// Returns true if versions are compatible.
// Null or empty Gradle or KGP version returns false.
// If compatibility cannot be evaluated returns false.
// If versions are newer than the max known version a warning is logged and true
// returned.
//
// Source of truth found here:
// https://kotlinlang.org/docs/gradle-configure-project.html#apply-the-plugin
bool validateGradleAndKGP(Logger logger, {required String? kgpV, required String? gradleV}) {
  if (gradleV == null || kgpV == null || gradleV.isEmpty || kgpV.isEmpty) {
    logger.printTrace('Gradle or KGP version unknown ($gradleV, $kgpV).');
    return false;
  }

  if (isWithinVersionRange(gradleV, min: '0.0', max: oldestConsideredGradleVersion)) {
    logger.printTrace(
      'Gradle version $gradleV older than oldest considered $oldestConsideredGradleVersion',
    );
    return false;
  }

  if (isWithinVersionRange(
    kgpV,
    min: maxKnownAndSupportedKgpVersion,
    max: '100.100',
    inclusiveMin: false,
  )) {
    logger.printTrace(
      'Newer than known KGP version ($kgpV), gradle ($gradleV).'
      '\n Treating as valid configuration.',
    );
    return true;
  }

  // https://kotlinlang.org/docs/gradle-configure-project.html#apply-the-plugin
  // Documentation is non continuous, past versions are known to the
  // publishers of KGP. When covering version ranges beyond what is documented
  // add a comment with the documented value.
  // Continuous KGP version handling is preferred in case an emergency patch to a
  // past release is shipped this code will assume the version range that is closest.

  // Documented max is 2.4.20, using 2.4.29 covers patch versions.
  if (isWithinVersionRange(kgpV, min: '2.4.0', max: '2.4.29')) {
    return isWithinVersionRange(gradleV, min: '8.5', max: '9.5.99', inclusiveMax: false);
  }
  // Documented max is 2.3.10, using 2.3.29 covers patch versions.
  if (isWithinVersionRange(kgpV, min: '2.3.0', max: '2.3.29')) {
    // Documented max is 9.5.0, using 9.5.99 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '7.6.3', max: '9.5.99', inclusiveMax: false);
  }
  // Documented max is 2.2.21, using 2.3.0 covers patch versions.
  if (isWithinVersionRange(kgpV, min: '2.2.20', max: '2.3.0')) {
    // Documented max is 8.14, using 8.14.99 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '7.6.3', max: '8.14.99', inclusiveMax: false);
  }
  if (isWithinVersionRange(kgpV, min: '2.2.0', max: '2.2.10')) {
    // Documented max is 8.14, using 8.14.99 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '7.6.3', max: '8.14.99', inclusiveMax: false);
  }
  if (isWithinVersionRange(kgpV, min: '2.1.20', max: '2.1.21')) {
    // Documented max is 8.12.1, using 8.12.99 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '7.6.3', max: '8.12.99', inclusiveMax: false);
  }
  if (isWithinVersionRange(kgpV, min: '2.1.0', max: '2.1.10')) {
    // Documented max is 8.10, using 8.11 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '7.6.3', max: '8.11', inclusiveMax: false);
  }
  // Documented max is 2.0.21.
  if (isWithinVersionRange(kgpV, min: '2.0.20', max: '2.1', inclusiveMax: false)) {
    // Documented max is 8.5, using 8.9 non inclusive covers patch versions.
    // Kotlin Multiplatform can throw warnings on 8.8.
    return isWithinVersionRange(gradleV, min: '6.8.3', max: '8.9', inclusiveMax: false);
  }
  if (isWithinVersionRange(kgpV, min: '2.0', max: '2.0.20', inclusiveMax: false)) {
    // Documented max is 8.5, using 8.6 non inclusive covers patch versions.
    return isWithinVersionRange(gradleV, min: '6.8.3', max: '8.6', inclusiveMax: false);
  }
  // Documented max is 1.9.25.
  if (isWithinVersionRange(kgpV, min: '1.9.20', max: '2.0', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.8.3', max: '8.1.1');
  }
  // Documented max is 1.9.10.
  if (isWithinVersionRange(kgpV, min: '1.8.20', max: '1.9.20', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.8.3', max: '7.6.0');
  }
  // Documented max is 1.8.11.
  if (isWithinVersionRange(kgpV, min: '1.8.0', max: '1.8.20', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.8.3', max: '7.3.3');
  }
  // Documented max is 1.7.22.
  if (isWithinVersionRange(kgpV, min: '1.7.20', max: '1.8.0', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.7.1', max: '7.1.1');
  }
  // Documented max is 1.7.10.
  if (isWithinVersionRange(kgpV, min: '1.7.0', max: '1.7.20', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.7.1', max: '7.0.2');
  }
  // Documented max is 1.6.21.
  if (isWithinVersionRange(
    kgpV,
    min: oldestDocumentedKgpCompatabilityVersion,
    max: '1.7.0',
    inclusiveMax: false,
  )) {
    return isWithinVersionRange(gradleV, min: '6.1.1', max: '7.0.2');
  }

  logger.printTrace('Unknown KGP-Gradle compatibility, KGP: $kgpV, Gradle: $gradleV');
  return false;
}

// Validate that KGP and AGP are compatible with each other.
//
// Returns true if versions are compatible.
// Null or empty KGP or AGP version returns false.
// If compatibility cannot be evaluated returns false.
// If versions are newer than the max known version a warning is logged and true
// returned.
//
// Source of truth found here:
// https://kotlinlang.org/docs/gradle-configure-project.html#apply-the-plugin
bool validateAgpAndKgp(Logger logger, {required String? kgpV, required String? agpV}) {
  if (agpV == null || kgpV == null || agpV.isEmpty || kgpV.isEmpty) {
    logger.printTrace('KGP or AGP version unknown ($kgpV, $agpV).');
    return false;
  }

  if (isWithinVersionRange(agpV, min: '0.0', max: oldestConsideredAgpVersion)) {
    logger.printTrace(
      'AGP version ($agpV) older than oldest supported $oldestConsideredAgpVersion.',
    );
  }

  if (isWithinVersionRange(
        kgpV,
        min: maxKnownAndSupportedKgpVersion,
        max: '100.100',
        inclusiveMin: false,
      ) ||
      isWithinVersionRange(
        agpV,
        min: maxKnownAgpVersionWithFullKotlinSupport,
        max: '100.100',
        inclusiveMin: false,
      )) {
    logger.printTrace(
      'Newer than known KGP version ($kgpV), AGP ($agpV).'
      '\n Treating as valid configuration.',
    );
    return true;
  }

  // https://kotlinlang.org/docs/gradle-configure-project.html#apply-the-plugin
  // Documentation is non continuous, past versions are known to the
  // publishers of KGP. When covering version ranges beyond what is documented
  // add a comment with the documented value.
  // Continuous KGP version handling is preferred in case an emergency patch to a
  // past release is shipped this code will assume the version range that is closest.

  // Documented max is 2.4.20.
  if (isWithinVersionRange(kgpV, min: '2.4.20', max: '2.4.29')) {
    // Documented max is 9.3.1
    return isWithinVersionRange(agpV, min: '8.2.2', max: '9.3.99', inclusiveMax: false);
  }
  // Documented max is 2.4.10, using 2.4.19 covers patch versions.
  if (isWithinVersionRange(kgpV, min: '2.4.0', max: '2.4.19')) {
    // Documented max is 9.2.0
    return isWithinVersionRange(agpV, min: '8.2.2', max: '9.2.99', inclusiveMax: false);
  }
  // Documented max is 2.3.10
  if (isWithinVersionRange(kgpV, min: '2.3.10', max: '2.3.29')) {
    // Documented max is 9.2.0
    return isWithinVersionRange(agpV, min: '8.2.2', max: '9.2.99', inclusiveMax: false);
  }
  // Documented max is 2.3.0
  if (isWithinVersionRange(kgpV, min: '2.3.0', max: '2.3.10', inclusiveMax: false)) {
    // Documented max is 8.13.0
    return isWithinVersionRange(agpV, min: '8.2.2', max: '8.14', inclusiveMax: false);
  }
  // Documented max is 2.2.20
  if (isWithinVersionRange(kgpV, min: '2.2.20', max: '2.3.0', inclusiveMax: false)) {
    // Documented max is 8.11.1
    return isWithinVersionRange(agpV, min: '7.3.1', max: '8.12', inclusiveMax: false);
  }
  // Documented max is 2.2.10
  if (isWithinVersionRange(kgpV, min: '2.2.0', max: '2.2.19')) {
    // Documented max is 8.10.0
    return isWithinVersionRange(agpV, min: '7.3.1', max: '8.11', inclusiveMax: false);
  }
  // Documented max is 2.1.21
  if (isWithinVersionRange(kgpV, min: '2.1.0', max: '2.1.21')) {
    return isWithinVersionRange(agpV, min: '7.3.1', max: '8.7.2');
  }
  // Documented max is 2.0.21
  if (isWithinVersionRange(kgpV, min: '2.0.20', max: '2.1.0', inclusiveMax: false)) {
    // Documented max is 8.5.
    return isWithinVersionRange(agpV, min: '7.1.3', max: '8.6', inclusiveMax: false);
  }
  // Documented max is 2.0.0.
  if (isWithinVersionRange(kgpV, min: '2.0.0', max: '2.0.20', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '7.1.3', max: '8.3.1');
  }
  // Documented max is 1.9.25
  if (isWithinVersionRange(kgpV, min: '1.9.20', max: '2.0.0', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '4.2.2', max: '8.1.0');
  }
  // Documented max is 1.9.10
  if (isWithinVersionRange(kgpV, min: '1.9.0', max: '1.9.20', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '4.2.2', max: '7.4.0');
  }
  // Documented max is 1.8.22
  if (isWithinVersionRange(kgpV, min: '1.8.20', max: '1.9', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '4.1.3', max: '7.4.0');
  }
  // Documented max is 1.8.11
  if (isWithinVersionRange(kgpV, min: '1.8.0', max: '1.8.20', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '4.1.3', max: '7.2.1');
  }
  // Documented max is 1.7.22
  if (isWithinVersionRange(kgpV, min: '1.7.20', max: '1.8.0', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '3.6.4', max: '7.0.4');
  }
  // Documented max is 1.7.10
  // Documented gap between 1.6.21 and 1.7.0.
  if (isWithinVersionRange(kgpV, min: '1.6.20', max: '1.7.20', inclusiveMax: false)) {
    return isWithinVersionRange(agpV, min: '3.4.3', max: '7.0.2');
  }

  logger.printTrace('Unknown KGP-Gradle compatibility, KGP: $kgpV, AGP: $agpV');
  return false;
}

// Validate that Gradle version and AGP are compatible with each other.
//
// Returns true if versions are compatible.
// Null Gradle version or AGP version returns false.
// If compatibility cannot be evaluated returns false.
// If versions are newer than the max known version a warning is logged and true
// returned.
//
// Source of truth found here:
// https://developer.android.com/studio/releases/gradle-plugin#updating-gradle
// AGP has a minimum version of gradle required but no max starting at
// AGP version 2.3.0+.
bool validateGradleAndAgp(Logger logger, {required String? gradleV, required String? agpV}) {
  if (gradleV == null || agpV == null) {
    logger.printTrace('Gradle version or AGP version unknown ($gradleV, $agpV).');
    return false;
  }

  // First check if versions are too old.
  if (isWithinVersionRange(
    agpV,
    min: '0.0',
    max: oldestConsideredAgpVersion,
    inclusiveMax: false,
  )) {
    logger.printTrace('AGP Version: $agpV is too old.');
    return false;
  }
  if (isWithinVersionRange(
    gradleV,
    min: '0.0',
    max: oldestConsideredGradleVersion,
    inclusiveMax: false,
  )) {
    logger.printTrace('Gradle Version: $gradleV is too old.');
    return false;
  }

  // Check highest supported version before checking unknown versions.
  // https://developer.android.com/build/releases/agp-preview#android-gradle-plugin-compatibility
  if (isWithinVersionRange(agpV, min: '9.0', max: '9.0.99')) {
    return isWithinVersionRange(gradleV, min: '9.0', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '9.1.0', max: '9.1.99')) {
    return isWithinVersionRange(gradleV, min: '9.3.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '9.2.0', max: '9.2.99')) {
    return isWithinVersionRange(gradleV, min: '9.4.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '9.3.0', max: '9.3.99')) {
    return isWithinVersionRange(gradleV, min: '9.5.0', max: maxKnownAndSupportedGradleVersion);
  }
  // Check if versions are newer than the max known versions.
  if (isWithinVersionRange(agpV, min: maxKnownAndSupportedAgpVersion, max: '100.100')) {
    // Assume versions we do not know about are valid but log.
    final bool validGradle = isWithinVersionRange(gradleV, min: '9.5.0', max: '100.00');
    logger.printTrace(
      'Newer than known AGP version ($agpV), gradle ($gradleV).'
      '\n Treating as valid configuration.',
    );
    return validGradle;
  }

  // Begin Known Gradle <-> AGP validation.
  if (isWithinVersionRange(agpV, min: '8.13.0', max: '8.13.99')) {
    return isWithinVersionRange(gradleV, min: '8.13', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.12.0', max: '8.12.99')) {
    return isWithinVersionRange(gradleV, min: '8.13', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.11.0', max: '8.11.99')) {
    return isWithinVersionRange(gradleV, min: '8.13', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.10.0', max: '8.10.99')) {
    return isWithinVersionRange(gradleV, min: '8.11.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.9.0', max: '8.9.99')) {
    return isWithinVersionRange(gradleV, min: '8.11.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.8.0', max: '8.8.99')) {
    return isWithinVersionRange(gradleV, min: '8.10.2', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.7.0', max: '8.7.99')) {
    return isWithinVersionRange(gradleV, min: '8.9', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.6.0', max: '8.6.99')) {
    return isWithinVersionRange(gradleV, min: '8.7', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.5.0', max: '8.5.99')) {
    return isWithinVersionRange(gradleV, min: '8.7', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.4.0', max: '8.4.99')) {
    return isWithinVersionRange(gradleV, min: '8.6', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.3.0', max: '8.3.99')) {
    return isWithinVersionRange(gradleV, min: '8.4', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.2.0', max: '8.2.99')) {
    return isWithinVersionRange(gradleV, min: '8.2', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '8.0.0', max: '8.1.99')) {
    return isWithinVersionRange(gradleV, min: '8.0', max: maxKnownAndSupportedGradleVersion);
  }
  // Max agp here is a made up version to contain all 7.4 changes.
  if (isWithinVersionRange(agpV, min: '7.4', max: '7.5')) {
    return isWithinVersionRange(gradleV, min: '7.5', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '7.3', max: '7.4', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '7.4', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '7.2', max: '7.3', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '7.3.3', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '7.1', max: '7.2', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '7.2', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '7.0', max: '7.1', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '7.0', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '4.2.0', max: '7.0', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.7.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '4.1.0', max: '4.2.0', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.5', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '4.0.0', max: '4.1.0', inclusiveMax: false)) {
    return isWithinVersionRange(gradleV, min: '6.1.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '3.6.0', max: '3.6.4')) {
    return isWithinVersionRange(gradleV, min: '5.6.4', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '3.5.0', max: '3.5.4')) {
    return isWithinVersionRange(gradleV, min: '5.4.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '3.4.0', max: '3.4.3')) {
    return isWithinVersionRange(gradleV, min: '5.1.1', max: maxKnownAndSupportedGradleVersion);
  }
  if (isWithinVersionRange(agpV, min: '3.3.0', max: '3.3.3')) {
    return isWithinVersionRange(gradleV, min: '4.10.1', max: maxKnownAndSupportedGradleVersion);
  }

  logger.printTrace('Unknown Gradle-AGP compatibility, Gradle: $gradleV, AGP: $agpV');
  return false;
}

/// Validate that the [javaVersion] and [gradleVersion] are compatible with
/// each other.
///
/// Source of truth:
/// https://docs.gradle.org/current/userguide/compatibility.html#java
bool validateJavaAndGradle(
  Logger logger, {
  required String? javaVersion,
  required String? gradleVersion,
}) {
  // https://docs.gradle.org/current/userguide/compatibility.html#java
  const oldestConsideredJavaVersion = '1.8';
  const oldestDocumentedJavaGradleCompatibility = '2.0';

  // Begin Java <-> Gradle validation.

  if (javaVersion == null || gradleVersion == null) {
    logger.printTrace('Java version or Gradle version unknown ($javaVersion, $gradleVersion).');
    return false;
  }

  // First check if versions are too old.
  if (isWithinVersionRange(
    javaVersion,
    min: '1.1',
    max: oldestConsideredJavaVersion,
    inclusiveMax: false,
  )) {
    logger.printTrace('Java Version: $javaVersion is too old.');
    return false;
  }
  if (isWithinVersionRange(
    gradleVersion,
    min: '0.0',
    max: oldestDocumentedJavaGradleCompatibility,
    inclusiveMax: false,
  )) {
    logger.printTrace('Gradle Version: $gradleVersion is too old.');
    return false;
  }

  // Check if versions are newer than the max supported versions.
  if (isWithinVersionRange(javaVersion, min: oneMajorVersionHigherJavaVersion, max: '100.100')) {
    // Assume versions Java versions newer than [maxSupportedJavaVersion]
    // required a higher gradle version.
    final bool validGradle = isWithinVersionRange(
      gradleVersion,
      min: maxKnownAndSupportedGradleVersion,
      max: '100.00',
    );
    logger.printWarning(
      'Newer than known valid Java version ($javaVersion), gradle ($gradleVersion).'
      '\n Treating as valid configuration.',
    );
    return validGradle;
  }

  // Begin known Java <-> Gradle evaluation.
  for (final JavaGradleCompat data in _javaGradleCompatList) {
    if (isWithinVersionRange(
      javaVersion,
      min: data.javaMin,
      max: data.javaMax,
      inclusiveMax: false,
    )) {
      // Null max value should be treated as unbounded on the max side.
      return isWithinVersionRange(
        gradleVersion,
        min: data.gradleMin,
        max: data.gradleMax ?? '100.100',
      );
    }
  }

  logger.printTrace(
    'Unknown Java-Gradle compatibility, Java: $javaVersion, Gradle: $gradleVersion',
  );
  return false;
}

/// Returns compatibility information for the valid range of Gradle versions for
/// the specified Java version.
///
/// Returns null when the tooling has not documented the compatible Gradle
/// versions for the Java version (either the version is too old or too new). If
/// this seems like a mistake, the caller may need to update the
/// [_javaGradleCompatList] detailing Java/Gradle compatibility.
JavaGradleCompat? getValidGradleVersionRangeForJavaVersion(Logger logger, {required String javaV}) {
  for (final JavaGradleCompat data in _javaGradleCompatList) {
    if (isWithinVersionRange(javaV, min: data.javaMin, max: data.javaMax, inclusiveMax: false)) {
      return data;
    }
  }

  logger.printTrace('Unable to determine valid Gradle version range for Java version $javaV.');
  return null;
}

/// Validate that the specified Java and Android Gradle Plugin (AGP) versions are
/// compatible with each other.
///
/// Returns true when the specified Java and AGP versions are
/// definitely compatible; True if AGP is newer than known, otherwise, false. In addition,
/// this will return false when either a null Java or AGP version is provided.
///
/// Source of truth are the AGP release notes:
/// https://developer.android.com/build/releases/gradle-plugin
bool validateJavaAndAgp(Logger logger, {required String? javaV, required String? agpV}) {
  if (javaV == null || agpV == null) {
    logger.printTrace('Java version or AGP version unknown ($javaV, $agpV).');
    return false;
  }

  // Check if AGP version is too old to perform validation.
  if (isWithinVersionRange(
    agpV,
    min: '1.0',
    max: oldestDocumentedJavaAgpCompatibilityVersion,
    inclusiveMax: false,
  )) {
    logger.printTrace('AGP Version: $agpV is too old to determine Java compatibility.');
    return false;
  }

  if (isWithinVersionRange(
    agpV,
    min: maxKnownAndSupportedAgpVersion,
    max: '100.100',
    inclusiveMin: false,
  )) {
    logger.printTrace('AGP Version: $agpV is too new to determine Java compatibility.');
    return true;
  }

  // Begin known Java <-> AGP evaluation.
  for (final JavaAgpCompat data in _javaAgpCompatList) {
    if (isWithinVersionRange(agpV, min: data.agpMin, max: data.agpMax)) {
      return isWithinVersionRange(javaV, min: data.javaMin, max: '100.100');
    }
  }

  logger.printTrace('Unknown Java-AGP compatibility $javaV, $agpV');
  return false;
}

/// Returns compatibility information concerning the minimum AGP
/// version for the specified Java version.
JavaAgpCompat? getMinimumAgpVersionForJavaVersion(Logger logger, {required String javaV}) {
  for (final JavaAgpCompat data in _javaAgpCompatList) {
    if (isWithinVersionRange(javaV, min: data.javaMin, max: '100.100')) {
      return data;
    }
  }

  logger.printTrace('Unable to determine minimum AGP version for specified Java version.');
  return null;
}

/// Returns valid Java range for specified Gradle and AGP versions.
///
/// Assumes that gradleV and agpV are compatible versions.
VersionRange getJavaVersionFor({required String gradleV, required String agpV}) {
  // Find minimum Java version based on AGP compatibility.
  String? minJavaVersion;
  for (final JavaAgpCompat data in _javaAgpCompatList) {
    if (isWithinVersionRange(agpV, min: data.agpMin, max: data.agpMax)) {
      minJavaVersion = data.javaMin;
    }
  }

  // Find maximum Java version based on Gradle compatibility.
  String? maxJavaVersion;
  for (final JavaGradleCompat data in _javaGradleCompatList.reversed) {
    if (isWithinVersionRange(
      gradleV,
      min: data.gradleMin,
      max: maxKnownAndSupportedGradleVersion,
    )) {
      maxJavaVersion = data.javaMax;
    }
  }

  return VersionRange(minJavaVersion, maxJavaVersion);
}

/// Returns the Gradle version that is required by the given Android Gradle plugin version
/// by picking the largest compatible version from
/// https://developer.android.com/studio/releases/gradle-plugin#updating-gradle
String getGradleVersionFor(String agpV) {
  final compatList = <GradleForAgp>[
    GradleForAgp(agpMin: '1.0.0', agpMax: '1.1.3', minRequiredGradle: '2.3'),
    GradleForAgp(agpMin: '1.2.0', agpMax: '1.3.1', minRequiredGradle: '2.9'),
    GradleForAgp(agpMin: '1.5.0', agpMax: '1.5.0', minRequiredGradle: '2.2.1'),
    GradleForAgp(agpMin: '2.0.0', agpMax: '2.1.2', minRequiredGradle: '2.13'),
    GradleForAgp(agpMin: '2.1.3', agpMax: '2.2.3', minRequiredGradle: '2.14.1'),
    GradleForAgp(agpMin: '2.3.0', agpMax: '2.9.9', minRequiredGradle: '3.3'),
    GradleForAgp(agpMin: '3.0.0', agpMax: '3.0.9', minRequiredGradle: '4.1'),
    GradleForAgp(agpMin: '3.1.0', agpMax: '3.1.9', minRequiredGradle: '4.4'),
    GradleForAgp(agpMin: '3.2.0', agpMax: '3.2.1', minRequiredGradle: '4.6'),
    GradleForAgp(agpMin: '3.3.0', agpMax: '3.3.2', minRequiredGradle: '4.10.2'),
    GradleForAgp(agpMin: '3.4.0', agpMax: '3.5.0', minRequiredGradle: '5.6.2'),
    GradleForAgp(agpMin: '4.0.0', agpMax: '4.1.0', minRequiredGradle: '6.7'),
    // 7.5 is a made up value to include everything through 7.4.*
    GradleForAgp(agpMin: '7.0.0', agpMax: '7.5', minRequiredGradle: '7.5'),
    // Use 0 and 99 as a patch values to signify every AGP patch version with
    // that major and minor version.
    GradleForAgp(agpMin: '8.0.0', agpMax: '8.1.99', minRequiredGradle: '8.0'),
    GradleForAgp(agpMin: '8.2.0', agpMax: '8.2.99', minRequiredGradle: '8.2'),
    GradleForAgp(agpMin: '8.3.0', agpMax: '8.3.99', minRequiredGradle: '8.4'),
    GradleForAgp(agpMin: '8.4.0', agpMax: '8.4.99', minRequiredGradle: '8.6'),
    GradleForAgp(agpMin: '8.5.0', agpMax: '8.6.99', minRequiredGradle: '8.7'),
    GradleForAgp(agpMin: '8.7.0', agpMax: '8.7.99', minRequiredGradle: '8.9'),
    GradleForAgp(agpMin: '8.8.0', agpMax: '8.8.99', minRequiredGradle: '8.10.2'),
    GradleForAgp(agpMin: '8.9.0', agpMax: '8.9.99', minRequiredGradle: '8.11.1'),
    GradleForAgp(agpMin: '8.10.0', agpMax: '8.10.99', minRequiredGradle: '8.11.1'),
    GradleForAgp(agpMin: '8.11.0', agpMax: '8.11.99', minRequiredGradle: '8.14'),
    GradleForAgp(agpMin: '8.12.0', agpMax: '8.12.99', minRequiredGradle: '8.14'),
    GradleForAgp(agpMin: '8.13.0', agpMax: '8.13.99', minRequiredGradle: '8.14'),
    GradleForAgp(agpMin: '9.0', agpMax: '9.0.99', minRequiredGradle: '9.1.0'),
    GradleForAgp(agpMin: '9.1.0', agpMax: '9.1.99', minRequiredGradle: '9.3.1'),
    GradleForAgp(agpMin: '9.2.0', agpMax: '9.2.99', minRequiredGradle: '9.4.1'),
    GradleForAgp(agpMin: '9.3.0', agpMax: '9.3.99', minRequiredGradle: '9.5.0'),
    // Assume if AGP is newer than this code knows about return the highest gradle
    // version we know about.
    GradleForAgp(
      agpMin: maxKnownAgpVersion,
      agpMax: maxKnownAgpVersion,
      minRequiredGradle: maxKnownAndSupportedGradleVersion,
    ),
  ];
  for (final data in compatList) {
    if (isWithinVersionRange(agpV, min: data.agpMin, max: data.agpMax)) {
      return data.minRequiredGradle;
    }
  }
  if (isWithinVersionRange(agpV, min: maxKnownAgpVersion, max: '100.100')) {
    return maxKnownAndSupportedGradleVersion;
  }
  throwToolExit('Unsupported Android Plugin version: $agpV.');
}

/// Overwrite local.properties in the specified Flutter project's Android
/// sub-project, if needed.
///
/// If [requireAndroidSdk] is true (the default) and no Android SDK is found,
/// this will fail with a [ToolExit].
void updateLocalProperties({
  required Cache cache,
  required FlutterProject project,
  Analytics? analytics,
  AndroidSdk? androidSdk,
  BuildInfo? buildInfo,
  FileSystemUtils? fileSystemUtils,
  Logger? logger,
  bool requireAndroidSdk = true,
}) {
  if (requireAndroidSdk && androidSdk == null) {
    exitWithNoSdkMessage(
      analytics: analytics ?? const NoOpAnalytics(),
      logger: logger ?? BufferLogger.test(),
    );
  }
  final File localProperties = project.android.localPropertiesFile;
  var changed = false;

  SettingsFile settings;
  if (localProperties.existsSync()) {
    settings = SettingsFile.parseFromFile(localProperties);
  } else {
    settings = SettingsFile();
    changed = true;
  }

  void changeIfNecessary(String key, String? value) {
    if (settings.values[key] == value) {
      return;
    }
    if (value == null) {
      settings.values.remove(key);
    } else {
      settings.values[key] = value;
    }
    changed = true;
  }

  final FileSystemUtils fsUtils =
      fileSystemUtils ??
      FileSystemUtils(fileSystem: project.directory.fileSystem, platform: const LocalPlatform());

  if (androidSdk != null) {
    changeIfNecessary('sdk.dir', fsUtils.escapePath(androidSdk.directory.path));
  }

  changeIfNecessary('flutter.sdk', fsUtils.escapePath(cache.flutterRoot));
  if (buildInfo != null) {
    changeIfNecessary('flutter.buildMode', buildInfo.modeName);
    final String? buildName = validatedBuildNameForPlatform(
      TargetPlatform.android_arm,
      buildInfo.buildName ?? project.manifest.buildName,
      logger ?? BufferLogger.test(),
    );
    changeIfNecessary('flutter.versionName', buildName);
    final String? buildNumber = validatedBuildNumberForPlatform(
      TargetPlatform.android_arm,
      buildInfo.buildNumber ?? project.manifest.buildNumber,
      logger ?? BufferLogger.test(),
    );
    changeIfNecessary('flutter.versionCode', buildNumber);
  }

  if (changed) {
    settings.writeContents(localProperties);
  }
}

/// Logs an analytics event indicating the Android SDK is missing and throws a [ToolExit].
void exitWithNoSdkMessage({required Analytics analytics, required Logger logger}) {
  analytics.send(
    Event.flutterBuildInfo(
      label: 'unsupported-project',
      buildType: 'gradle',
      error: 'android-sdk-not-found',
    ),
  );
  throwToolExit(
    '${logger.terminal.warningMark} No Android SDK found. '
    'Try setting the ANDROID_HOME environment variable.',
  );
}

// Data class to hold normal/defined Java <-> Gradle compatibility criteria.
//
// The [javaMax] is exclusive in terms of supporting the noted [gradleMin],
// whereas [javaMin] is inclusive.
// Gradle Max is not required and when unset should mean unbound.
@immutable
class JavaGradleCompat {
  const JavaGradleCompat({
    required this.javaMin,
    required this.javaMax,
    required this.gradleMin,
    this.gradleMax,
  });

  final String javaMin;
  final String javaMax;
  final String gradleMin;
  final String? gradleMax;

  @override
  bool operator ==(Object other) =>
      other is JavaGradleCompat &&
      other.javaMin == javaMin &&
      other.javaMax == javaMax &&
      other.gradleMin == gradleMin &&
      other.gradleMax == gradleMax;

  @override
  int get hashCode => Object.hash(javaMin, javaMax, gradleMin, gradleMax);

  @override
  String toString() {
    return '$javaMin, $javaMax, $gradleMin, $gradleMax';
  }
}

// Data class to hold defined Java <-> AGP compatibility criteria.
//
// The [agpMin] and [agpMax] are inclusive in terms of having the
// noted [javaMin] and [javaDefault] versions.
@immutable
class JavaAgpCompat {
  const JavaAgpCompat({
    required this.javaMin,
    required this.javaDefault,
    required this.agpMin,
    required this.agpMax,
  });

  final String javaMin;
  final String javaDefault;
  final String agpMin;
  final String agpMax;

  @override
  bool operator ==(Object other) =>
      other is JavaAgpCompat &&
      other.javaMin == javaMin &&
      other.javaDefault == javaDefault &&
      other.agpMin == agpMin &&
      other.agpMax == agpMax;

  @override
  int get hashCode => Object.hash(javaMin, javaDefault, agpMin, agpMax);
}

class GradleForAgp {
  GradleForAgp({required this.agpMin, required this.agpMax, required this.minRequiredGradle});

  final String agpMin;
  final String agpMax;
  final String minRequiredGradle;
}

// Returns gradlew file name based on the platform.
String getGradlewFileName(Platform platform) {
  if (platform.isWindows) {
    return 'gradlew.bat';
  } else {
    return 'gradlew';
  }
}

@visibleForTesting
const maxGradleVersionForJavaPre17 = '8.14.100';

/// List of compatible Java/Gradle versions.
///
/// Should be updated when a new version of Java is supported by a new version
/// of Gradle, as https://docs.gradle.org/current/userguide/compatibility.html
/// details.
var _javaGradleCompatList = const <JavaGradleCompat>[
  JavaGradleCompat(javaMin: '25', javaMax: '26', gradleMin: '9.1.0'),
  JavaGradleCompat(javaMin: '24', javaMax: '25', gradleMin: '8.14'),
  JavaGradleCompat(javaMin: '23', javaMax: '24', gradleMin: '8.10'),
  JavaGradleCompat(javaMin: '22', javaMax: '23', gradleMin: '8.7'),
  JavaGradleCompat(javaMin: '21', javaMax: '22', gradleMin: '8.4'),
  JavaGradleCompat(javaMin: '20', javaMax: '21', gradleMin: '8.1'),
  JavaGradleCompat(javaMin: '19', javaMax: '20', gradleMin: '7.6'),
  JavaGradleCompat(javaMin: '18', javaMax: '19', gradleMin: '7.5'),
  JavaGradleCompat(javaMin: '17', javaMax: '18', gradleMin: '7.3'),
  JavaGradleCompat(
    javaMin: '16',
    javaMax: '17',
    gradleMin: '7.0',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '15',
    javaMax: '16',
    gradleMin: '6.7',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '14',
    javaMax: '15',
    gradleMin: '6.3',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '13',
    javaMax: '14',
    gradleMin: '6.0',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '12',
    javaMax: '13',
    gradleMin: '5.4',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '11',
    javaMax: '12',
    gradleMin: '5.0',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  // 1.11 is a made up java version to cover everything in 1.10.*
  JavaGradleCompat(
    javaMin: '1.10',
    javaMax: '1.11',
    gradleMin: '4.7',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '1.9',
    javaMax: '1.10',
    gradleMin: '4.3',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
  JavaGradleCompat(
    javaMin: '1.8',
    javaMax: '1.9',
    gradleMin: '2.0',
    gradleMax: maxGradleVersionForJavaPre17,
  ),
];

// List of compatible Java/AGP versions, where agpMax versions are inclusive.
//
// Should be updated whenever a new version of AGP is released as
// https://developer.android.com/build/releases/gradle-plugin details.
var _javaAgpCompatList = const <JavaAgpCompat>[
  JavaAgpCompat(
    javaMin: '17',
    javaDefault: '17',
    agpMin: '8.0',
    agpMax: maxKnownAndSupportedAgpVersion,
  ),
  JavaAgpCompat(javaMin: '11', javaDefault: '11', agpMin: '7.0', agpMax: '7.4'),
  JavaAgpCompat(
    // You may use JDK 1.7 with AGP 4.2, but we treat 1.8 as the default since
    // it is used by default for this AGP version and lower versions of Java
    // are deprecated for executing Gradle.
    javaMin: '1.8',
    javaDefault: '1.8',
    agpMin: '4.2',
    agpMax: '4.2',
  ),
];

/// Provides access to [GradleUtils].
abstract interface class GradleUtilsProvider {
  GradleUtils get gradleUtils;
}
