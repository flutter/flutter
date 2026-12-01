// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/gradle.dart';
import 'package:flutter_tools/src/android/gradle_errors.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/migrations/android_studio_java_gradle_conflict_migration.dart';
import 'package:flutter_tools/src/android/migrations/disable_built_in_kotlin_migration.dart';
import 'package:flutter_tools/src/android/migrations/disable_new_dsl_migration.dart';
import 'package:flutter_tools/src/android/migrations/min_sdk_version_migration.dart';
import 'package:flutter_tools/src/android/migrations/multidex_removal_migration.dart';
import 'package:flutter_tools/src/android/migrations/remove_built_in_kotlin_opt_out_migration.dart';
import 'package:flutter_tools/src/android/migrations/remove_new_dsl_opt_out_migration.dart';
import 'package:flutter_tools/src/android/migrations/top_level_gradle_build_file_migration.dart';
import 'package:flutter_tools/src/base/file_system.dart' show LocalFileSystem;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/project_migrator.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';

const otherGradleVersionWrapper = r'''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-6.6-all.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
''';

const gradleWrapperToMigrate = r'''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-6.7-all.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
''';

const gradleWrapperToMigrateTo = r'''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-7.6.1-all.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
''';

String sampleModuleGradleBuildFile(String minSdkVersionString) {
  return r'''
plugins {
    id "com.android.application"
    id "kotlin-android"
    id "dev.flutter.flutter-gradle-plugin"
}

def localProperties = new Properties()
def localPropertiesFile = rootProject.file('local.properties')
if (localPropertiesFile.exists()) {
    localPropertiesFile.withReader('UTF-8') { reader ->
        localProperties.load(reader)
    }
}

def flutterVersionCode = localProperties.getProperty('flutter.versionCode')
if (flutterVersionCode == null) {
    flutterVersionCode = '1'
}

def flutterVersionName = localProperties.getProperty('flutter.versionName')
if (flutterVersionName == null) {
    flutterVersionName = '1.0'
}

android {
    namespace "com.example.asset_sample"
    compileSdk flutter.compileSdkVersion
    ndkVersion flutter.ndkVersion

    compileOptions {
        sourceCompatibility JavaVersion.VERSION_1_8
        targetCompatibility JavaVersion.VERSION_1_8
    }

    kotlinOptions {
        jvmTarget = '1.8'
    }

    sourceSets {
        main.java.srcDirs += 'src/main/kotlin'
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId "com.example.asset_sample"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        ''' +
      minSdkVersionString +
      r'''

        targetSdkVersion flutter.targetSdkVersion
        versionCode flutterVersionCode.toInteger()
        versionName flutterVersionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig signingConfigs.debug
        }
    }
}

flutter {
    source '../..'
}

dependencies {}
''';
}

String sampleKotlinDslModuleGradleBuildFile(String minSdkVersionString) {
  return r'''
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.telasdka"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.asset_sample"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        $minSdkVersionString
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
''';
}

final androidStudioDolphin = Version(2021, 3, 1);

const _javaVersion17 = Version.withText(17, 0, 2, 'openjdk 17.0.2');
const _javaVersion16 = Version.withText(16, 0, 2, 'openjdk 16.0.2');

void main() {
  group('Android migration', () {
    group('migrate the Gradle "clean" task to lazy declaration', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late File topLevelGradleBuildFile;

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        bufferLogger = BufferLogger.test();
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android')..createSync(),
        );
        topLevelGradleBuildFile = project.hostAppGradleRoot.childFile('build.gradle');
      });

      test('skipped if files are missing', () async {
        final androidProjectMigration = TopLevelGradleBuildFileMigration(project, bufferLogger);
        await androidProjectMigration.migrate();
        expect(topLevelGradleBuildFile.existsSync(), isFalse);
        expect(
          bufferLogger.traceText,
          contains('Top-level Gradle build file not found, skipping migration of task "clean".'),
        );
      });

      test('skipped if nothing to upgrade', () async {
        topLevelGradleBuildFile.writeAsStringSync('''
tasks.register("clean", Delete) {
  delete rootProject.buildDir
}
        ''');

        final androidProjectMigration = TopLevelGradleBuildFileMigration(project, bufferLogger);
        final DateTime previousLastModified = topLevelGradleBuildFile.lastModifiedSync();
        await androidProjectMigration.migrate();

        expect(topLevelGradleBuildFile.lastModifiedSync(), previousLastModified);
      });

      test('top-level build.gradle is migrated', () async {
        topLevelGradleBuildFile.writeAsStringSync('''
task clean(type: Delete) {
    delete rootProject.buildDir
}
''');

        final androidProjectMigration = TopLevelGradleBuildFileMigration(project, bufferLogger);
        await androidProjectMigration.migrate();

        expect(
          bufferLogger.traceText,
          contains('Migrating "clean" Gradle task to lazy declaration style.'),
        );
        expect(
          topLevelGradleBuildFile.readAsStringSync(),
          equals('''
tasks.register("clean", Delete) {
    delete rootProject.layout.buildDirectory
}
'''),
        );
      });
    });
    group('Migrators to support AGP 9', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late File topLevelGradlePropertiesFile;
      late MemoryFileSystem errorThrowingFileSystemForRead;
      late MemoryFileSystem errorThrowingFileSystemForWrite;
      late MemoryFileSystem errorThrowingFileSystemForProcessFile;

      MemoryFileSystem createErrorThrowingFileSystem({
        required FileSystemOp failingOperation,
        int failOnAttempt = 1,
        String targetFileName = 'gradle.properties',
        String? customErrorMessage,
      }) {
        var attemptCount = 0;
        final opName = failingOperation == FileSystemOp.read ? 'read' : 'write';
        final String errorMessage = customErrorMessage ?? 'Mock $opName error';

        return MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (operation == failingOperation && context.contains(targetFileName)) {
              attemptCount++;

              if (attemptCount >= failOnAttempt) {
                throw FileSystemException(errorMessage);
              }
            }
          },
        );
      }

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        bufferLogger = BufferLogger.test();
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android')..createSync(),
        );
        topLevelGradlePropertiesFile = project.hostAppGradleRoot.childFile('gradle.properties');
        errorThrowingFileSystemForRead = createErrorThrowingFileSystem(
          failingOperation: FileSystemOp.read,
        );
        errorThrowingFileSystemForWrite = createErrorThrowingFileSystem(
          failingOperation: FileSystemOp.write,
        );
        errorThrowingFileSystemForProcessFile = createErrorThrowingFileSystem(
          failingOperation: FileSystemOp.write,
          failOnAttempt: 2,
          customErrorMessage: 'Mock write error during processing',
        );
      });

      group('Migrate to opt-out of Built-in Kotlin', () {
        setUp(() {
          // The Built-in Kotlin opt-out is only added for apps that apply
          // kotlin-android.
          project.kotlinAndroidPlugin = true;
        });

        test('skip if Built-in Kotlin flag exists', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.builtInKotlin=false
''');
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.builtInKotlin=false'),
            isTrue,
          );
          final androidProjectMigration = DisableBuiltInKotlinMigration(project, bufferLogger);

          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains(
              'The developer has already configured the Built-In Kotlin flag, skipping migration.',
            ),
          );
        });

        test('skip if Built-in Kotlin flag uses a nonstandard separator and exists', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.builtInKotlin    false
''');
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains(
              'android.builtInKotlin    false',
            ),
            isTrue,
          );
          final androidProjectMigration = DisableBuiltInKotlinMigration(project, bufferLogger);

          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains(
              'The developer has already configured the Built-In Kotlin flag, skipping migration.',
            ),
          );
        });

        test('skip if a bare Built-in Kotlin key exists', () async {
          // java.util.Properties reads a bare key as an empty value.
          const contents = 'android.builtInKotlin\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await DisableBuiltInKotlinMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(
            bufferLogger.traceText,
            contains(
              'The developer has already configured the Built-In Kotlin flag, skipping migration.',
            ),
          );
        });

        test('create gradle.properties file and add the Built-in Kotlin flag if gradle.properties file is missing', () async {
          final androidProjectMigration = DisableBuiltInKotlinMigration(project, bufferLogger);
          expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains(
              'The gradle.properties file was not found. Creating it with a disabled Built-in Kotlin flag.',
            ),
          );
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.builtInKotlin=false'),
            isTrue,
          );
        });

        test('logs an error if the gradle.properties file cannot be written to', () async {
          final projectWithUnwritablePropertiesFile = FakeAndroidProject(
            root: errorThrowingFileSystemForWrite.currentDirectory.childDirectory('android')
              ..createSync(),
          )..kotlinAndroidPlugin = true;

          final File unwritablePropertiesFile = projectWithUnwritablePropertiesFile
              .hostAppGradleRoot
              .childFile('gradle.properties');

          expect(unwritablePropertiesFile.existsSync(), isFalse);

          final androidProjectMigration = DisableBuiltInKotlinMigration(
            projectWithUnwritablePropertiesFile,
            bufferLogger,
          );

          await androidProjectMigration.migrate();

          expect(
            bufferLogger.traceText,
            contains(
              'The gradle.properties file was not found. Creating it with a disabled Built-in Kotlin flag.',
            ),
          );

          expect(
            bufferLogger.errorText,
            contains('Failed to write to the gradle.properties during migration'),
          );
        });

        test('logs an error and aborts if the gradle.properties file cannot be read', () async {
          final projectWithUnreadablePropertiesFile = FakeAndroidProject(
            root: errorThrowingFileSystemForRead.currentDirectory.childDirectory('android')
              ..createSync(),
          )..kotlinAndroidPlugin = true;

          final File unreadablePropertiesFile =
              projectWithUnreadablePropertiesFile.hostAppGradleRoot.childFile('gradle.properties')
                ..createSync(recursive: true);

          final androidProjectMigration = DisableBuiltInKotlinMigration(
            projectWithUnreadablePropertiesFile,
            bufferLogger,
          );

          expect(unreadablePropertiesFile.existsSync(), isTrue);
          await androidProjectMigration.migrate();
          expect(
            bufferLogger.errorText,
            contains('Failed to read gradle.properties during migration'),
          );
        });

        test('add Built-in Kotlin flag if it does not exist in gradle.properties file', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
''');
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.builtInKotlin=false'),
            isFalse,
          );
          final androidProjectMigration = DisableBuiltInKotlinMigration(project, bufferLogger);

          await androidProjectMigration.migrate();

          expect(
            bufferLogger.traceText,
            contains('Migrating to disable Built-in Kotlin by default.'),
          );

          final String fileContents = topLevelGradlePropertiesFile.readAsStringSync();
          expect(fileContents.contains(kBuiltInKotlinMigratorMarker), isTrue);
          expect(fileContents.contains('android.builtInKotlin=false'), isTrue);
        });

        test('logs an error if processFileLines fails to write the migrated file', () async {
          final projectWithProcessError = FakeAndroidProject(
            root: errorThrowingFileSystemForProcessFile.currentDirectory.childDirectory('android')
              ..createSync(),
          )..kotlinAndroidPlugin = true;

          final File topLevelGradlePropertiesFile = projectWithProcessError.hostAppGradleRoot
              .childFile('gradle.properties');

          topLevelGradlePropertiesFile.writeAsStringSync('');

          final androidProjectMigration = DisableBuiltInKotlinMigration(
            projectWithProcessError,
            bufferLogger,
          );

          await androidProjectMigration.migrate();

          expect(
            bufferLogger.traceText,
            contains('Migrating to disable Built-in Kotlin by default.'),
          );

          expect(
            bufferLogger.errorText,
            contains('Failed to process/migrate gradle.properties during migration:'),
          );
        });

        test(
          'does not create gradle.properties when the app does not apply kotlin-android',
          () async {
            project.kotlinAndroidPlugin = false;

            await DisableBuiltInKotlinMigration(project, bufferLogger).migrate();

            expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
            expect(
              bufferLogger.traceText,
              contains('The app does not apply the kotlin-android plugin'),
            );
          },
        );

        test('does not add the flag when the app does not apply kotlin-android', () async {
          project.kotlinAndroidPlugin = false;
          const contents = 'android.useAndroidX=true\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await DisableBuiltInKotlinMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
        });
      });

      group('Migrate to opt-out of new DSL', () {
        setUp(() {
          // The new DSL opt-out is only added when a build file blocks the new
          // DSL, such as an app build file that applies kotlin-android.
          project.newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];
        });

        test('skip if new DSL flag exists', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.newDsl=false
''');
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.newDsl=false'),
            isTrue,
          );
          final androidProjectMigration = DisableNewDslMigration(project, bufferLogger);

          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains('The developer has already configured the new DSL flag, skipping migration.'),
          );
        });

        test('skip if new DSL flag uses a nonstandard separator and exists', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.newDsl  :  false
''');
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.newDsl  :  false'),
            isTrue,
          );
          final androidProjectMigration = DisableNewDslMigration(project, bufferLogger);

          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains('The developer has already configured the new DSL flag, skipping migration.'),
          );
        });

        test('create gradle.properties file and add the new DSL flag if gradle.properties file is missing', () async {
          final androidProjectMigration = DisableNewDslMigration(project, bufferLogger);
          expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
          await androidProjectMigration.migrate();
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            bufferLogger.traceText,
            contains(
              'The gradle.properties file was not found. Creating it with a disabled new DSL flag.',
            ),
          );
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.newDsl=false'),
            isTrue,
          );
        });

        test('logs an error if the gradle.properties file cannot be written to', () async {
          final projectWithUnwritablePropertiesFile = FakeAndroidProject(
            root: errorThrowingFileSystemForWrite.currentDirectory.childDirectory('android')
              ..createSync(),
          )..newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];

          final File unwritablePropertiesFile = projectWithUnwritablePropertiesFile
              .hostAppGradleRoot
              .childFile('gradle.properties');

          expect(unwritablePropertiesFile.existsSync(), isFalse);

          final androidProjectMigration = DisableNewDslMigration(
            projectWithUnwritablePropertiesFile,
            bufferLogger,
          );

          await androidProjectMigration.migrate();

          expect(
            bufferLogger.traceText,
            contains(
              'The gradle.properties file was not found. Creating it with a disabled new DSL flag.',
            ),
          );

          expect(
            bufferLogger.errorText,
            contains('Failed to write to the gradle.properties during migration'),
          );
        });

        test('logs an error and aborts if the gradle.properties file cannot be read', () async {
          final projectWithUnreadablePropertiesFile = FakeAndroidProject(
            root: errorThrowingFileSystemForRead.currentDirectory.childDirectory('android')
              ..createSync(),
          )..newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];

          final File unreadablePropertiesFile =
              projectWithUnreadablePropertiesFile.hostAppGradleRoot.childFile('gradle.properties')
                ..createSync(recursive: true);

          final androidProjectMigration = DisableNewDslMigration(
            projectWithUnreadablePropertiesFile,
            bufferLogger,
          );

          expect(unreadablePropertiesFile.existsSync(), isTrue);
          await androidProjectMigration.migrate();
          expect(
            bufferLogger.errorText,
            contains('Failed to read gradle.properties during migration:'),
          );
        });

        test('add new DSL flag if it does not exist in gradle.properties file', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
''');
          expect(topLevelGradlePropertiesFile.existsSync(), isTrue);
          expect(
            topLevelGradlePropertiesFile.readAsStringSync().contains('android.newDsl=false'),
            isFalse,
          );
          final androidProjectMigration = DisableNewDslMigration(project, bufferLogger);

          await androidProjectMigration.migrate();

          expect(bufferLogger.traceText, contains('Migrating to disable new DSL by default.'));

          final String fileContents = topLevelGradlePropertiesFile.readAsStringSync();
          expect(
            fileContents.contains('# This newDsl flag was added automatically by Flutter migrator'),
            isTrue,
          );
          expect(fileContents.contains('android.newDsl=false'), isTrue);
        });

        test('logs an error if processFileLines fails to write the migrated file', () async {
          final projectWithProcessError = FakeAndroidProject(
            root: errorThrowingFileSystemForProcessFile.currentDirectory.childDirectory('android')
              ..createSync(),
          )..newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];

          final File topLevelGradlePropertiesFile = projectWithProcessError.hostAppGradleRoot
              .childFile('gradle.properties');

          topLevelGradlePropertiesFile.writeAsStringSync('');

          final androidProjectMigration = DisableNewDslMigration(
            projectWithProcessError,
            bufferLogger,
          );

          await androidProjectMigration.migrate();

          expect(bufferLogger.traceText, contains('Migrating to disable new DSL by default.'));

          expect(
            bufferLogger.errorText,
            contains('Failed to process/migrate gradle.properties during migration:'),
          );
        });

        test('does not create gradle.properties when no build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>[];

          await DisableNewDslMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
        });

        test('does not add the flag when builtInKotlin is not set and no build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>[];
          const contents = 'android.useAndroidX=true\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await DisableNewDslMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
        });
      });

      group('built-in Kotlin opt-out removal', () {
        const builtInKotlinTemplatePair =
            '$kBuiltInKotlinTemplateMarker\nandroid.builtInKotlin=false';
        const builtInKotlinMigratorPair =
            '$kBuiltInKotlinMigratorMarker\nandroid.builtInKotlin=false';
        const newDslTemplatePair = '$kNewDslTemplateMarker\nandroid.newDsl=false';
        const newDslMigratorPair = '$kNewDslMigratorMarker\nandroid.newDsl=false';

        Future<void> runMigrators() async {
          await ProjectMigration(builtInKotlinAndNewDslMigrators(project, bufferLogger)).run();
        }

        test('removes both template-written opt-outs in one run', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.useAndroidX=true
$newDslTemplatePair
$builtInKotlinTemplatePair
''');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.useAndroidX=true\n');
          expect(
            bufferLogger.warningText,
            contains('Removed the android.builtInKotlin=false opt-out'),
          );
          expect(bufferLogger.warningText, contains('without the Flutter comment'));
          expect(bufferLogger.warningText, contains(kMigrateToBuiltInKotlinDocsUrl));
          expect(bufferLogger.warningText, contains('Removed the android.newDsl=false opt-out'));
        });

        test('removes both migrator-written opt-outs in one run', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.enableJetifier=true
$builtInKotlinMigratorPair
$newDslMigratorPair
''');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.enableJetifier=true\n');
        });

        test('keeps both opt-outs when the app applies kotlin-android', () async {
          project.kotlinAndroidPlugin = true;
          const contents = '$newDslTemplatePair\n$builtInKotlinTemplatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
        });

        test('keeps both opt-outs when a plugin build file blocks the new DSL', () async {
          // For example, a plugin that applies kotlin-android.
          project.newDslBlockingBuildFiles = <String>['/pub/plug/android/build.gradle'];
          const contents = '$newDslTemplatePair\n$builtInKotlinTemplatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(bufferLogger.traceText, contains('/pub/plug/android/build.gradle'));
        });

        test('keeps both opt-outs when the plugin build files are unknown', () async {
          project.newDslBlockingBuildFiles = null;
          const contents = '$newDslTemplatePair\n$builtInKotlinTemplatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
        });

        test('does not scan build files when there is no Flutter-marked opt-out', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('android.builtInKotlin=false\n');

          await RemoveBuiltInKotlinOptOutMigration(project, bufferLogger).migrate();

          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('keeps an opt-out without a Flutter marker', () async {
          const contents = 'android.builtInKotlin=false\nandroid.newDsl=false\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
        });

        test('keeps a marker followed by an edited value', () async {
          const contents =
              '''
$kBuiltInKotlinTemplateMarker
android.builtInKotlin=true
''';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await RemoveBuiltInKotlinOptOutMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
        });

        test('reads the value with any separator', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
$kBuiltInKotlinTemplateMarker
android.builtInKotlin : false
''');

          await RemoveBuiltInKotlinOptOutMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), '');
        });

        test('removes the opt-out from a CRLF file', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.useAndroidX=true\r\n'
            '$kBuiltInKotlinTemplateMarker\r\n'
            'android.builtInKotlin=false\r\n',
          );

          await RemoveBuiltInKotlinOptOutMigration(project, bufferLogger).migrate();

          // ProjectMigrator.processFileLines reads lines with
          // File.readAsLinesSync, preserving `\r` in MemoryFileSystem.
          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.useAndroidX=true\r\n');
        });

        test('does nothing when gradle.properties is missing', () async {
          await RemoveBuiltInKotlinOptOutMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
          expect(bufferLogger.errorText, isEmpty);
        });

        test('is idempotent', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.useAndroidX=true\n$builtInKotlinTemplatePair\n',
          );

          await runMigrators();
          final String once = topLevelGradlePropertiesFile.readAsStringSync();
          final String warningsAfterOnce = bufferLogger.warningText;
          await runMigrators();

          expect(once, 'android.useAndroidX=true\n');
          expect(topLevelGradlePropertiesFile.readAsStringSync(), once);
          expect(bufferLogger.warningText, warningsAfterOnce);
        });
      });

      group('new DSL opt-out with built-in Kotlin', () {
        const templatePair = '$kNewDslTemplateMarker\nandroid.newDsl=false';
        const migratorPair = '$kNewDslMigratorMarker\nandroid.newDsl=false';
        const builtInKotlinTemplatePair =
            '''
$kBuiltInKotlinTemplateMarker
android.builtInKotlin=false''';

        Future<void> runMigrators() async {
          final disableNewDslMigration = DisableNewDslMigration(project, bufferLogger);
          await disableNewDslMigration.migrate();
          await RemoveNewDslOptOutMigration(
            project,
            bufferLogger,
            disableNewDslMigration: disableNewDslMigration,
          ).migrate();
        }

        test('AndroidGradleBuilder runs the opt-out migrators in their load-bearing order', () {
          expect(
            builtInKotlinAndNewDslMigrators(
              project,
              bufferLogger,
            ).map((ProjectMigrator migrator) => migrator.runtimeType),
            <Type>[
              DisableBuiltInKotlinMigration,
              RemoveBuiltInKotlinOptOutMigration,
              DisableNewDslMigration,
              RemoveNewDslOptOutMigration,
            ],
          );
        });

        test('DisableNewDslMigration standalone does not add the opt-out when built-in Kotlin is enabled', () async {
          const contents = 'android.useAndroidX=true\nandroid.builtInKotlin=true\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          final disableMigration = DisableNewDslMigration(project, bufferLogger);
          await disableMigration.migrate();

          expect(disableMigration.addedOptOut, isFalse);
          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('does not add the opt-out when built-in Kotlin is enabled', () async {
          const contents = 'android.useAndroidX=true\nandroid.builtInKotlin=true\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test(
          'adds the opt-out when built-in Kotlin is enabled and the plugin list is unknown',
          () async {
            project.newDslBlockingBuildFiles = null;
            topLevelGradlePropertiesFile.writeAsStringSync('android.builtInKotlin=true\n');

            await runMigrators();

            expect(
              topLevelGradlePropertiesFile.readAsStringSync(),
              'android.builtInKotlin=true\n$migratorPair\n',
            );
          },
        );

        test('adds the opt-out when built-in Kotlin is disabled', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('$builtInKotlinTemplatePair\n');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), '''
$builtInKotlinTemplatePair
$migratorPair
''');
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('adds the opt-out when built-in Kotlin is enabled and the app build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];
          topLevelGradlePropertiesFile.writeAsStringSync('android.builtInKotlin=true\n');

          await runMigrators();

          expect(
            topLevelGradlePropertiesFile.readAsStringSync(),
            'android.builtInKotlin=true\n$migratorPair\n',
          );
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('removes the template-written opt-out', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.useAndroidX=true
$templatePair
android.builtInKotlin=true
''');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), '''
android.useAndroidX=true
android.builtInKotlin=true
''');
          expect(bufferLogger.warningText, contains('Removed the android.newDsl=false opt-out'));
          expect(bufferLogger.warningText, contains('without the comment'));
          expect(bufferLogger.warningText, contains(kNewDslTemplateMarker));
          expect(bufferLogger.warningText, contains(kNewDslMigratorMarker));
          expect(bufferLogger.warningText, contains(kOptOutOfNewDslDocsUrl));
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('keeps the opt-out when a build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>['/plugin/android/build.gradle'];
          const contents = 'android.builtInKotlin=true\n$templatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(bufferLogger.traceText, contains('/plugin/android/build.gradle'));
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('keeps the opt-out when the plugin list is unknown', () async {
          project.newDslBlockingBuildFiles = null;
          const contents = 'android.builtInKotlin=true\n$templatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('adds the opt-out when a build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>['/plugin/android/build.gradle'];
          topLevelGradlePropertiesFile.writeAsStringSync('android.builtInKotlin=true\n');

          await runMigrators();

          expect(
            topLevelGradlePropertiesFile.readAsStringSync(),
            'android.builtInKotlin=true\n$migratorPair\n',
          );
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test(
          'templates leave built-in Kotlin and the new DSL at the Android Gradle Plugin defaults',
          () {
            final localFileSystem = LocalFileSystem.test(signals: FakeSignals());
            final Directory templates = localFileSystem.directory(
              localFileSystem.path.join(getFlutterRoot(), 'packages', 'flutter_tools', 'templates'),
            );
            for (final path in <String>[
              'app/android.tmpl/gradle.properties.tmpl',
              'module/android/gradle/gradle.properties.tmpl',
            ]) {
              final String contents = templates.childFile(path).readAsStringSync();
              expect(contents, isNot(contains('android.newDsl')), reason: path);
              expect(contents, isNot(contains('android.builtInKotlin')), reason: path);
            }
          },
        );

        test('removes the migrator-written opt-out', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
android.builtInKotlin=true
$migratorPair
''');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin=true\n');
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('RemoveNewDslOptOutMigration standalone removes marker pair', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin=true\n$templatePair\n',
          );

          await RemoveNewDslOptOutMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin=true\n');
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('keeps the builtInKotlin marker next to the removed pair', () async {
          topLevelGradlePropertiesFile.writeAsStringSync('''
$templatePair
$kBuiltInKotlinTemplateMarker
android.builtInKotlin=true
''');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), '''
$kBuiltInKotlinTemplateMarker
android.builtInKotlin=true
''');
        });

        test('keeps both opt-outs when built-in Kotlin is disabled', () async {
          const contents = '$templatePair\n$builtInKotlinTemplatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('the last builtInKotlin entry decides', () async {
          const contents =
              'android.builtInKotlin=true\n$templatePair\nandroid.builtInKotlin=false\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('bare android.builtInKotlin without separator overrides earlier true entry', () async {
          const contents = 'android.builtInKotlin=true\n$templatePair\nandroid.builtInKotlin\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test(
          'bare android.newDsl without separator is recognized as developer-configured',
          () async {
            const contents = 'android.builtInKotlin=false\nandroid.newDsl\n';
            topLevelGradlePropertiesFile.writeAsStringSync(contents);

            await runMigrators();

            expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
            expect(bufferLogger.warningText, isEmpty);
            expect(project.newDslBlockingBuildFilesCalls, 0);
          },
        );

        test('reads builtInKotlin with any separator and case', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin : TRUE\n$templatePair\n',
          );

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin : TRUE\n');
        });

        test('a builtInKotlin value with trailing whitespace is not true', () async {
          // java.util.Properties keeps trailing spaces, and Kotlin
          // String.toBoolean() reads `true ` as false.
          const contents = 'android.builtInKotlin=true \n$templatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('removes re-added template and migrator pairs and keeps a bare opt-out', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin=true\n$templatePair\n',
          );
          await runMigrators();
          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin=true\n');

          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin=true\n$migratorPair\n',
          );
          await runMigrators();
          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin=true\n');

          const bare = 'android.builtInKotlin=true\nandroid.newDsl=false\n';
          topLevelGradlePropertiesFile.writeAsStringSync(bare);
          project.newDslBlockingBuildFilesCalls = 0;
          await runMigrators();
          expect(topLevelGradlePropertiesFile.readAsStringSync(), bare);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('keeps the opt-out when the app build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];
          const contents = 'android.builtInKotlin=true\n$templatePair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(bufferLogger.warningText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('keeps an opt-out without a Flutter marker without scanning build files', () async {
          const contents = 'android.builtInKotlin=true\nandroid.newDsl=false\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('keeps a marker followed by an edited value without scanning build files', () async {
          const contents = '''
android.builtInKotlin=true
# This newDsl flag was added by the Flutter template
android.newDsl=true
''';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('removes the opt-out from a CRLF file', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin=true\r\n'
            '# This newDsl flag was added by the Flutter template\r\n'
            'android.newDsl=false\r\n',
          );

          await runMigrators();

          // ProjectMigrator.processFileLines reads lines with
          // File.readAsLinesSync, preserving `\r` in MemoryFileSystem.
          expect(topLevelGradlePropertiesFile.readAsStringSync(), 'android.builtInKotlin=true\r\n');
        });

        test('removes the migrator-written pair when builtInKotlin is not set', () async {
          // Without a builtInKotlin entry the Android Gradle Plugin enables
          // built-in Kotlin.
          topLevelGradlePropertiesFile.writeAsStringSync('$migratorPair\n');

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), '');
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('keeps the migrator-written pair when builtInKotlin is not set and a build file blocks the new DSL', () async {
          project.newDslBlockingBuildFiles = <String>['/android/app/build.gradle'];
          const contents = '$migratorPair\n';
          topLevelGradlePropertiesFile.writeAsStringSync(contents);

          await runMigrators();

          expect(topLevelGradlePropertiesFile.readAsStringSync(), contents);
          expect(project.newDslBlockingBuildFilesCalls, 1);
        });

        test('does nothing when gradle.properties is missing', () async {
          await RemoveNewDslOptOutMigration(project, bufferLogger).migrate();

          expect(topLevelGradlePropertiesFile.existsSync(), isFalse);
          expect(bufferLogger.errorText, isEmpty);
          expect(project.newDslBlockingBuildFilesCalls, 0);
        });

        test('is idempotent', () async {
          topLevelGradlePropertiesFile.writeAsStringSync(
            'android.builtInKotlin=true\n$templatePair\n$migratorPair\n',
          );

          await runMigrators();
          final String once = topLevelGradlePropertiesFile.readAsStringSync();
          final String warningsAfterOnce = bufferLogger.warningText;
          expect(project.newDslBlockingBuildFilesCalls, 1);

          await runMigrators();

          expect(once, 'android.builtInKotlin=true\n');
          expect(topLevelGradlePropertiesFile.readAsStringSync(), once);
          expect(bufferLogger.warningText, warningsAfterOnce);
          expect(project.newDslBlockingBuildFilesCalls, 2);
        });

        test('logs an error if gradle.properties cannot be read', () async {
          final unreadableProject = FakeAndroidProject(
            root: errorThrowingFileSystemForRead.currentDirectory.childDirectory('android')
              ..createSync(),
          );
          unreadableProject.hostAppGradleRoot
              .childFile('gradle.properties')
              .createSync(recursive: true);

          await RemoveNewDslOptOutMigration(unreadableProject, bufferLogger).migrate();

          expect(
            bufferLogger.errorText,
            contains('Failed to read gradle.properties during migration:'),
          );
        });
      });
    });

    group('migrate the gradle version to one that does not conflict with the '
        'Android Studio-provided java version', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late File gradleWrapperPropertiesFile;

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        bufferLogger = BufferLogger.test();
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android')..createSync(),
        );
        project.hostAppGradleRoot
            .childDirectory(gradleDirectoryName)
            .childDirectory(gradleWrapperDirectoryName)
            .createSync(recursive: true);
        gradleWrapperPropertiesFile = project.hostAppGradleRoot
            .childDirectory(gradleDirectoryName)
            .childDirectory(gradleWrapperDirectoryName)
            .childFile(gradleWrapperPropertiesFilename);
      });

      test('skipped if files are missing', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioDolphin),
        );
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.existsSync(), isFalse);
        expect(bufferLogger.traceText, contains(gradleWrapperNotFound));
      });

      test('skipped if android studio is null', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(bufferLogger.traceText, contains(androidStudioNotFound));
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate);
      });

      test('skipped if android studio version is null', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: null),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(bufferLogger.traceText, contains(androidStudioNotFound));
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate);
      });

      test('skipped if error is encountered in migrate()', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeErroringJava(),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioFlamingo),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(bufferLogger.traceText, contains(errorWhileMigrating));
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate);
      });

      test('skipped if android studio version is less than flamingo', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioDolphin),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate);
        expect(bufferLogger.traceText, contains(androidStudioVersionBelowFlamingo));
      });

      test('skipped if bundled java version is less than 17', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion16),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioFlamingo),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate);
        expect(bufferLogger.traceText, contains(javaVersionNot17));
      });

      test('nothing is changed if gradle version not one that was '
          'used by flutter create', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioFlamingo),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(otherGradleVersionWrapper);
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.readAsStringSync(), otherGradleVersionWrapper);
        expect(bufferLogger.traceText, isEmpty);
      });

      test('change is made with one of the specific gradle versions'
          ' we migrate for', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioFlamingo),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate);
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrateTo);
        expect(
          bufferLogger.statusText,
          contains(
            'Conflict detected between '
            'Android Studio Java version and Gradle version, upgrading Gradle '
            'version from 6.7 to $gradleVersion7_6_1.',
          ),
        );
      });

      test('change is not made when opt out flag is set', () async {
        final migration = AndroidStudioJavaGradleConflictMigration(
          java: FakeJava(version: _javaVersion17),
          bufferLogger,
          project: project,
          androidStudio: FakeAndroidStudio(version: androidStudioFlamingo),
        );
        gradleWrapperPropertiesFile.writeAsStringSync(gradleWrapperToMigrate + optOutFlag);
        await migration.migrate();
        expect(gradleWrapperPropertiesFile.readAsStringSync(), gradleWrapperToMigrate + optOutFlag);
        expect(bufferLogger.traceText, contains(optOutFlagEnabled));
      });
    });

    group('migrate min sdk versions less than 24 to flutter.minSdkVersion '
        'when in a FlutterProject that is an app', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late MinSdkVersionMigration migration;

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        memoryFileSystem.currentDirectory.childDirectory('android').createSync();
        bufferLogger = BufferLogger.test();
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android'),
        );
        project.appGradleFile.parent.createSync(recursive: true);
        migration = MinSdkVersionMigration(project, bufferLogger);
      });

      test('do nothing when files missing', () async {
        await migration.migrate();
        expect(bufferLogger.traceText, contains(appGradleNotFoundWarning));
      });

      test('replace when api 19', () async {
        const minSdkVersion19 = 'minSdkVersion 19';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion19));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('replace when api 20', () async {
        const minSdkVersion20 = 'minSdkVersion 20';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion20));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('replace when api 21', () async {
        const minSdkVersion21 = 'minSdkVersion 21';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion21));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('replace when api 22', () async {
        const minSdkVersion22 = 'minSdkVersion 22';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion22));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('replace when api 23', () async {
        const minSdkVersion23 = 'minSdkVersion 23';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion23));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('do nothing when >=api 24', () async {
        const minSdkVersion24 = 'minSdkVersion 24';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion24));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(minSdkVersion24),
        );
      });

      test('do nothing when already using '
          'flutter.minSdkVersion', () async {
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(replacementMinSdkText));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(replacementMinSdkText),
        );
      });

      test('avoid rewriting comments', () async {
        const code =
            '// minSdkVersion 19  // old default\n'
            '        minSdkVersion 24  // new version';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(code));
        await migration.migrate();
        expect(project.appGradleFile.readAsStringSync(), sampleModuleGradleBuildFile(code));
      });

      test('do nothing when project is a module', () async {
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android'),
          module: true,
        );
        migration = MinSdkVersionMigration(project, bufferLogger);
        const minSdkVersion19 = 'minSdkVersion 19';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersion19));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(minSdkVersion19),
        );
      });

      test('do nothing when minSdkVersion is set '
          'to a constant', () async {
        const minSdkVersionConstant = 'minSdkVersion kMinSdkversion';
        project.appGradleFile.writeAsStringSync(sampleModuleGradleBuildFile(minSdkVersionConstant));
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(minSdkVersionConstant),
        );
      });

      test('migrate when minSdkVersion is set '
          'using = syntax', () async {
        const equalsSyntaxMinSdkVersion19 = 'minSdkVersion = 19';
        project.appGradleFile.writeAsStringSync(
          sampleModuleGradleBuildFile(equalsSyntaxMinSdkVersion19),
        );
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleModuleGradleBuildFile(groovyReplacementWithEquals),
        );
      });
    });

    group('migrate min sdk versions less than 24 to flutter.minSdkVersion - kotlin dsl', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late MinSdkVersionMigration migration;

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        memoryFileSystem.currentDirectory.childDirectory('android').createSync();
        bufferLogger = BufferLogger.test();
        project = FakeKotlinDslAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android'),
        );
        project.appGradleFile.parent.createSync(recursive: true);
        migration = MinSdkVersionMigration(project, bufferLogger);
      });

      test('do nothing when already using '
          'flutter.minSdkVersion', () async {
        project.appGradleFile.writeAsStringSync(
          sampleKotlinDslModuleGradleBuildFile(kotlinReplacementMinSdkText),
        );
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleKotlinDslModuleGradleBuildFile(kotlinReplacementMinSdkText),
        );
      });

      test('migrate when minSdkVersion is set '
          'using = syntax', () async {
        const equalsSyntaxMinSdkVersion19 = 'minSdk = 19';
        project.appGradleFile.writeAsStringSync(
          sampleKotlinDslModuleGradleBuildFile(equalsSyntaxMinSdkVersion19),
        );
        await migration.migrate();
        expect(
          project.appGradleFile.readAsStringSync(),
          sampleKotlinDslModuleGradleBuildFile(kotlinReplacementMinSdkText),
        );
      });
    });

    group('delete FlutterMultiDexApplication.java, if it exists', () {
      late MemoryFileSystem memoryFileSystem;
      late BufferLogger bufferLogger;
      late FakeAndroidProject project;
      late MultidexRemovalMigration migration;

      setUp(() {
        memoryFileSystem = MemoryFileSystem.test();
        memoryFileSystem.currentDirectory.childDirectory('android').createSync();
        bufferLogger = BufferLogger.test();
        project = FakeAndroidProject(
          root: memoryFileSystem.currentDirectory.childDirectory('android'),
        );
        project.appGradleFile.parent.createSync(recursive: true);
        migration = MultidexRemovalMigration(project, bufferLogger);
      });

      test('do nothing when FlutterMultiDexApplication.java is not present', () async {
        await migration.migrate();
        expect(bufferLogger.traceText, isEmpty);
      });

      test('delete and note when FlutterMultiDexApplication.java is present', () async {
        // Write a blank string to the FlutterMultiDexApplication.java file.
        final File flutterMultiDexApplication =
            project.hostAppGradleRoot
                .childDirectory('src')
                .childDirectory('main')
                .childDirectory('java')
                .childDirectory('io')
                .childDirectory('flutter')
                .childDirectory('app')
                .childFile('FlutterMultiDexApplication.java')
              ..createSync(recursive: true);
        flutterMultiDexApplication.writeAsStringSync('');

        await migration.migrate();
        expect(bufferLogger.traceText, contains(MultidexRemovalMigration.deletionMessage));
        expect(flutterMultiDexApplication.existsSync(), false);
      });
    });
  });
}

class FakeAndroidProject extends Fake implements AndroidProject {
  FakeAndroidProject({required Directory root, this.module, this.plugin})
    : hostAppGradleRoot = root;

  @override
  Directory hostAppGradleRoot;

  final bool? module;
  final bool? plugin;

  @override
  bool get isPlugin => plugin ?? false;

  @override
  bool get isModule => module ?? false;

  @override
  File get appGradleFile => hostAppGradleRoot.childDirectory('app').childFile('build.gradle');

  bool kotlinAndroidPlugin = false;

  @override
  bool get appliesKotlinAndroidPlugin => kotlinAndroidPlugin;

  List<String>? _newDslBlockingBuildFiles = <String>[];
  int newDslBlockingBuildFilesCalls = 0;

  @override
  List<String>? get newDslBlockingBuildFiles {
    newDslBlockingBuildFilesCalls++;
    return _newDslBlockingBuildFiles;
  }

  set newDslBlockingBuildFiles(List<String>? value) {
    _newDslBlockingBuildFiles = value;
  }
}

class FakeKotlinDslAndroidProject extends FakeAndroidProject {
  FakeKotlinDslAndroidProject({required super.root, super.module, super.plugin});

  @override
  File get appGradleFile => hostAppGradleRoot.childDirectory('app').childFile('build.gradle.kts');
}

class FakeAndroidStudio extends Fake implements AndroidStudio {
  FakeAndroidStudio({required Version? version}) {
    _version = version;
  }

  late Version? _version;

  @override
  Version? get version => _version;
}

class FakeErroringJava extends FakeJava {
  @override
  Version get version {
    throw Exception('How did this happen?');
  }
}
