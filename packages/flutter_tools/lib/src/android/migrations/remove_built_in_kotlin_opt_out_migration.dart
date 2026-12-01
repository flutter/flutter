// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../../base/file_system.dart';
import '../../base/project_migrator.dart';
import '../../project.dart';
import '../gradle_errors.dart';
import 'disable_built_in_kotlin_migration.dart';
import 'flutter_marked_opt_out.dart';

final _builtInKotlinOptOut = FlutterMarkedOptOut(
  property: 'android.builtInKotlin',
  markers: <String>{kBuiltInKotlinTemplateMarker, kBuiltInKotlinMigratorMarker},
);

/// Removes the `android.builtInKotlin=false` opt-out that Flutter wrote to
/// `gradle.properties`, when the app does not apply the `kotlin-android`
/// plugin and [AndroidProject.newDslBlockingBuildFiles] is empty.
///
/// Only a [kBuiltInKotlinTemplateMarker] or [kBuiltInKotlinMigratorMarker] line
/// immediately followed by an `android.builtInKotlin=false` line is removed. An
/// opt-out without a marker, or with another value, belongs to the developer
/// and stays.
///
/// Runs before `RemoveNewDslOptOutMigration`, which can then remove the
/// `android.newDsl=false` opt-out in the same build.
class RemoveBuiltInKotlinOptOutMigration extends ProjectMigrator {
  RemoveBuiltInKotlinOptOutMigration(AndroidProject project, super.logger)
    : _project = project,
      _gradlePropertiesFile = project.hostAppGradleRoot.childFile('gradle.properties');

  final AndroidProject _project;
  final File _gradlePropertiesFile;

  @override
  Future<void> migrate() async {
    if (!_gradlePropertiesFile.existsSync()) {
      return;
    }
    final String contents;
    try {
      contents = await _gradlePropertiesFile.readAsString();
    } on FileSystemException catch (e) {
      logger.printError('Failed to read gradle.properties during migration: $e');
      return;
    }
    if (!_builtInKotlinOptOut.isIn(contents)) {
      return;
    }
    // Apps that apply kotlin-android fail to build with built-in Kotlin, so
    // their opt-out stays until the developer removes the plugin.
    if (_project.appliesKotlinAndroidPlugin) {
      return;
    }
    // A plugin build file that applies kotlin-android also blocks the new DSL.
    // Keep the opt-out while any build file blocks the new DSL, or while the
    // plugins are unknown.
    final List<String>? blocking = _project.newDslBlockingBuildFiles;
    if (blocking == null || blocking.isNotEmpty) {
      final reason = blocking == null
          ? 'the plugin build files are unknown'
          : 'the following build files block the new DSL: ${blocking.join(', ')}';
      logger.printTrace('Keeping the android.builtInKotlin=false opt-out because $reason.');
      return;
    }
    processFileLines(_gradlePropertiesFile);
  }

  @override
  String migrateFileContents(String fileContents) {
    final String migrated = _builtInKotlinOptOut.removeFrom(fileContents);
    if (migrated == fileContents) {
      return fileContents;
    }
    logger.printWarning(
      'Removed the android.builtInKotlin=false opt-out that Flutter added to '
      '${_gradlePropertiesFile.path}, because neither the app nor its plugins '
      'apply the kotlin-android plugin. The Android Gradle Plugin builds this '
      'project with built-in Kotlin. To keep the opt-out, add '
      'android.builtInKotlin=false without the Flutter comment above it, and '
      'add android.newDsl=false the same way if Flutter also removed that opt-out. '
      'For details, see $kMigrateToBuiltInKotlinDocsUrl',
    );
    return migrated;
  }
}
