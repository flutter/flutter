// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../base/file_system.dart';
import '../../base/project_migrator.dart';
import '../../base/version.dart';
import '../../project.dart';
import '../gradle_utils.dart';

// The upgrade targets are the lowest versions that the Flutter Gradle Plugin
// accepts without a warning (the `warn*Version` values in
// DependencyVersionChecker.kt), so that a migrated project builds cleanly and
// keeps building after the next increase of the minimum versions.
//
// Each dependency's known template versions for the current major series are
// stored as a single append-only list in strictly ascending order: the last
// entry is the upgrade target, and every earlier entry is upgraded to it. When
// raising a `warn*Version` within the same major version, append the new
// version rather than replacing an existing entry. See
// packages/flutter_tools/lib/src/android/README.md.
//
// template_dependency_version_migration_test.dart keeps the lists and error
// minimums in sync with DependencyVersionChecker.kt.

/// Known template Gradle versions for the current major series, in ascending
/// order.
///
/// The last entry is [templateGradleUpgradeTarget]; earlier entries form
/// [templateGradleVersionsToUpgrade]. Only template versions are listed, so
/// that versions chosen by a developer are left alone.
///  * 9.1.0: Flutter 3.44 and the pre-releases before Flutter 3.47.
///  * 9.3.1: Flutter 3.47 and the pre-releases before Flutter 3.50.
///  * 9.5.0: Flutter 3.50 (`warnGradleVersion`).
@visibleForTesting
const templateGradleVersions = <String>['9.1.0', '9.3.1', '9.5.0'];

/// Gradle version that projects are upgraded to.
@visibleForTesting
String get templateGradleUpgradeTarget => templateGradleVersions.last;

/// Gradle versions that `flutter create` wrote and that are upgraded to
/// [templateGradleUpgradeTarget].
@visibleForTesting
final Set<String> templateGradleVersionsToUpgrade = Set<String>.unmodifiable(
  templateGradleVersions.sublist(0, templateGradleVersions.length - 1),
);

/// The minimum Gradle version that Flutter supports (`errorGradleVersion` in
/// DependencyVersionChecker.kt).
@visibleForTesting
const minimumGradleVersion = '9.3.1';

/// Known template Android Gradle Plugin (AGP) versions for the current major
/// series, in ascending order.
///
/// The last entry is [templateAgpUpgradeTarget]; earlier entries form
/// [templateAgpVersionsToUpgrade].
///  * 9.0.1: Flutter 3.44 and the pre-releases before Flutter 3.47.
///  * 9.1.0: Flutter 3.47 and the pre-releases before Flutter 3.50.
///  * 9.3.1: Flutter 3.50 (`warnAGPVersion`).
@visibleForTesting
const templateAgpVersions = <String>['9.0.1', '9.1.0', '9.3.1'];

/// Android Gradle Plugin (AGP) version that projects are upgraded to when
/// their Gradle and Kotlin Gradle Plugin versions support it.
@visibleForTesting
String get templateAgpUpgradeTarget => templateAgpVersions.last;

/// AGP versions that `flutter create` wrote and that are upgraded to
/// [templateAgpUpgradeTarget] or [minimumAgpUpgradeTarget].
@visibleForTesting
final Set<String> templateAgpVersionsToUpgrade = Set<String>.unmodifiable(
  templateAgpVersions.sublist(0, templateAgpVersions.length - 1),
);

/// AGP version that projects are upgraded to when their Gradle or KGP version
/// doesn't support [templateAgpUpgradeTarget], for example because the Gradle
/// wrapper pins a checksum, opted out of upgrades, or KGP is pinned to an older
/// version.
///
/// The minimum AGP version that Flutter supports (`errorAGPVersion` in
/// DependencyVersionChecker.kt).
@visibleForTesting
const minimumAgpUpgradeTarget = '9.1.1';

/// Known template Kotlin Gradle Plugin (KGP) versions for the current major
/// series, in ascending order.
///
/// The last entry is [templateKgpUpgradeTarget]; earlier entries form
/// [templateKgpVersionsToUpgrade].
///  * 2.3.20: Flutter 3.44 and the pre-releases before Flutter 3.47.
///  * 2.4.0: Flutter 3.47 and the pre-releases before Flutter 3.50.
///  * 2.4.20: Flutter 3.50 (`warnKGPVersion`).
@visibleForTesting
const templateKgpVersions = <String>['2.3.20', '2.4.0', '2.4.20'];

/// Kotlin Gradle Plugin (KGP) version that projects are upgraded to.
@visibleForTesting
String get templateKgpUpgradeTarget => templateKgpVersions.last;

/// KGP versions that `flutter create` wrote and that are upgraded to
/// [templateKgpUpgradeTarget].
@visibleForTesting
final Set<String> templateKgpVersionsToUpgrade = Set<String>.unmodifiable(
  templateKgpVersions.sublist(0, templateKgpVersions.length - 1),
);

/// The minimum KGP version that Flutter supports (`errorKGPVersion` in
/// DependencyVersionChecker.kt).
@visibleForTesting
const minimumKgpVersion = '2.4.10';

/// Text that can be added anywhere in `settings.gradle` or
/// `settings.gradle.kts`, for example in a comment, to opt out of AGP and KGP
/// upgrades in [TemplateDependencyVersionMigration].
@visibleForTesting
const pluginVersionOptOutFlag = 'NoFlutterAndroidPluginVersionUpgrade';

/// Gradle distribution types that `flutter create` and `gradle wrapper` write.
///
/// Other suffixes, such as `rc-1-all`, are pre-releases whose upgraded URL
/// might not exist.
const _gradleDistributionTypes = <String>{'all', 'bin'};

/// Matches an uncommented `distributionSha256Sum` in `gradle-wrapper.properties`,
/// with any of the separators that Java properties files allow.
final _distributionSha256SumRegExp = RegExp(
  r'^\s*distributionSha256Sum(?:\s*[=:]|\s)',
  multiLine: true,
);

/// Matches KGP plugin declarations whose version is not a literal
/// `id("org.jetbrains.kotlin.android") version "..."`, such as
/// `kotlin("android")` or version-catalog aliases like
/// `alias(libs.plugins.kotlin.android)`.
final _otherKgpDeclarationRegExp = RegExp(
  r'''\bkotlin\(\s*["']android["']\s*\)|\borg\.jetbrains\.kotlin\.android\b|\bkotlin\.android\b''',
);

/// Matches an AGP or KGP plugin declaration with a literal version in
/// `settings.gradle(.kts)` after comments have been masked out, such as:
///
///  * Kotlin DSL: `id("com.android.application") version "9.1.0" apply false`
///  * Groovy DSL: `id 'com.android.library' version '9.1.0' apply false`
///
/// This is separate from the AGP and KGP version regexes in gradle_utils.dart
/// because it must also match `com.android.library`, which editable add-to-app
/// host apps declare, and needs the prefix length so that only the version
/// slice is replaced.
final _pluginDeclarationRegExp = RegExp(
  r'''(?<prefix>\bid\s*\(?\s*(?<quote>['"])(?<id>com\.android\.application|com\.android\.library|org\.jetbrains\.kotlin\.android)\k<quote>\s*\)?\s+version\s*\(?\s*\k<quote>)(?<version>[^'"\r\n]+)(?=\k<quote>)''',
);

/// Returns a copy of [source] of identical length with `// ...` line comments
/// and `/* ... */` block comments (including unstarred multi-line block
/// comments) replaced by spaces, while preserving `\r`, `\n`, and string
/// literals.
String _maskComments(String source) {
  final buffer = StringBuffer();
  final int length = source.length;
  var i = 0;
  var inLineComment = false;
  var inBlockComment = false;
  String? quoteDelimiter;

  while (i < length) {
    final int codeUnit = source.codeUnitAt(i);
    if (inLineComment) {
      if (codeUnit == 0x0A /* \n */ || codeUnit == 0x0D /* \r */ ) {
        inLineComment = false;
        buffer.writeCharCode(codeUnit);
      } else {
        buffer.write(' ');
      }
      i++;
      continue;
    }
    if (inBlockComment) {
      if (codeUnit == 0x2A /* * */ && i + 1 < length && source.codeUnitAt(i + 1) == 0x2F /* / */ ) {
        inBlockComment = false;
        buffer.write('  ');
        i += 2;
      } else if (codeUnit == 0x0A /* \n */ || codeUnit == 0x0D /* \r */ ) {
        buffer.writeCharCode(codeUnit);
        i++;
      } else {
        buffer.write(' ');
        i++;
      }
      continue;
    }
    if (quoteDelimiter != null) {
      if (quoteDelimiter.length == 1 && codeUnit == 0x5C /* \ */ && i + 1 < length) {
        buffer.write(source.substring(i, i + 2));
        i += 2;
      } else if (quoteDelimiter.length == 1 &&
          (codeUnit == 0x0A /* \n */ || codeUnit == 0x0D /* \r */ )) {
        quoteDelimiter = null;
        buffer.writeCharCode(codeUnit);
        i++;
      } else if (source.startsWith(quoteDelimiter, i)) {
        buffer.write(quoteDelimiter);
        i += quoteDelimiter.length;
        quoteDelimiter = null;
      } else {
        buffer.writeCharCode(codeUnit);
        i++;
      }
      continue;
    }
    if (codeUnit == 0x2F /* / */ && i + 1 < length) {
      final int next = source.codeUnitAt(i + 1);
      if (next == 0x2F /* / */ ) {
        inLineComment = true;
        buffer.write('  ');
        i += 2;
        continue;
      }
      if (next == 0x2A /* * */ ) {
        inBlockComment = true;
        buffer.write('  ');
        i += 2;
        continue;
      }
    }
    if (codeUnit == 0x22 /* " */ ) {
      if (source.startsWith('"""', i)) {
        quoteDelimiter = '"""';
        buffer.write('"""');
        i += 3;
      } else {
        quoteDelimiter = '"';
        buffer.write('"');
        i++;
      }
      continue;
    }
    if (codeUnit == 0x27 /* ' */ ) {
      if (source.startsWith("'''", i)) {
        quoteDelimiter = "'''";
        buffer.write("'''");
        i += 3;
      } else {
        quoteDelimiter = "'";
        buffer.write("'");
        i++;
      }
      continue;
    }
    buffer.writeCharCode(codeUnit);
    i++;
  }
  return buffer.toString();
}

/// Upgrades the Gradle, Android Gradle Plugin (AGP), and Kotlin Gradle Plugin
/// (KGP) versions that earlier `flutter create` templates wrote and that are
/// now below Flutter's warning-free (`warn*Version`) versions.
///
/// Without this migration, projects created with Flutter 3.44 or 3.47 fail to
/// build after the developer upgrades Flutter, even though the developer never
/// chose these versions.
///
/// This migration upgrades `gradle-wrapper.properties` first and then
/// `settings.gradle(.kts)` using the resulting Gradle version and
/// post-migration KGP version. To avoid surprising developers who manage these
/// versions themselves, it:
///
///  * Only changes the template versions in [templateGradleVersionsToUpgrade],
///    [templateAgpVersionsToUpgrade], and [templateKgpVersionsToUpgrade], and
///    stays within the same major version. AGP 8 projects are left alone
///    because moving to AGP 9 needs other changes.
///  * Only changes Gradle in a `services.gradle.org` `distributionUrl` using a
///    standard `all` or `bin` distribution without `distributionSha256Sum`, so
///    mirrors, pre-releases, and checksum-pinned wrappers are left alone.
///  * Only changes literal versions in `id(...) version "..."` plugin
///    declarations in `settings.gradle(.kts)`. Versions from a version catalog
///    or a variable aren't changed.
///  * Upgrades AGP to [templateAgpUpgradeTarget] when both the project's
///    effective Gradle version and post-migration KGP version support it,
///    otherwise to [minimumAgpUpgradeTarget] when both support that, and
///    otherwise leaves AGP alone, so that it doesn't create an incompatible
///    AGP/Gradle/KGP combination.
///  * Honors [gradleWrapperUpgradeOptOutFlag] in `gradle-wrapper.properties`
///    and [pluginVersionOptOutFlag] in `settings.gradle(.kts)`.
class TemplateDependencyVersionMigration extends ProjectMigrator {
  TemplateDependencyVersionMigration(AndroidProject project, super.logger) : _project = project;

  final AndroidProject _project;

  @override
  Future<void> migrate() async {
    final Version? gradleVersion = _migrateGradleWrapper();
    _migrateSettings(gradleVersion);
  }

  /// Parses the Gradle version from [contents] when it uses a standard
  /// `services.gradle.org` distribution, or returns null otherwise.
  Version? _parseGradleVersion(String contents) {
    final RegExpMatch? match = gradleOrgVersionMatch.firstMatch(contents);
    if (match == null || !_gradleDistributionTypes.contains(match.group(2))) {
      return null;
    }
    return Version.parse(match.group(1));
  }

  /// Migrates `gradle-wrapper.properties` if needed and returns the effective
  /// Gradle version on disk afterwards (keeping the pre-migration version if
  /// the upgrade is skipped or fails to write).
  Version? _migrateGradleWrapper() {
    final File gradleWrapperFile = getGradleWrapperFile(_project.hostAppGradleRoot);
    if (!gradleWrapperFile.existsSync()) {
      logger.printTrace('${gradleWrapperFile.basename} not found, skipping Gradle upgrade.');
      return null;
    }
    final String contents;
    try {
      contents = gradleWrapperFile.readAsStringSync();
    } on FileSystemException catch (e) {
      logger.printTrace('Failed to read ${gradleWrapperFile.basename}: $e');
      return null;
    }
    final Version? currentVersion = _parseGradleVersion(contents);
    if (contents.contains(gradleWrapperUpgradeOptOutFlag)) {
      logger.printTrace(
        "Skipping Gradle upgrade because '$gradleWrapperUpgradeOptOutFlag' is in "
        '${gradleWrapperFile.basename}.',
      );
      return currentVersion;
    }
    if (_distributionSha256SumRegExp.hasMatch(contents)) {
      // The checksum belongs to the current distribution, so changing only the
      // URL would make the wrapper fail to verify the download.
      logger.printTrace(
        'Skipping Gradle upgrade because ${gradleWrapperFile.basename} pins '
        'distributionSha256Sum.',
      );
      return currentVersion;
    }

    String? fromVersion;
    final String updated = contents.replaceAllMapped(gradleOrgVersionMatch, (Match match) {
      final String? version = match.group(1);
      final String? distribution = match.group(2);
      if (version == null ||
          !templateGradleVersionsToUpgrade.contains(version) ||
          !_gradleDistributionTypes.contains(distribution)) {
        return match[0]!;
      }
      fromVersion = version;
      return match[0]!.replaceFirst('gradle-$version-', 'gradle-$templateGradleUpgradeTarget-');
    });
    if (fromVersion == null || updated == contents) {
      return currentVersion;
    }

    try {
      gradleWrapperFile.writeAsStringSync(updated);
    } on FileSystemException catch (e) {
      logger.printError(
        'Failed to process/migrate ${gradleWrapperFile.basename} during migration: $e',
      );
      return currentVersion;
    }

    final bool belowMinimum = Version.parse(fromVersion)! < Version.parse(minimumGradleVersion)!;
    logger.printStatus(
      'Upgraded Gradle from $fromVersion to $templateGradleUpgradeTarget, the lowest '
      'version that Flutter supports without a warning. To keep the previous version, '
      'undo the change${belowMinimum ? ',' : ' and'} '
      "add a comment containing '$gradleWrapperUpgradeOptOutFlag' to "
      '${gradleWrapperFile.basename}'
      '${belowMinimum ? ', and build with --android-skip-build-dependency-validation.' : '.'}',
    );
    return Version.parse(templateGradleUpgradeTarget);
  }

  /// Migrates AGP and KGP versions in `settings.gradle(.kts)` using the
  /// effective [gradleVersion] from [_migrateGradleWrapper].
  void _migrateSettings(Version? gradleVersion) {
    final File settingsFile = _project.settingsGradleFile;
    if (!settingsFile.existsSync()) {
      logger.printTrace(
        '${settingsFile.basename} not found, skipping Android Gradle Plugin and '
        'Kotlin Gradle Plugin upgrade.',
      );
      return;
    }
    final String contents;
    try {
      contents = settingsFile.readAsStringSync();
    } on FileSystemException catch (e) {
      logger.printTrace('Failed to read ${settingsFile.basename}: $e');
      return;
    }
    if (contents.contains(pluginVersionOptOutFlag)) {
      logger.printTrace(
        'Skipping Android Gradle Plugin and Kotlin Gradle Plugin upgrade because '
        "'$pluginVersionOptOutFlag' is in ${settingsFile.basename}.",
      );
      return;
    }

    final String masked = _maskComments(contents);
    final List<RegExpMatch> matches = _pluginDeclarationRegExp.allMatches(masked).toList();
    if (matches.isEmpty) {
      return;
    }

    String? effectiveKgpVersion;
    var hasUnknownKgp = false;
    for (final match in matches) {
      if (match.namedGroup('id') == 'org.jetbrains.kotlin.android') {
        final String currentKgp = match.namedGroup('version')!;
        if (currentKgp.contains(r'$') || Version.parse(currentKgp) == null) {
          hasUnknownKgp = true;
        } else {
          effectiveKgpVersion = templateKgpVersionsToUpgrade.contains(currentKgp)
              ? templateKgpUpgradeTarget
              : currentKgp;
        }
        break;
      }
    }
    if (effectiveKgpVersion == null &&
        !hasUnknownKgp &&
        _otherKgpDeclarationRegExp.hasMatch(masked)) {
      hasUnknownKgp = true;
    }

    // Not gradle_utils.validateGradleAndAgp, which also rejects Gradle versions
    // newer than the newest one Flutter knows about.
    bool gradleSupports(String agpVersion) =>
        gradleVersion != null && gradleVersion >= Version.parse(getGradleVersionFor(agpVersion))!;
    bool kgpSupports(String agpVersion) {
      if (hasUnknownKgp) {
        return agpVersion == minimumAgpUpgradeTarget;
      }
      return effectiveKgpVersion == null ||
          validateAgpAndKgp(logger, kgpV: effectiveKgpVersion, agpV: agpVersion);
    }

    bool supports(String agpVersion) => gradleSupports(agpVersion) && kgpSupports(agpVersion);

    final String? agpTarget = supports(templateAgpUpgradeTarget)
        ? templateAgpUpgradeTarget
        : supports(minimumAgpUpgradeTarget)
        ? minimumAgpUpgradeTarget
        : null;
    final bool gradleSupportsTarget = gradleSupports(templateAgpUpgradeTarget);
    final bool kgpSupportsTarget = kgpSupports(templateAgpUpgradeTarget);
    if (agpTarget != templateAgpUpgradeTarget) {
      if (!gradleSupportsTarget) {
        logger.printTrace(
          'AGP $templateAgpUpgradeTarget requires Gradle '
          '${getGradleVersionFor(templateAgpUpgradeTarget)} or later, and the project uses '
          'Gradle ${gradleVersion ?? 'of an unknown version'}, so the Android Gradle Plugin '
          '${agpTarget == null ? 'is not upgraded' : 'is upgraded to $agpTarget at most'}.',
        );
      }
      if (!kgpSupportsTarget) {
        logger.printTrace(
          'AGP $templateAgpUpgradeTarget is not compatible with Kotlin Gradle Plugin '
          '${effectiveKgpVersion ?? 'of an unknown version'}, so the Android Gradle Plugin '
          '${agpTarget == null ? 'is not upgraded' : 'is upgraded to $agpTarget at most'}.',
        );
      }
    }

    final buffer = StringBuffer();
    var lastIndex = 0;
    final upgrades = <String>[];
    var anyBelowMinimum = false;

    for (final match in matches) {
      final String id = match.namedGroup('id')!;
      final String currentVersion = match.namedGroup('version')!;
      final String? targetVersion = switch (id) {
        'org.jetbrains.kotlin.android' when templateKgpVersionsToUpgrade.contains(currentVersion) =>
          templateKgpUpgradeTarget,
        'com.android.application' || 'com.android.library'
            when templateAgpVersionsToUpgrade.contains(currentVersion) =>
          agpTarget,
        _ => null,
      };
      if (targetVersion == null) {
        continue;
      }
      final isKgp = id == 'org.jetbrains.kotlin.android';
      final pluginName = isKgp ? 'the Kotlin Gradle Plugin' : 'the Android Gradle Plugin';
      final String minVersion = isKgp ? minimumKgpVersion : minimumAgpUpgradeTarget;
      if (Version.parse(currentVersion)! < Version.parse(minVersion)!) {
        anyBelowMinimum = true;
      }
      if (targetVersion == minimumAgpUpgradeTarget) {
        final String upgradeRequirements;
        if (!gradleSupportsTarget && !kgpSupportsTarget) {
          upgradeRequirements =
              'Gradle to ${getGradleVersionFor(templateAgpUpgradeTarget)} or later, '
              'the Kotlin Gradle Plugin to $templateKgpUpgradeTarget or later, and '
              '$pluginName to $templateAgpUpgradeTarget or later';
        } else if (!kgpSupportsTarget) {
          upgradeRequirements =
              'the Kotlin Gradle Plugin to $templateKgpUpgradeTarget or later and '
              '$pluginName to $templateAgpUpgradeTarget or later';
        } else {
          upgradeRequirements =
              'Gradle to ${getGradleVersionFor(templateAgpUpgradeTarget)} or later and '
              '$pluginName to $templateAgpUpgradeTarget or later';
        }
        upgrades.add(
          'Upgraded $pluginName from $currentVersion to $targetVersion, the minimum '
          'version that Flutter supports. To remove the warning, upgrade '
          '$upgradeRequirements.',
        );
      } else {
        upgrades.add(
          'Upgraded $pluginName from $currentVersion to $targetVersion, the lowest '
          'version that Flutter supports without a warning.',
        );
      }
      final int versionStart = match.start + match.namedGroup('prefix')!.length;
      final int versionEnd = match.end;
      buffer
        ..write(contents.substring(lastIndex, versionStart))
        ..write(targetVersion);
      lastIndex = versionEnd;
    }

    if (upgrades.isEmpty) {
      return;
    }
    buffer.write(contents.substring(lastIndex));
    final updated = buffer.toString();

    try {
      settingsFile.writeAsStringSync(updated);
    } on FileSystemException catch (e) {
      logger.printError('Failed to process/migrate ${settingsFile.basename} during migration: $e');
      return;
    }

    upgrades.forEach(logger.printStatus);
    final versionPhrase = upgrades.length == 1 ? 'previous version' : 'previous versions';
    logger.printStatus(
      'To keep the $versionPhrase, undo the change${anyBelowMinimum ? ',' : ' and'} '
      "add a comment containing '$pluginVersionOptOutFlag' to ${settingsFile.basename}"
      '${anyBelowMinimum ? ', and build with --android-skip-build-dependency-validation.' : '.'}',
    );
  }
}
