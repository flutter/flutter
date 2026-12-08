// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../base/file_system.dart';
import '../../base/project_migrator.dart';
import '../../base/version.dart';
import '../../project.dart';
import '../gradle_utils.dart';

/// The Gradle, Android Gradle Plugin (AGP), and Kotlin Gradle Plugin (KGP)
/// versions written by a Flutter release's Android project templates.
@visibleForTesting
typedef TemplateDependencyVersions = ({
  String flutterRelease,
  String gradle,
  String agp,
  String? kgp,
});

/// Historical Flutter template dependency version sets for the current major
/// version series (Gradle 9 / AGP 9), in release order.
///
/// This list starts at Flutter 3.44, the first stable release on Gradle 9 and
/// AGP 9. Earlier releases (such as Flutter 3.41 and `3.44.0-0.*.pre`, which
/// wrote Gradle 8.14, AGP 8.11.1, and KGP 2.2.20) are intentionally omitted
/// because crossing from AGP 8 to AGP 9 requires separate project changes.
///
/// Matching a full release version set (rather than upgrading each dependency
/// independently) makes it more likely the project was left on Flutter's
/// template defaults. Developers can still choose those same versions
/// intentionally, and can opt out with [gradleWrapperUpgradeOptOutFlag] in
/// `gradle-wrapper.properties` or [pluginVersionOptOutFlag] in
/// `settings.gradle(.kts)`.
///
/// A matched set is upgraded only when at least one of its versions is strictly
/// below Flutter's minimum supported (`error*MinVersion`) versions in
/// `gradle_utils.dart`, so warn-only projects are left alone. When upgraded,
/// the project moves to [currentTemplateDependencyVersions] (the current
/// template / `warn*Version` versions) so it builds without warnings and
/// survives the next minimum-version bump.
///
/// When raising the template versions in `gradle_utils.dart` within the same
/// major version, append the previous release's template set here rather than
/// overwriting an earlier entry. See
/// `packages/flutter_tools/lib/src/android/README.md`.
///
/// `template_dependency_version_migration_test.dart` keeps the target template
/// constants and `error*MinVersion` constants aligned with
/// `DependencyVersionChecker.kt`.
@visibleForTesting
const historicalTemplateDependencyVersions = <TemplateDependencyVersions>[
  (flutterRelease: '3.44 (3.44.0 - 3.46.0-0.3.pre)', gradle: '9.1.0', agp: '9.0.1', kgp: '2.3.20'),
  (flutterRelease: '3.47 (3.47.0 - 3.49.0-0.2.pre)', gradle: '9.3.1', agp: '9.1.0', kgp: '2.4.0'),
];

/// Current Flutter template dependency versions, referenced directly from
/// `gradle_utils.dart` (with `kgp` nullable so future built-in-Kotlin templates
/// can omit standalone KGP).
@visibleForTesting
const TemplateDependencyVersions currentTemplateDependencyVersions = (
  flutterRelease: 'current',
  gradle: templateDefaultGradleVersion,
  agp: templateAndroidGradlePluginVersion,
  kgp: templateKotlinGradlePluginVersion,
);

/// Text that can be added anywhere in `settings.gradle` or
/// `settings.gradle.kts`, for example in a comment, to opt out of
/// [TemplateDependencyVersionMigration].
@visibleForTesting
const pluginVersionOptOutFlag = 'NoFlutterAndroidPluginVersionUpgrade';

const _agpAppPluginId = 'com.android.application';
const _agpLibraryPluginId = 'com.android.library';
const _kgpPluginId = 'org.jetbrains.kotlin.android';

/// Gradle distribution types that `flutter create` and `gradle wrapper` write.
///
/// Other suffixes, such as `rc-1-all`, are pre-releases whose upgraded URL
/// might not exist.
const _gradleDistributionTypes = <String>{'all', 'bin'};

/// Matches any uncommented `distributionUrl` property line in
/// `gradle-wrapper.properties`.
final _anyDistributionUrlLineRegExp = RegExp(r'^\s*distributionUrl(?:\s*[=:]|\s)', multiLine: true);

/// Matches trailing horizontal whitespace at the end of a line.
final _trailingLineWhitespaceRegExp = RegExp(r'^[ \t\r]*$');

/// Matches an uncommented `distributionSha256Sum` in `gradle-wrapper.properties`,
/// with any of the separators that Java properties files allow.
final _distributionSha256SumRegExp = RegExp(
  r'^\s*distributionSha256Sum(?:\s*[=:]|\s)',
  multiLine: true,
);

/// Matches an uncommented `android.builtInKotlin` property entry in
/// `gradle.properties` (case-sensitive key, matching Gradle and
/// `DisableBuiltInKotlinMigration`).
final _builtInKotlinPropertyRegExp = RegExp(
  r'^\s*android\.builtInKotlin(?=$|[ \t=:])(?:[ \t]*[=:][ \t]*|[ \t]+)?(.*)$',
  multiLine: true,
);

/// Matches uncommented AGP or KGP plugin declarations with a literal quoted
/// version in `settings.gradle(.kts)`.
///
/// Reuses [gradlePluginIdVersionRegExp]'s line-anchored comment lookbehind so
/// this migrator shares the same comment handling convention as
/// `gradle_utils.dart`.
final RegExp _pluginDeclarationRegExp = gradlePluginIdVersionRegExp(
  const <String>[_agpAppPluginId, _agpLibraryPluginId, _kgpPluginId],
  versionPattern: r'''[^'"\r\n]+''',
  requireClosingQuote: true,
);

/// Matches uncommented AGP references in `settings.gradle(.kts)` so multi-AGP
/// builds (such as `com.android.dynamic-feature` or a sibling
/// `com.android.library`) and version-catalog aliases prevent a partial upgrade.
final _otherAgpDeclarationRegExp = RegExp(
  r'''(?<=^[^/*\r\n]*)(?:\bcom\.android\.(?:application|library|dynamic-feature|test|lint|asset-pack|asset-pack-bundle|fused-library)\b|\bandroid\.(?:application|library|dynamic-feature|test)\b|\bandroid(?:Application|Library|DynamicFeature|Test)\b)''',
  multiLine: true,
);

/// Matches uncommented KGP references in `settings.gradle(.kts)` so shorthand or
/// catalog declarations such as `kotlin("android")`,
/// `alias(libs.plugins.kotlin.android)`, or `alias(libs.plugins.kotlinAndroid)`
/// prevent a false template match.
final _otherKgpDeclarationRegExp = RegExp(
  r'''(?<=^[^/*\r\n]*)(?:\bkotlin\(\s*["']android["']\s*\)|\borg\.jetbrains\.kotlin\.android\b|\bkotlin\.android\b|\bkotlinAndroid\b)''',
  multiLine: true,
);

/// Atomically upgrades a project's Gradle, Android Gradle Plugin (AGP), and
/// Kotlin Gradle Plugin (KGP) versions when they match an entry in
/// [historicalTemplateDependencyVersions] that has fallen below Flutter's
/// minimum supported (`error*MinVersion`) versions.
///
/// Without this migration, projects created with older templates (such as
/// Flutter 3.44 or 3.47) fail to build after upgrading Flutter.
///
/// To avoid forcibly migrating warn-only setups or partially editing customized
/// projects, this migration runs only when all of the following hold:
///
///  * Both `gradle-wrapper.properties` and `settings.gradle(.kts)` exist, are
///    readable, and contain neither [gradleWrapperUpgradeOptOutFlag] nor
///    [pluginVersionOptOutFlag].
///  * `gradle-wrapper.properties` has a single uncommented `distributionUrl`
///    pointing at a standard `all` or `bin` zip on `services.gradle.org` with
///    no `distributionSha256Sum`.
///  * `settings.gradle(.kts)` has exactly one matched AGP plugin declaration
///    (`com.android.application` or `com.android.library`), at most one matched
///    KGP plugin declaration, and no unrecognized uncommented AGP or KGP
///    references.
///    (Requiring unique matches also avoids rewriting an unstarred multi-line
///    block comment that sits beside an active declaration.)
///  * The tuple `(gradle, agp, kgp)` matches an entry in
///    [historicalTemplateDependencyVersions], and `android.builtInKotlin` in
///    `gradle.properties` agrees with whether that template omits KGP (default
///    `true` on AGP 9 when unset; `DisableBuiltInKotlinMigration` runs before
///    this migrator during builds).
///  * At least one version in the matched entry is strictly below
///    [errorGradleMinVersion], [errorAgpMinVersion], or [errorKgpMinVersion].
///  * Every component stays within the same major version, does not downgrade,
///    keeps standalone vs. built-in Kotlin unchanged, and satisfies
///    [getGradleVersionFor] and [validateAgpAndKgp].
class TemplateDependencyVersionMigration extends ProjectMigrator {
  TemplateDependencyVersionMigration(
    this._project,
    super.logger, {
    @visibleForTesting this._historicalVersions = historicalTemplateDependencyVersions,
    @visibleForTesting this._targetVersions = currentTemplateDependencyVersions,
    @visibleForTesting this._targetModuleAgp = templateAndroidGradlePluginVersionForModule,
    @visibleForTesting this._errorGradleMin = errorGradleMinVersion,
    @visibleForTesting this._errorAgpMin = errorAgpMinVersion,
    @visibleForTesting this._errorKgpMin = errorKgpMinVersion,
  });

  final AndroidProject _project;
  final List<TemplateDependencyVersions> _historicalVersions;
  final TemplateDependencyVersions _targetVersions;
  final String _targetModuleAgp;
  final String _errorGradleMin;
  final String _errorAgpMin;
  final String _errorKgpMin;

  @override
  Future<void> migrate() async {
    final File wrapperFile = getGradleWrapperFile(_project.hostAppGradleRoot);
    final File settingsFile = _project.settingsGradleFile;
    final File gradlePropertiesFile = _project.hostAppGradleRoot.childFile('gradle.properties');

    final String? wrapperContents = _readIfExists(wrapperFile);
    final String? settingsContents = _readIfExists(settingsFile);
    if (wrapperContents == null || settingsContents == null) {
      return;
    }

    final bool? builtInKotlinEnabled = _isBuiltInKotlinEnabled(gradlePropertiesFile);
    if (builtInKotlinEnabled == null) {
      return;
    }

    if (wrapperContents.contains(gradleWrapperUpgradeOptOutFlag)) {
      logger.printTrace(
        "Skipping template dependency version upgrade because '$gradleWrapperUpgradeOptOutFlag' "
        'is in ${wrapperFile.basename}.',
      );
      return;
    }
    if (settingsContents.contains(pluginVersionOptOutFlag)) {
      logger.printTrace(
        "Skipping template dependency version upgrade because '$pluginVersionOptOutFlag' "
        'is in ${settingsFile.basename}.',
      );
      return;
    }
    if (_distributionSha256SumRegExp.hasMatch(wrapperContents)) {
      // The checksum belongs to the current distribution, so changing the URL
      // would make the wrapper fail to verify the download.
      logger.printTrace(
        'Skipping template dependency version upgrade because ${wrapperFile.basename} pins '
        'distributionSha256Sum.',
      );
      return;
    }

    final RegExpMatch? gradleMatch = _matchSingleStandardGradleUrl(wrapperContents);
    if (gradleMatch == null) {
      return;
    }
    final String currentGradle = gradleMatch.group(1)!;

    final List<RegExpMatch> pluginMatches = _pluginDeclarationRegExp
        .allMatches(settingsContents)
        .toList();
    final agpMatches = <RegExpMatch>[];
    final kgpMatches = <RegExpMatch>[];
    for (final match in pluginMatches) {
      if (match.namedGroup('id') == _kgpPluginId) {
        kgpMatches.add(match);
      } else {
        agpMatches.add(match);
      }
    }
    if (agpMatches.length != 1 || kgpMatches.length > 1) {
      if (agpMatches.length > 1 || kgpMatches.length > 1) {
        logger.printTrace(
          'Found multiple AGP or KGP plugin declarations in ${settingsFile.basename}; '
          'skipping template dependency version upgrade.',
        );
      }
      return;
    }
    final bool hasUnrecognizedAgp = _otherAgpDeclarationRegExp
        .allMatches(settingsContents)
        .any(
          (RegExpMatch m) =>
              !agpMatches.any((RegExpMatch a) => m.start >= a.start && m.end <= a.end),
        );
    final bool hasUnrecognizedKgp = _otherKgpDeclarationRegExp
        .allMatches(settingsContents)
        .any(
          (RegExpMatch m) =>
              !kgpMatches.any((RegExpMatch k) => m.start >= k.start && m.end <= k.end),
        );
    if (hasUnrecognizedAgp || hasUnrecognizedKgp) {
      return;
    }

    final RegExpMatch agpMatch = agpMatches.single;
    final String agpId = agpMatch.namedGroup('id')!;
    final String currentAgp = agpMatch.namedGroup('version')!;
    final RegExpMatch? kgpMatch = kgpMatches.singleOrNull;
    final String? currentKgp = kgpMatch?.namedGroup('version');

    final TemplateDependencyVersions? versionMatch = _historicalVersions
        .where(
          (TemplateDependencyVersions entry) =>
              entry.gradle == currentGradle && entry.agp == currentAgp && entry.kgp == currentKgp,
        )
        .firstOrNull;
    if (versionMatch == null) {
      return;
    }
    if ((versionMatch.kgp == null) != builtInKotlinEnabled) {
      logger.printTrace(
        'Skipping template dependency version upgrade because android.builtInKotlin is '
        '${builtInKotlinEnabled ? 'enabled' : 'disabled'}, which does not match the Flutter '
        '${versionMatch.flutterRelease} template.',
      );
      return;
    }

    if (!_hasVersionBelowMinimum(versionMatch)) {
      logger.printTrace(
        'Matched Flutter ${versionMatch.flutterRelease} template versions, but all meet '
        "Flutter's minimum supported versions; skipping automatic upgrade.",
      );
      return;
    }

    final String targetGradle = _targetVersions.gradle;
    final String targetAgp = agpId == _agpLibraryPluginId ? _targetModuleAgp : _targetVersions.agp;
    final String? targetKgp = _targetVersions.kgp;
    if (!_canUpgradeTuple(
      versionMatch,
      targetGradle: targetGradle,
      targetAgp: targetAgp,
      targetKgp: targetKgp,
    )) {
      return;
    }

    final String updatedWrapper = currentGradle == targetGradle
        ? wrapperContents
        : wrapperContents.replaceRange(
            gradleMatch.start,
            gradleMatch.end,
            gradleMatch[0]!.replaceFirst('gradle-$currentGradle-', 'gradle-$targetGradle-'),
          );

    final replacements = <({RegExpMatch match, String target})>[
      if (currentAgp != targetAgp) (match: agpMatch, target: targetAgp),
      if (kgpMatch != null && currentKgp != targetKgp) (match: kgpMatch, target: targetKgp!),
    ]..sort((a, b) => a.match.start.compareTo(b.match.start));

    final String updatedSettings = _replacePluginVersions(settingsContents, replacements);
    final wrapperChanged = updatedWrapper != wrapperContents;
    final settingsChanged = updatedSettings != settingsContents;
    if (!wrapperChanged && !settingsChanged) {
      return;
    }

    if (wrapperChanged) {
      try {
        wrapperFile.writeAsStringSync(updatedWrapper);
      } on FileSystemException catch (e) {
        logger.printError('Failed to process/migrate ${wrapperFile.basename} during migration: $e');
        return;
      }
    }
    if (settingsChanged) {
      try {
        settingsFile.writeAsStringSync(updatedSettings);
      } on FileSystemException catch (e) {
        logger.printError(
          'Failed to process/migrate ${settingsFile.basename} during migration: $e',
        );
        if (wrapperChanged) {
          try {
            wrapperFile.writeAsStringSync(wrapperContents);
          } on FileSystemException catch (rollbackError) {
            logger.printError(
              'Failed to restore ${wrapperFile.basename} after migration error: $rollbackError',
            );
          }
        }
        return;
      }
    }

    final changes = <String>[
      if (wrapperChanged) 'Gradle $currentGradle -> $targetGradle',
      if (currentAgp != targetAgp) 'AGP $currentAgp -> $targetAgp',
      if (kgpMatch != null && currentKgp != targetKgp) 'KGP $currentKgp -> $targetKgp',
    ];
    logger.printStatus(
      'Upgraded Android build dependencies matching the Flutter ${versionMatch.flutterRelease} '
      'template (${changes.join(', ')}) because the previous versions are below the minimum '
      'versions that Flutter supports. The new versions are the lowest versions supported '
      'without a warning. To keep the previous versions, undo the changes, add a comment '
      "containing '$gradleWrapperUpgradeOptOutFlag' to ${wrapperFile.basename} (or "
      "'$pluginVersionOptOutFlag' to ${settingsFile.basename}), and build with "
      '--android-skip-build-dependency-validation.',
    );
  }

  String? _readIfExists(File file) {
    if (!file.existsSync()) {
      logger.printTrace(
        '${file.basename} not found, skipping template dependency version upgrade.',
      );
      return null;
    }
    try {
      return file.readAsStringSync();
    } on FileSystemException catch (e) {
      logger.printTrace('Failed to read ${file.basename}: $e');
      return null;
    }
  }

  /// Mirrors `FlutterPluginUtils.isBuiltInKotlinEnabled` for AGP 9+: returns
  /// `true` when `android.builtInKotlin` is unset or its last entry is `true`
  /// (case-insensitive), `false` otherwise, or `null` if reading fails.
  bool? _isBuiltInKotlinEnabled(File gradlePropertiesFile) {
    if (!gradlePropertiesFile.existsSync()) {
      return true;
    }
    final String contents;
    try {
      contents = gradlePropertiesFile.readAsStringSync();
    } on FileSystemException catch (e) {
      logger.printTrace('Failed to read ${gradlePropertiesFile.basename}: $e');
      return null;
    }
    final Iterable<RegExpMatch> matches = _builtInKotlinPropertyRegExp.allMatches(contents);
    if (matches.isEmpty) {
      return true;
    }
    return matches.last.group(1)!.trim().toLowerCase() == 'true';
  }

  RegExpMatch? _matchSingleStandardGradleUrl(String contents) {
    final List<RegExpMatch> allUrlLines = _anyDistributionUrlLineRegExp
        .allMatches(contents)
        .toList();
    if (allUrlLines.length != 1) {
      return null;
    }
    final RegExpMatch? match = gradleOrgVersionMatch.firstMatch(contents);
    if (match == null ||
        match.start != allUrlLines.single.start ||
        !_gradleDistributionTypes.contains(match.group(2))) {
      return null;
    }
    final int lineEnd = contents.indexOf('\n', match.end);
    final String trailing = contents.substring(match.end, lineEnd < 0 ? contents.length : lineEnd);
    if (!_trailingLineWhitespaceRegExp.hasMatch(trailing)) {
      return null;
    }
    return match;
  }

  bool _hasVersionBelowMinimum(TemplateDependencyVersions template) {
    return _isLessThan(template.gradle, _errorGradleMin) ||
        _isLessThan(template.agp, _errorAgpMin) ||
        (template.kgp != null && _isLessThan(template.kgp!, _errorKgpMin));
  }

  bool _canUpgradeTuple(
    TemplateDependencyVersions from, {
    required String targetGradle,
    required String targetAgp,
    required String? targetKgp,
  }) {
    if ((from.kgp == null) != (targetKgp == null)) {
      logger.printTrace(
        'Skipping template dependency version upgrade because the target changes whether '
        'standalone KGP is declared.',
      );
      return false;
    }
    if (!_isSameMajorUpgradeOrEqual(from.gradle, targetGradle) ||
        !_isSameMajorUpgradeOrEqual(from.agp, targetAgp) ||
        (from.kgp != null && !_isSameMajorUpgradeOrEqual(from.kgp!, targetKgp!))) {
      return false;
    }
    final Version? parsedTargetGradle = Version.parse(targetGradle);
    final Version? minGradleForTargetAgp = Version.parse(getGradleVersionFor(targetAgp));
    if (parsedTargetGradle == null ||
        minGradleForTargetAgp == null ||
        parsedTargetGradle < minGradleForTargetAgp) {
      logger.printTrace(
        'Skipping template dependency version upgrade because AGP $targetAgp requires Gradle '
        '${getGradleVersionFor(targetAgp)} or later (target is $targetGradle).',
      );
      return false;
    }
    if (targetKgp != null && !validateAgpAndKgp(logger, kgpV: targetKgp, agpV: targetAgp)) {
      logger.printTrace(
        'Skipping template dependency version upgrade because AGP $targetAgp is not compatible '
        'with KGP $targetKgp.',
      );
      return false;
    }
    return true;
  }

  static bool _isLessThan(String current, String minimum) {
    final Version? parsedCurrent = Version.parse(current);
    final Version? parsedMinimum = Version.parse(minimum);
    return parsedCurrent != null && parsedMinimum != null && parsedCurrent < parsedMinimum;
  }

  static bool _isSameMajorUpgradeOrEqual(String from, String to) {
    final Version? parsedFrom = Version.parse(from);
    final Version? parsedTo = Version.parse(to);
    return parsedFrom != null &&
        parsedTo != null &&
        parsedFrom.major == parsedTo.major &&
        parsedFrom <= parsedTo;
  }

  static String _replacePluginVersions(
    String contents,
    List<({RegExpMatch match, String target})> replacements,
  ) {
    if (replacements.isEmpty) {
      return contents;
    }
    final buffer = StringBuffer();
    var lastIndex = 0;
    for (final (:RegExpMatch match, :String target) in replacements) {
      final int versionStart = match.start + match.namedGroup('prefix')!.length;
      buffer
        ..write(contents.substring(lastIndex, versionStart))
        ..write(target);
      lastIndex = match.end;
    }
    buffer.write(contents.substring(lastIndex));
    return buffer.toString();
  }
}
