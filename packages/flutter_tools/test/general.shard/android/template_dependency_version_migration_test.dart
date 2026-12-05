// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/migrations/template_dependency_version_migration.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/project.dart';

import '../../src/common.dart';
import '../../src/fakes.dart' show FakeSignals;

/// `settings.gradle.kts` as written by the app template, with the AGP and KGP
/// versions filled in.
String appSettingsKts({required String agp, required String kgp}) =>
    '''
pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("\$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "$agp" apply false
    id("org.jetbrains.kotlin.android") version "$kgp" apply false
}

include(":app")
''';

/// `settings.gradle` as written by the add-to-app module template, which is
/// what an editable host app (`flutter make-host-app-editable`) contains.
String moduleHostSettingsGroovy({required String agp, required String kgp}) =>
    '''
// Generated file. Do not edit.

pluginManagement {
    def flutterSdkPath = {
        def properties = new Properties()
        file("local.properties").withInputStream { properties.load(it) }
        def flutterSdkPath = properties.getProperty("flutter.sdk")
        assert flutterSdkPath != null, "flutter.sdk not set in local.properties"
        return flutterSdkPath
    }()

    includeBuild("\$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id "dev.flutter.flutter-plugin-loader" version "1.0.0"
    id "com.android.library" version "$agp" apply false
    id "org.jetbrains.kotlin.android" version "$kgp" apply false
}

include ':app'

rootProject.name = 'android_generated'
setBinding(new Binding([gradle: this]))
evaluate(new File(settingsDir, 'include_flutter.groovy'))
''';

/// `gradle-wrapper.properties` as written by the app template.
String gradleWrapper(String gradle, {String distribution = 'all'}) =>
    '''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https\\://services.gradle.org/distributions/gradle-$gradle-$distribution.zip
''';

void main() {
  group('TemplateDependencyVersionMigration', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late AndroidProject project;
    late File settingsKts;
    late File wrapper;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      fileSystem.currentDirectory.childDirectory('android').createSync();
      project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory).android;
      settingsKts = project.hostAppGradleRoot.childFile('settings.gradle.kts');
      wrapper =
          project.hostAppGradleRoot
              .childDirectory(gradleDirectoryName)
              .childDirectory(gradleWrapperDirectoryName)
              .childFile(gradleWrapperPropertiesFilename)
            ..createSync(recursive: true);
    });

    Future<void> migrate({Logger? withLogger}) async {
      await TemplateDependencyVersionMigration(project, withLogger ?? logger).migrate();
    }

    test('upgrades a project created with Flutter 3.47', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.3.1', kgp: '2.4.20'));
      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0'));
      // Gradle 9.3.1 is still at the error minimum, so the Gradle opt-out
      // guidance must not tell developers to pass
      // --android-skip-build-dependency-validation.
      expect(
        logger.statusText,
        contains(
          'Upgraded Gradle from 9.3.1 to 9.5.0, '
          'the lowest version that Flutter supports without a warning. '
          'To keep the previous version, undo the change and add a comment '
          "containing '$gradleWrapperUpgradeOptOutFlag' to gradle-wrapper.properties.",
        ),
      );
      expect(
        logger.statusText,
        contains(
          'Upgraded the Android Gradle Plugin from 9.1.0 to 9.3.1, '
          'the lowest version that Flutter supports without a warning.',
        ),
      );
      expect(
        logger.statusText,
        contains(
          'Upgraded the Kotlin Gradle Plugin from 2.4.0 to 2.4.20, '
          'the lowest version that Flutter supports without a warning.',
        ),
      );
      expect(
        logger.statusText,
        contains(
          'To keep the previous versions, undo the change, '
          "add a comment containing '$pluginVersionOptOutFlag' to settings.gradle.kts, "
          'and build with --android-skip-build-dependency-validation.',
        ),
      );
    });

    test('upgrades a project created with Flutter 3.44', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      wrapper.writeAsStringSync(gradleWrapper('9.1.0'));

      await migrate();

      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.3.1', kgp: '2.4.20'));
      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0'));
      // Gradle 9.1.0 is below the error minimum, so the guidance mentions
      // --android-skip-build-dependency-validation.
      expect(
        logger.statusText,
        contains(
          'Upgraded Gradle from 9.1.0 to 9.5.0, '
          'the lowest version that Flutter supports without a warning. '
          'To keep the previous version, undo the change, add a comment '
          "containing '$gradleWrapperUpgradeOptOutFlag' to gradle-wrapper.properties, "
          'and build with --android-skip-build-dependency-validation.',
        ),
      );
      expect(logger.statusText, contains('Upgraded the Android Gradle Plugin from 9.0.1 to 9.3.1'));
      expect(
        logger.statusText,
        contains('Upgraded the Kotlin Gradle Plugin from 2.3.20 to 2.4.20'),
      );
    });

    test('upgrades an editable add-to-app host created with Flutter 3.47', () async {
      final File settingsGroovy = project.hostAppGradleRoot.childFile('settings.gradle')
        ..writeAsStringSync(moduleHostSettingsGroovy(agp: '9.1.0', kgp: '2.4.0'));
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(
        settingsGroovy.readAsStringSync(),
        moduleHostSettingsGroovy(agp: '9.3.1', kgp: '2.4.20'),
      );
    });

    test('upgrades single-quoted Groovy declarations', () async {
      final File settingsGroovy = project.hostAppGradleRoot.childFile('settings.gradle')
        ..writeAsStringSync('''
plugins {
    id 'com.android.application' version '9.1.0' apply false
    id 'org.jetbrains.kotlin.android' version '2.4.0' apply false
}
''');
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(settingsGroovy.readAsStringSync(), '''
plugins {
    id 'com.android.application' version '9.3.1' apply false
    id 'org.jetbrains.kotlin.android' version '2.4.20' apply false
}
''');
    });

    test('upgrades a Gradle bin distribution', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      wrapper.writeAsStringSync(gradleWrapper('9.1.0', distribution: 'bin'));

      await migrate();

      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0', distribution: 'bin'));
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.3.1', kgp: '2.4.20'));
    });

    test('leaves a project created with the current templates unchanged', () async {
      final String settings = appSettingsKts(
        agp: templateAndroidGradlePluginVersion,
        kgp: templateKotlinGradlePluginVersion,
      );
      final String wrapperContents = gradleWrapper(templateDefaultGradleVersion);
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(logger.statusText, isEmpty);
    });

    test('leaves versions that no template wrote unchanged', () async {
      final String settings = appSettingsKts(agp: '9.2.0', kgp: '2.4.5');
      final String wrapperContents = gradleWrapper('9.2.1');
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(logger.statusText, isEmpty);
    });

    test('does not upgrade across a major AGP version', () async {
      // Flutter 3.41 templates. Moving to AGP 9 requires the migration in
      // https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin,
      // so this migration leaves AGP 8 projects alone.
      final String settings = appSettingsKts(agp: '8.11.1', kgp: '2.2.20');
      final String wrapperContents = gradleWrapper('8.14');
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(logger.statusText, isEmpty);
    });

    test('upgrades KGP but not AGP when the Gradle version is too old for the new AGP', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      // Not a version that a template wrote, so it isn't upgraded.
      wrapper.writeAsStringSync(gradleWrapper('9.2.0'));

      await migrate();

      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.0', kgp: '2.4.20'));
      expect(wrapper.readAsStringSync(), gradleWrapper('9.2.0'));
      expect(
        logger.traceText,
        contains(
          'AGP 9.3.1 requires Gradle 9.5.0 or later, and the project uses Gradle 9.2.0, '
          'so the Android Gradle Plugin is not upgraded.',
        ),
      );
      // Only one plugin was upgraded, so the message uses singular "version".
      expect(
        logger.statusText,
        contains(
          'To keep the previous version, undo the change, '
          "add a comment containing '$pluginVersionOptOutFlag' to settings.gradle.kts, "
          'and build with --android-skip-build-dependency-validation.',
        ),
      );
    });

    test('upgrades KGP but not AGP when the Gradle version is unknown', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      wrapper.deleteSync();

      await migrate();

      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.0', kgp: '2.4.20'));
      expect(logger.traceText, contains('the project uses Gradle of an unknown version'));
    });

    test(
      'does not upgrade AGP when the Gradle distribution is not on services.gradle.org',
      () async {
        settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
        const mirroredWrapper =
            'distributionUrl=https\\://example.com/mirror/gradle-9.3.1-all.zip\n';
        wrapper.writeAsStringSync(mirroredWrapper);

        await migrate();

        // The Gradle version can't be read from a mirror URL, so AGP is left
        // alone rather than risking an AGP and Gradle mismatch.
        expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.0', kgp: '2.4.20'));
        expect(wrapper.readAsStringSync(), mirroredWrapper);
      },
    );

    test('falls back AGP to minimumAgpUpgradeTarget when developer-pinned KGP is incompatible '
        'with templateAgpUpgradeTarget', () async {
      // KGP 2.4.10 is developer-pinned (not in templateKgpVersionsToUpgrade)
      // and supports AGP up to 9.2.x (compatible with 9.1.1, not 9.3.1).
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.10'));
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0'));
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.10'));
      expect(
        logger.traceText,
        contains(
          'AGP 9.3.1 is not compatible with Kotlin Gradle Plugin 2.4.10, '
          'so the Android Gradle Plugin is upgraded to 9.1.1 at most.',
        ),
      );
      expect(
        logger.statusText,
        contains(
          'Upgraded the Android Gradle Plugin from 9.1.0 to 9.1.1, the minimum version '
          'that Flutter supports. To remove the warning, upgrade the Kotlin Gradle Plugin '
          'to 2.4.20 or later and the Android Gradle Plugin to 9.3.1 or later.',
        ),
      );
      expect(logger.statusText, contains('To keep the previous version,'));
    });

    test(
      'leaves AGP unchanged when developer-pinned KGP is incompatible with all AGP targets',
      () async {
        // KGP 2.2.20 supports AGP up to 8.11.x, so neither 9.3.1 nor 9.1.1 is
        // compatible.
        settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.2.20'));
        wrapper.writeAsStringSync(gradleWrapper(templateDefaultGradleVersion));

        await migrate();

        expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.0', kgp: '2.2.20'));
        expect(logger.statusText, isEmpty);
        expect(
          logger.traceText,
          contains(
            'AGP 9.3.1 is not compatible with Kotlin Gradle Plugin 2.2.20, '
            'so the Android Gradle Plugin is not upgraded.',
          ),
        );
      },
    );

    test('honors the Gradle wrapper opt-out flag', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      final wrapperContents = '${gradleWrapper('9.1.0')}# $gradleWrapperUpgradeOptOutFlag\n';
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      // AGP 9.1.1 and 9.3.1 need a newer Gradle, so AGP is left alone too.
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.0.1', kgp: '2.4.20'));
      expect(logger.traceText, contains(gradleWrapperUpgradeOptOutFlag));
    });

    test('honors the settings opt-out flag', () async {
      final settings = '// $pluginVersionOptOutFlag\n${appSettingsKts(agp: '9.1.0', kgp: '2.4.0')}';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper(templateDefaultGradleVersion));

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
      expect(logger.traceText, contains(pluginVersionOptOutFlag));
    });

    test('leaves commented-out declarations unchanged', () async {
      const settings = '''
plugins {
    // id("com.android.application") version "9.1.0" apply false
    id("com.android.application") version "9.1.0" apply false // was 9.0.1
}
''';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(settingsKts.readAsStringSync(), '''
plugins {
    // id("com.android.application") version "9.1.0" apply false
    id("com.android.application") version "9.3.1" apply false // was 9.0.1
}
''');
    });

    test('leaves declarations in starred and unstarred block comments unchanged', () async {
      const settings = '''
plugins {
    /*
     * id("com.android.application") version "9.1.0" apply false
     */
    /*
        id("com.android.application") version "9.1.0" apply false
        id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    */
    /* id("com.android.application") version "9.1.0" apply false */
    /* comment */ id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    // don't let /* in a line comment start a block comment
    id("com.android.application") version "9.1.0" apply false
    myid("com.android.application") version "9.1.0" apply false
}
''';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper(templateDefaultGradleVersion));

      await migrate();

      expect(settingsKts.readAsStringSync(), '''
plugins {
    /*
     * id("com.android.application") version "9.1.0" apply false
     */
    /*
        id("com.android.application") version "9.1.0" apply false
        id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    */
    /* id("com.android.application") version "9.1.0" apply false */
    /* comment */ id("org.jetbrains.kotlin.android") version "2.4.20" apply false
    // don't let /* in a line comment start a block comment
    id("com.android.application") version "9.3.1" apply false
    myid("com.android.application") version "9.1.0" apply false
}
''');
    });

    test('leaves version catalog declarations unchanged', () async {
      const settings = '''
plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.android) apply false
}
''';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper(templateDefaultGradleVersion));

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
    });

    test('leaves versions from variables unchanged', () async {
      const settings = r'''
val agpVersion = "9.1.0"
plugins {
    id("com.android.application") version agpVersion apply false
    id("org.jetbrains.kotlin.android") version "${extra["kotlinVersion"]}" apply false
}
''';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper(templateDefaultGradleVersion));

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
    });

    test('does not change other plugins with matching versions', () async {
      const settings = '''
plugins {
    id("com.google.gms.google-services") version "9.1.0" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.0" apply false
}
''';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(settingsKts.readAsStringSync(), settings);
    });

    test('is idempotent', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      wrapper.writeAsStringSync(gradleWrapper('9.1.0'));

      await migrate();
      final migratedLogger = BufferLogger.test();
      await migrate(withLogger: migratedLogger);

      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.3.1', kgp: '2.4.20'));
      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0'));
      expect(migratedLogger.statusText, isEmpty);
    });

    test('does nothing when files are missing', () async {
      project.hostAppGradleRoot.deleteSync(recursive: true);
      project.hostAppGradleRoot.createSync();

      await migrate();

      expect(logger.statusText, isEmpty);
      expect(logger.traceText, contains('gradle-wrapper.properties not found'));
      expect(logger.traceText, contains('settings.gradle not found'));
    });

    test('does not rewrite the settings file when only the Gradle version changes', () async {
      // A developer-chosen AGP, CRLF line endings, and no trailing newline,
      // so that any rewrite would change the bytes.
      const settings =
          'plugins {\r\n'
          '    id("com.android.application") version "9.2.0" apply false\r\n'
          '    id("org.jetbrains.kotlin.android") version "2.4.10" apply false\r\n'
          '}';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(gradleWrapper('9.1.0'));

      await migrate();

      expect(wrapper.readAsStringSync(), gradleWrapper('9.5.0'));
      expect(settingsKts.readAsStringSync(), settings);
      expect(logger.statusText, isNot(contains('settings.gradle.kts')));
    });

    test(
      'caps AGP at $minimumAgpUpgradeTarget when KGP uses kotlin("android") shorthand',
      () async {
        settingsKts.writeAsStringSync('''
plugins {
    id("com.android.application") version "9.1.0" apply false
    kotlin("android") version "2.4.10" apply false
}
''');
        wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

        await migrate();

        expect(settingsKts.readAsStringSync(), contains('version "$minimumAgpUpgradeTarget"'));
      },
    );

    test('caps AGP at $minimumAgpUpgradeTarget when KGP uses a version catalog alias', () async {
      settingsKts.writeAsStringSync('''
plugins {
    id("com.android.application") version "9.1.0" apply false
    alias(libs.plugins.kotlin.android) apply false
}
''');
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(settingsKts.readAsStringSync(), contains('version "$minimumAgpUpgradeTarget"'));
    });

    test('preserves CRLF line endings and missing trailing newline when upgrading', () async {
      const settings =
          'plugins {\r\n'
          '    id("com.android.application") version "9.1.0" apply false\r\n'
          '    id("org.jetbrains.kotlin.android") version "2.4.0" apply false\r\n'
          '}';
      const wrapperContents =
          'distributionBase=GRADLE_USER_HOME\r\n'
          r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.3.1-all.zip';
      settingsKts.writeAsStringSync(settings);
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(
        settingsKts.readAsStringSync(),
        'plugins {\r\n'
        '    id("com.android.application") version "9.3.1" apply false\r\n'
        '    id("org.jetbrains.kotlin.android") version "2.4.20" apply false\r\n'
        '}',
      );
      expect(
        wrapper.readAsStringSync(),
        'distributionBase=GRADLE_USER_HOME\r\n'
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.5.0-all.zip',
      );
    });

    test('does not upgrade a Gradle pre-release', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      // gradle-9.5.0-rc-1-all.zip doesn't exist, so this must not be rewritten.
      final String wrapperContents = gradleWrapper('9.1.0', distribution: 'rc-1-all');
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.0.1', kgp: '2.4.20'));
    });

    test('prefers settings.gradle over settings.gradle.kts, like Gradle', () async {
      final String ignoredSettings = appSettingsKts(agp: '9.1.0', kgp: '2.4.0');
      settingsKts.writeAsStringSync(ignoredSettings);
      final File settingsGroovy = project.hostAppGradleRoot.childFile('settings.gradle')
        ..writeAsStringSync(moduleHostSettingsGroovy(agp: '9.1.0', kgp: '2.4.0'));
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(
        settingsGroovy.readAsStringSync(),
        moduleHostSettingsGroovy(agp: '9.3.1', kgp: '2.4.20'),
      );
      expect(settingsKts.readAsStringSync(), ignoredSettings);
    });

    test('does not report upgrades that could not be written', () async {
      var failWrites = false;
      final failingFileSystem = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (failWrites && operation == FileSystemOp.write) {
            throw const FileSystemException('Mock write error');
          }
        },
      );
      final Directory root = failingFileSystem.currentDirectory.childDirectory('android')
        ..createSync();
      final File failingWrapper =
          root
              .childDirectory(gradleDirectoryName)
              .childDirectory(gradleWrapperDirectoryName)
              .childFile(gradleWrapperPropertiesFilename)
            ..createSync(recursive: true)
            ..writeAsStringSync(gradleWrapper('9.1.0'));
      final File failingSettings = root.childFile('settings.gradle.kts')
        ..writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      failWrites = true;

      final AndroidProject failingProject = FlutterProject.fromDirectoryTest(
        failingFileSystem.currentDirectory,
      ).android;
      await TemplateDependencyVersionMigration(failingProject, logger).migrate();

      // MemoryFileSystem truncates a file before a failed write, as a full disk
      // can, so only check that the versions weren't upgraded.
      expect(failingWrapper.readAsStringSync(), isNot(contains('9.5.0')));
      expect(failingSettings.readAsStringSync(), isNot(contains('9.3.1')));
      expect(failingSettings.readAsStringSync(), isNot(contains('2.4.20')));
      expect(logger.errorText, contains('Mock write error'));
      expect(logger.statusText, isNot(contains('Upgrading')));
      expect(logger.statusText, isNot(contains('Upgraded')));
    });

    test(
      'keeps pre-migration Gradle version for AGP compatibility when wrapper write fails',
      () async {
        var failWrapperWrites = false;
        final failingFileSystem = MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (failWrapperWrites &&
                operation == FileSystemOp.write &&
                context.endsWith(gradleWrapperPropertiesFilename)) {
              throw const FileSystemException('Mock wrapper write error');
            }
          },
        );
        final Directory root = failingFileSystem.currentDirectory.childDirectory('android')
          ..createSync();
        root
            .childDirectory(gradleDirectoryName)
            .childDirectory(gradleWrapperDirectoryName)
            .childFile(gradleWrapperPropertiesFilename)
          ..createSync(recursive: true)
          ..writeAsStringSync(gradleWrapper('9.3.1'));
        final File settings = root.childFile('settings.gradle.kts')
          ..writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
        failWrapperWrites = true;

        final AndroidProject failingProject = FlutterProject.fromDirectoryTest(
          failingFileSystem.currentDirectory,
        ).android;
        await TemplateDependencyVersionMigration(failingProject, logger).migrate();

        // Wrapper upgrade from 9.3.1 failed, so AGP falls back to 9.1.1
        // (compatible with 9.3.1) instead of jumping to 9.3.1.
        expect(settings.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.20'));
        expect(logger.errorText, contains('Mock wrapper write error'));
        expect(logger.statusText, isNot(contains('Upgrading')));
        expect(logger.statusText, isNot(contains('Upgraded Gradle')));
      },
    );

    test('does not upgrade a Gradle wrapper that pins a checksum', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      final wrapperContents = '${gradleWrapper('9.1.0')}distributionSha256Sum=b84e04fa\n';
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      // Gradle stays at 9.1.0, which AGP 9.1.1 and 9.3.1 don't support.
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.0.1', kgp: '2.4.20'));
      expect(logger.traceText, contains('pins distributionSha256Sum'));
    });

    test('upgrades AGP to the minimum version when the Gradle wrapper of a Flutter 3.47 '
        'project pins a checksum', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      final wrapperContents = '${gradleWrapper('9.3.1')}distributionSha256Sum=b84e04fa\n';
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      // Gradle stays at 9.3.1, which supports AGP 9.1.1 but not 9.3.1.
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.20'));
      expect(
        logger.statusText,
        contains(
          'Upgraded the Android Gradle Plugin from 9.1.0 to 9.1.1, the minimum version '
          'that Flutter supports. To remove the warning, upgrade Gradle to 9.5.0 or '
          'later and the Android Gradle Plugin to 9.3.1 or later.',
        ),
      );
      expect(logger.statusText, contains('Upgraded the Kotlin Gradle Plugin from 2.4.0 to 2.4.20'));
    });

    test('upgrades AGP to the minimum version when a Flutter 3.47 project opts out of '
        'the Gradle upgrade', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      final wrapperContents = '${gradleWrapper('9.3.1')}# $gradleWrapperUpgradeOptOutFlag\n';
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.20'));
      expect(logger.statusText, isNot(contains('Upgraded Gradle')));
    });

    test('upgrades AGP to the minimum version when a developer chose a Gradle version '
        'between the two AGP requirements', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      // Not a version that a template wrote, so it isn't upgraded.
      wrapper.writeAsStringSync(gradleWrapper('9.4.1'));

      await migrate();

      expect(wrapper.readAsStringSync(), gradleWrapper('9.4.1'));
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.20'));
      expect(
        logger.traceText,
        contains('so the Android Gradle Plugin is upgraded to 9.1.1 at most.'),
      );
    });

    test('upgrades a Flutter 3.44 AGP to 9.3.1 with a newer Gradle', () async {
      // A developer upgraded Gradle but kept the template AGP.
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.0.1', kgp: '2.3.20'));
      wrapper.writeAsStringSync(gradleWrapper('9.6.0'));

      await migrate();

      expect(wrapper.readAsStringSync(), gradleWrapper('9.6.0'));
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.3.1', kgp: '2.4.20'));
    });

    test('upgrades every declaration on a line', () async {
      final File settingsGroovy = project.hostAppGradleRoot.childFile('settings.gradle')
        ..writeAsStringSync(
          "plugins { id 'com.android.application' version '9.1.0' apply false; "
          "id 'org.jetbrains.kotlin.android' version '2.4.0' apply false }\n",
        );
      wrapper.writeAsStringSync(gradleWrapper('9.3.1'));

      await migrate();

      expect(
        settingsGroovy.readAsStringSync(),
        "plugins { id 'com.android.application' version '9.3.1' apply false; "
        "id 'org.jetbrains.kotlin.android' version '2.4.20' apply false }\n",
      );
      expect(logger.statusText, contains('Upgraded the Android Gradle Plugin'));
      expect(logger.statusText, contains('Upgraded the Kotlin Gradle Plugin'));
    });

    test('does not upgrade AGP when Gradle is a pre-release', () async {
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));
      final String wrapperContents = gradleWrapper('9.5.0', distribution: 'rc-1-all');
      wrapper.writeAsStringSync(wrapperContents);

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.0', kgp: '2.4.20'));
      expect(logger.traceText, contains('the project uses Gradle of an unknown version'));
    });

    test('does not upgrade a Gradle wrapper that pins a checksum with a space separator', () async {
      final wrapperContents = '${gradleWrapper('9.3.1')}distributionSha256Sum b84e04fa\n';
      wrapper.writeAsStringSync(wrapperContents);
      settingsKts.writeAsStringSync(appSettingsKts(agp: '9.1.0', kgp: '2.4.0'));

      await migrate();

      expect(wrapper.readAsStringSync(), wrapperContents);
      expect(settingsKts.readAsStringSync(), appSettingsKts(agp: '9.1.1', kgp: '2.4.20'));
    });

    test(
      'targets stay in sync with DependencyVersionChecker.kt and devicelab smoke tests',
      () async {
        // Keep the ordered version lists and error minimums in sync with
        // DependencyVersionChecker.kt, so that the migrated project builds
        // without a warning and the targets don't drift past the versions that
        // this migration has been verified with.
        final FileSystem localFileSystem = LocalFileSystem.test(signals: FakeSignals());
        final File checker = localFileSystem.file(
          localFileSystem.path.join(
            getFlutterRoot(),
            'packages',
            'flutter_tools',
            'gradle',
            'src',
            'main',
            'kotlin',
            'DependencyVersionChecker.kt',
          ),
        );
        final String source = checker.readAsStringSync();
        String versionOf(String name) {
          final RegExpMatch? match = RegExp('$name: \\w+ = \\w+\\((\\d+), (\\d+), (\\d+)\\)')
              .firstMatch(source);
          expect(match, isNotNull, reason: 'Could not find $name in DependencyVersionChecker.kt');
          return '${match!.group(1)}.${match.group(2)}.${match.group(3)}';
        }

        void expectOrderedSameMajor(List<String> versions, String name) {
          expect(versions, isNotEmpty, reason: '$name must not be empty');
          final parsed = <Version>[for (final version in versions) Version.parse(version)!];
          final int major = parsed.first.major;
          for (var i = 0; i < parsed.length; i++) {
            expect(
              parsed[i].major,
              major,
              reason: '$name entry ${versions[i]} must stay within major version $major',
            );
            if (i > 0) {
              expect(
                parsed[i],
                greaterThan(parsed[i - 1]),
                reason:
                    '$name must be in strictly ascending order '
                    '(${versions[i - 1]} >= ${versions[i]})',
              );
            }
          }
        }

        expectOrderedSameMajor(templateGradleVersions, 'templateGradleVersions');
        expectOrderedSameMajor(templateAgpVersions, 'templateAgpVersions');
        expectOrderedSameMajor(templateKgpVersions, 'templateKgpVersions');

        expect(templateGradleVersions.last, versionOf('warnGradleVersion'));
        expect(minimumGradleVersion, versionOf('errorGradleVersion'));
        expect(templateAgpVersions.last, versionOf('warnAGPVersion'));
        expect(minimumAgpUpgradeTarget, versionOf('errorAGPVersion'));
        expect(templateKgpVersions.last, versionOf('warnKGPVersion'));
        expect(minimumKgpVersion, versionOf('errorKGPVersion'));

        // The fallback AGP must need an older Gradle than the target AGP, or it
        // would never be chosen.
        expect(
          Version.parse(getGradleVersionFor(minimumAgpUpgradeTarget)),
          lessThan(Version.parse(getGradleVersionFor(templateAgpUpgradeTarget))!),
        );

        // Keep the hardcoded opt-out flags in the devicelab dependency smoke
        // tests in sync so they test the pinned version tuples instead of
        // silently migrating them.
        final File smokeTestDef = localFileSystem.file(
          localFileSystem.path.join(
            getFlutterRoot(),
            'dev',
            'devicelab',
            'lib',
            'framework',
            'dependency_smoke_test_task_definition.dart',
          ),
        );
        final String smokeTestSource = smokeTestDef.readAsStringSync().replaceAll('\r\n', '\n');
        expect(
          smokeTestSource,
          contains('\n// $pluginVersionOptOutFlag\n'),
          reason:
              'dependency_smoke_test_task_definition.dart must opt out of '
              'plugin version upgrades using $pluginVersionOptOutFlag',
        );
        expect(
          smokeTestSource,
          contains('\n# $gradleWrapperUpgradeOptOutFlag\n'),
          reason:
              'dependency_smoke_test_task_definition.dart must opt out of '
              'Gradle wrapper upgrades using $gradleWrapperUpgradeOptOutFlag',
        );
      },
    );
  });
}
