// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../../base/file_system.dart';
import '../../base/project_migrator.dart';
import '../../project.dart';
import '../gradle_properties.dart';

/// Marker comment written above `android.newDsl=false` by the app and module
/// templates.
const String kNewDslTemplateMarker = '# This newDsl flag was added by the Flutter template';

/// Marker comment written above `android.newDsl=false` by [DisableNewDslMigration].
const String kNewDslMigratorMarker =
    '# This newDsl flag was added automatically by Flutter migrator';

const String _newDslFlagText = '$kNewDslMigratorMarker\nandroid.newDsl=false';

/// Whether [gradleProperties] enables built-in Kotlin.
///
/// Evaluates the last `android.builtInKotlin` entry in [gradleProperties]
/// using `java.util.Properties` parsing rules and case-insensitive `'true'`
/// matching, mirroring `FlutterPluginUtils.isBuiltInKotlinEnabled` via Kotlin
/// `String.toBoolean()`. Trailing whitespace (such as `'true '`) or a bare
/// `android.builtInKotlin` line without a value evaluates to `false`.
/// Without an entry, built-in Kotlin counts as enabled, which is the Android
/// Gradle Plugin's default and what `isBuiltInKotlinEnabled` returns.
/// `DisableBuiltInKotlinMigration` adds `android.builtInKotlin=false` to
/// projects whose app applies the `kotlin-android` plugin.
///
/// Only the project's `gradle.properties` file is read. An
/// `android.builtInKotlin` value set in `~/.gradle/gradle.properties` or with
/// `-P` is not seen.
bool hasBuiltInKotlinEnabled(String gradleProperties) {
  final String? value = lastGradlePropertyValue(gradleProperties, 'android.builtInKotlin');
  return value == null || value.toLowerCase() == 'true';
}

bool _hasNewDslEntry(String gradleProperties) =>
    lastGradlePropertyValue(gradleProperties, 'android.newDsl') != null;

/// Whether [project] can build with `android.newDsl` enabled.
///
/// Requires [hasBuiltInKotlinEnabled] on [gradleProperties] and an empty
/// [AndroidProject.newDslBlockingBuildFiles] list across the app, module,
/// deferred component, and native Android plugin Gradle build scripts.
///
/// Applying `kotlin-android` or referencing legacy AGP DSL and variant APIs
/// fails when `android.newDsl` is enabled, so projects with blocking build
/// files or unresolved plugin metadata keep the `android.newDsl=false`
/// opt-out.
bool isReadyForNewDsl(AndroidProject project, String gradleProperties) {
  if (!hasBuiltInKotlinEnabled(gradleProperties)) {
    return false;
  }
  return project.newDslBlockingBuildFiles?.isEmpty ?? false;
}

/// Migrate from enabled new DSL by default to disabled new DSL by default.
///
/// Projects where [isReadyForNewDsl] returns `true` skip adding the opt-out
/// and build with the Android Gradle Plugin default (`android.newDsl=true`).
/// For details, see: https://developer.android.com/build/releases/agp-9-0-0-release-notes#android-gradle-plugin-changed-dsl
class DisableNewDslMigration extends ProjectMigrator {
  DisableNewDslMigration(AndroidProject project, super.logger)
    : _project = project,
      _gradlePropertiesFile = project.hostAppGradleRoot.childFile('gradle.properties');

  final AndroidProject _project;
  final File _gradlePropertiesFile;

  bool _addedOptOut = false;

  /// Whether [migrate] wrote `android.newDsl=false` during the current run.
  bool get addedOptOut => _addedOptOut;

  @override
  Future<void> migrate() async {
    _addedOptOut = false;
    if (!_gradlePropertiesFile.existsSync()) {
      if (isReadyForNewDsl(_project, '')) {
        logger.printTrace(
          'Built-in Kotlin is enabled and scanned Gradle build files do not '
          'block the new DSL, skipping the new DSL opt-out.',
        );
        return;
      }
      logger.printTrace(
        'The gradle.properties file was not found. Creating it with a disabled new DSL flag.',
      );
      try {
        await _gradlePropertiesFile.writeAsString('$_newDslFlagText\n');
        _addedOptOut = true;
      } on FileSystemException catch (e) {
        logger.printError('Failed to write to the gradle.properties during migration: $e');
      }
      return;
    }

    String contents;

    try {
      contents = await _gradlePropertiesFile.readAsString();
    } on FileSystemException catch (e) {
      logger.printError('Failed to read gradle.properties during migration: $e');
      return;
    }

    // Skip migration if the newDsl flag already exists.
    if (_hasNewDslEntry(contents)) {
      logger.printTrace(
        'The developer has already configured the new DSL flag, skipping migration.',
      );
      return;
    }

    if (isReadyForNewDsl(_project, contents)) {
      logger.printTrace(
        'Built-in Kotlin is enabled and scanned Gradle build files do not '
        'block the new DSL, skipping the new DSL opt-out.',
      );
      return;
    }

    processFileLines(_gradlePropertiesFile);
  }

  @override
  String migrateFileContents(String fileContents) {
    logger.printTrace('Migrating to disable new DSL by default.');

    final bool hasNewDsl = _hasNewDslEntry(fileContents);

    if (hasNewDsl) {
      return fileContents;
    }

    _addedOptOut = true;
    final propertyToAppend = StringBuffer();
    propertyToAppend.writeln(_newDslFlagText);

    final prefix = fileContents.isEmpty || fileContents.endsWith('\n') ? '' : '\n';

    return '$fileContents$prefix$propertyToAppend';
  }
}
