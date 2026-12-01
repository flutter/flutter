// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../../base/file_system.dart';
import '../../base/project_migrator.dart';
import '../../project.dart';

/// Marker comment that the app and module templates of earlier Flutter
/// versions wrote above `android.builtInKotlin=false`.
const String kBuiltInKotlinTemplateMarker =
    '# This builtInKotlin flag was added by the Flutter template';

/// Marker comment written above `android.builtInKotlin=false` by
/// [DisableBuiltInKotlinMigration].
const String kBuiltInKotlinMigratorMarker =
    '# This builtInKotlin flag was added automatically by Flutter migrator';

const String _builtInKotlinFlagText = '$kBuiltInKotlinMigratorMarker\nandroid.builtInKotlin=false';

// Gradle Properties are case sensitive so the AGP config must be this exact flag
final RegExp _builtInKotlinRegex = RegExp(
  r'^\s*android\.builtInKotlin(?=[ \t=:])',
  multiLine: true,
);

/// Adds `android.builtInKotlin=false` to projects whose app applies the
/// `kotlin-android` plugin and that do not configure `android.builtInKotlin`.
///
/// The `kotlin-android` plugin fails to apply when built-in Kotlin is enabled,
/// which the Android Gradle Plugin does when `android.builtInKotlin` is not
/// set. Projects without the plugin are left on built-in Kotlin.
/// For more details see: http://flutter.dev/go/android-built-in-kotlin-support
class DisableBuiltInKotlinMigration extends ProjectMigrator {
  DisableBuiltInKotlinMigration(AndroidProject project, super.logger)
    : _project = project,
      _gradlePropertiesFile = project.hostAppGradleRoot.childFile('gradle.properties');

  final AndroidProject _project;
  final File _gradlePropertiesFile;

  @override
  Future<void> migrate() async {
    if (!_project.appliesKotlinAndroidPlugin) {
      logger.printTrace(
        'The app does not apply the kotlin-android plugin, skipping the Built-in Kotlin opt-out.',
      );
      return;
    }

    if (!_gradlePropertiesFile.existsSync()) {
      logger.printTrace(
        'The gradle.properties file was not found. Creating it with a disabled Built-in Kotlin flag.',
      );
      try {
        await _gradlePropertiesFile.writeAsString('$_builtInKotlinFlagText\n');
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

    // Skip migration if the Built-in Kotlin flag already exists
    if (contents.contains(_builtInKotlinRegex)) {
      logger.printTrace(
        'The developer has already configured the Built-In Kotlin flag, skipping migration.',
      );
      return;
    }

    processFileLines(_gradlePropertiesFile);
  }

  @override
  String migrateFileContents(String fileContents) {
    logger.printTrace('Migrating to disable Built-in Kotlin by default.');

    final bool hasBuiltInKotlin = fileContents.contains(_builtInKotlinRegex);

    if (hasBuiltInKotlin) {
      return fileContents;
    }

    final propertyToAppend = StringBuffer();
    propertyToAppend.writeln(_builtInKotlinFlagText);

    final prefix = fileContents.isEmpty || fileContents.endsWith('\n') ? '' : '\n';

    return '$fileContents$prefix$propertyToAppend';
  }
}
