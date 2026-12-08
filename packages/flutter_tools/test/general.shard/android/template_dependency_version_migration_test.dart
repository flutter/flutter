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

/// `settings.gradle.kts` as written by the app template, with AGP and optional
/// KGP versions filled in.
String appSettingsKts({required String agp, String? kgp, String lineEnding = '\n'}) {
  final kgpLine = kgp == null
      ? ''
      : '    id("org.jetbrains.kotlin.android") version "$kgp" apply false\n';
  return '''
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
$kgpLine}

include(":app")
'''
      .replaceAll('\n', lineEnding);
}

/// `settings.gradle` as written by the add-to-app module template, which is
/// what an editable host app (`flutter make-host-app-editable`) contains.
String moduleHostSettingsGroovy({required String agp, String? kgp}) {
  final kgpLine = kgp == null
      ? ''
      : '    id "org.jetbrains.kotlin.android" version "$kgp" apply false\n';
  return '''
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
$kgpLine}

include ':app'

rootProject.name = 'android_generated'
setBinding(new Binding([gradle: this]))
evaluate(new File(settingsDir, 'include_flutter.groovy'))
''';
}

String gradleWrapper(String version, {String distribution = 'all', String lineEnding = '\n'}) =>
    '''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https\\://services.gradle.org/distributions/gradle-$version-$distribution.zip
'''
        .replaceAll('\n', lineEnding);

String gradlePropertiesContent({bool? builtInKotlin = false}) => '''
org.gradle.jvmargs=-Xmx8G -XX:MaxMetaspaceSize=4G -XX:ReservedCodeCacheSize=512m -XX:+HeapDumpOnOutOfMemoryError
android.useAndroidX=true
android.newDsl=false
${builtInKotlin == null ? '' : 'android.builtInKotlin=$builtInKotlin\n'}''';

void main() {
  group('TemplateDependencyVersionMigration', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late FlutterProject project;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    });

    ({File wrapperFile, File settingsFile, File gradlePropertiesFile}) writeProjectFiles({
      String? wrapper,
      String? settings,
      String settingsFilename = 'settings.gradle.kts',
      String? gradleProperties,
    }) {
      final File wrapperFile = fileSystem.file('android/gradle/wrapper/gradle-wrapper.properties');
      if (wrapper != null) {
        wrapperFile
          ..createSync(recursive: true)
          ..writeAsStringSync(wrapper);
      }
      final File settingsFile = fileSystem.file('android/$settingsFilename');
      if (settings != null) {
        settingsFile
          ..createSync(recursive: true)
          ..writeAsStringSync(settings);
      }
      final File gradlePropertiesFile = fileSystem.file('android/gradle.properties');
      if (gradleProperties != null) {
        gradlePropertiesFile
          ..createSync(recursive: true)
          ..writeAsStringSync(gradleProperties);
      }
      return (
        wrapperFile: wrapperFile,
        settingsFile: settingsFile,
        gradlePropertiesFile: gradlePropertiesFile,
      );
    }

    test('upgrades a Flutter 3.44 app template atomically and is idempotent', () async {
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: gradleWrapper('9.1.0'),
        settings: appSettingsKts(agp: '9.0.1', kgp: '2.3.20'),
        gradleProperties: gradlePropertiesContent(),
      );

      final migration = TemplateDependencyVersionMigration(project.android, logger);
      await migration.migrate();

      expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
      expect(
        settingsFile.readAsStringSync(),
        appSettingsKts(
          agp: templateAndroidGradlePluginVersion,
          kgp: templateKotlinGradlePluginVersion,
        ),
      );
      expect(
        logger.statusText,
        contains(
          'Gradle 9.1.0 -> $templateDefaultGradleVersion, '
          'AGP 9.0.1 -> $templateAndroidGradlePluginVersion, '
          'KGP 2.3.20 -> $templateKotlinGradlePluginVersion',
        ),
      );
      expect(logger.statusText, contains(gradleWrapperUpgradeOptOutFlag));
      expect(logger.statusText, contains(pluginVersionOptOutFlag));
      expect(logger.statusText, contains('--android-skip-build-dependency-validation'));

      logger.clear();
      await migration.migrate();
      expect(logger.statusText, isEmpty);
      expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
    });

    test('upgrades a Flutter 3.47 app template past warn versions', () async {
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: gradleWrapper('9.3.1'),
        settings: appSettingsKts(agp: '9.1.0', kgp: '2.4.0'),
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(project.android, logger).migrate();

      expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
      expect(
        settingsFile.readAsStringSync(),
        appSettingsKts(
          agp: templateAndroidGradlePluginVersion,
          kgp: templateKotlinGradlePluginVersion,
        ),
      );
      expect(logger.statusText, contains('3.47'));
    });

    test('upgrades editable add-to-app module templates (com.android.library)', () async {
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: gradleWrapper('9.3.1'),
        settings: moduleHostSettingsGroovy(agp: '9.1.0', kgp: '2.4.0'),
        settingsFilename: 'settings.gradle',
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(
        project.android,
        logger,
        targetModuleAgp: '9.2.1',
      ).migrate();

      expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
      expect(
        settingsFile.readAsStringSync(),
        moduleHostSettingsGroovy(agp: '9.2.1', kgp: templateKotlinGradlePluginVersion),
      );
    });

    test('preserves Groovy single quotes, Kotlin version(...) syntax, bin distribution, CRLF, and plugin order', () async {
      const settings =
          'plugins {\r\n'
          '    id("org.jetbrains.kotlin.android") version("2.4.0") apply false\r\n'
          "    id 'com.android.application' version '9.1.0' apply false\r\n"
          '}\r\n';
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: gradleWrapper('9.3.1', distribution: 'bin', lineEnding: '\r\n'),
        settings: settings,
        settingsFilename: 'settings.gradle',
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(project.android, logger).migrate();

      expect(
        wrapperFile.readAsStringSync(),
        gradleWrapper(templateDefaultGradleVersion, distribution: 'bin', lineEnding: '\r\n'),
      );
      expect(
        settingsFile.readAsStringSync(),
        'plugins {\r\n'
        '    id("org.jetbrains.kotlin.android") version("$templateKotlinGradlePluginVersion") apply false\r\n'
        "    id 'com.android.application' version '$templateAndroidGradlePluginVersion' apply false\r\n"
        '}\r\n',
      );
    });

    test('leaves current Flutter 3.50 template untouched', () async {
      final String wrapper = gradleWrapper(templateDefaultGradleVersion);
      final String settings = appSettingsKts(
        agp: templateAndroidGradlePluginVersion,
        kgp: templateKotlinGradlePluginVersion,
      );
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: wrapper,
        settings: settings,
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(project.android, logger).migrate();

      expect(wrapperFile.readAsStringSync(), wrapper);
      expect(settingsFile.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
    });

    test('does not forcibly migrate warn-only template versions', () async {
      const TemplateDependencyVersions warnOnlyEntry = (
        flutterRelease: 'warn-only-test',
        gradle: '9.4.0',
        agp: '9.2.0',
        kgp: '2.4.15',
      );
      final String wrapper = gradleWrapper(warnOnlyEntry.gradle);
      final String settings = appSettingsKts(agp: warnOnlyEntry.agp, kgp: warnOnlyEntry.kgp);
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: wrapper,
        settings: settings,
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(
        project.android,
        logger,
        historicalVersions: const <TemplateDependencyVersions>[warnOnlyEntry],
      ).migrate();

      expect(wrapperFile.readAsStringSync(), wrapper);
      expect(settingsFile.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
      expect(logger.traceText, contains('minimum supported versions'));
    });

    test('upgrades when only Gradle or only KGP is below its error minimum', () async {
      const cases = <String, TemplateDependencyVersions>{
        'only Gradle below error minimum': (
          flutterRelease: 'gradle-only-low',
          gradle: '9.1.0',
          agp: errorAgpMinVersion,
          kgp: errorKgpMinVersion,
        ),
        'only KGP below error minimum': (
          flutterRelease: 'kgp-only-low',
          gradle: errorGradleMinVersion,
          agp: errorAgpMinVersion,
          kgp: '2.4.0',
        ),
      };

      for (final MapEntry<String, TemplateDependencyVersions> entry in cases.entries) {
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: gradleWrapper(entry.value.gradle),
          settings: appSettingsKts(agp: entry.value.agp, kgp: entry.value.kgp),
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(
          project.android,
          logger,
          historicalVersions: <TemplateDependencyVersions>[entry.value],
        ).migrate();

        expect(
          wrapperFile.readAsStringSync(),
          gradleWrapper(templateDefaultGradleVersion),
          reason: entry.key,
        );
        expect(
          settingsFile.readAsStringSync(),
          appSettingsKts(
            agp: templateAndroidGradlePluginVersion,
            kgp: templateKotlinGradlePluginVersion,
          ),
          reason: entry.key,
        );
      }
    });

    test('does not migrate projects pinned exactly at error minimums (warn-only)', () async {
      const TemplateDependencyVersions atMinEntry = (
        flutterRelease: 'at-min-test',
        gradle: errorGradleMinVersion,
        agp: errorAgpMinVersion,
        kgp: errorKgpMinVersion,
      );
      final String wrapper = gradleWrapper(atMinEntry.gradle);
      final String settings = appSettingsKts(agp: atMinEntry.agp, kgp: atMinEntry.kgp);
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: wrapper,
        settings: settings,
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(
        project.android,
        logger,
        historicalVersions: const <TemplateDependencyVersions>[atMinEntry],
      ).migrate();

      expect(wrapperFile.readAsStringSync(), wrapper);
      expect(settingsFile.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
    });

    test('does not migrate mixed or customized dependency tuples', () async {
      const cases = <String, ({String gradle, String agp, String kgp})>{
        '3.47 Gradle with 3.44 AGP and KGP': (gradle: '9.3.1', agp: '9.0.1', kgp: '2.3.20'),
        '3.47 Gradle and AGP with custom KGP': (gradle: '9.3.1', agp: '9.1.0', kgp: '2.4.20'),
        'custom Gradle with 3.47 AGP and KGP': (gradle: '9.4.0', agp: '9.1.0', kgp: '2.4.0'),
        '3.47 Gradle with custom AGP and 3.44 KGP': (gradle: '9.3.1', agp: '9.1.1', kgp: '2.3.20'),
        'Flutter 3.41 AGP 8 template': (gradle: '8.14', agp: '8.11.1', kgp: '2.2.20'),
        'AGP pre-release suffix': (gradle: '9.3.1', agp: '9.1.0-alpha01', kgp: '2.4.0'),
        'variable interpolation': (gradle: '9.3.1', agp: r'$agpVersion', kgp: '2.4.0'),
      };

      for (final MapEntry<String, ({String gradle, String agp, String kgp})> entry
          in cases.entries) {
        final String wrapper = gradleWrapper(entry.value.gradle);
        final String settings = appSettingsKts(agp: entry.value.agp, kgp: entry.value.kgp);
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: wrapper,
          settings: settings,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), wrapper, reason: entry.key);
        expect(settingsFile.readAsStringSync(), settings, reason: entry.key);
      }
    });

    test('skips mirrors, pre-release Gradle zips, query strings, and duplicate URLs', () async {
      const wrappers = <String, String>{
        'mirror URL': 'distributionUrl=https\\://mirror.example.com/gradle/gradle-9.1.0-all.zip\n',
        'Gradle release candidate': 'distributionUrl=https\\://services.gradle.org/distributions/gradle-9.1.0-rc-1-all.zip\n',
        'trailing query string': 'distributionUrl=https\\://services.gradle.org/distributions/gradle-9.1.0-all.zip?token=1\n',
        'duplicate distributionUrl lines':
            'distributionUrl=https\\://services.gradle.org/distributions/gradle-9.1.0-all.zip\n'
            'distributionUrl=https\\://services.gradle.org/distributions/gradle-9.5.0-all.zip\n',
      };

      final String settings = appSettingsKts(agp: '9.0.1', kgp: '2.3.20');
      for (final MapEntry<String, String> entry in wrappers.entries) {
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: entry.value,
          settings: settings,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), entry.value, reason: entry.key);
        expect(settingsFile.readAsStringSync(), settings, reason: entry.key);
      }
    });

    test('skips version catalog aliases and kotlin("android") shorthand', () async {
      const settingsVariants = <String, String>{
        'version catalog AGP': '''
plugins {
    alias(libs.plugins.android.application)
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''',
        'kotlin("android") shorthand': '''
plugins {
    id("com.android.application") version "9.1.0" apply false
    kotlin("android") version "2.4.0" apply false
}
''',
        'extra version catalog KGP alias': '''
plugins {
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    alias(libs.plugins.kotlin.android) apply false
}
''',
        'deferred component com.android.dynamic-feature': '''
plugins {
    id("com.android.application") version "9.1.0" apply false
    id("com.android.dynamic-feature") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''',
        'sibling variable-version com.android.library': '''
plugins {
    id("com.android.application") version "9.1.0" apply false
    id("com.android.library") version agpVersion apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''',
        'extra version catalog AGP library alias': '''
plugins {
    id("com.android.application") version "9.1.0" apply false
    alias(libs.plugins.android.library) apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''',
        'unstarred block comment with camelCase catalog aliases': '''
plugins {
    /*
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    */
    alias(libs.plugins.androidApplication)
    alias(libs.plugins.kotlinAndroid)
}
''',
      };

      final String wrapper = gradleWrapper('9.3.1');
      for (final MapEntry<String, String> entry in settingsVariants.entries) {
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: wrapper,
          settings: entry.value,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), wrapper, reason: entry.key);
        expect(settingsFile.readAsStringSync(), entry.value, reason: entry.key);
      }
    });

    test('ignores line comments, inline block comments, and starred block comments', () async {
      const settings = '''
plugins {
    // id("com.android.application") version "9.0.1" apply false
    /* id("org.jetbrains.kotlin.android") version "2.3.20" apply false */
    /*
     * id("com.android.application") version "9.0.1" apply false
     * id("org.jetbrains.kotlin.android") version "2.3.20" apply false
     */
    id("com.android.application") version "9.1.0" apply false // active AGP
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''';
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: gradleWrapper('9.3.1'),
        settings: settings,
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(project.android, logger).migrate();

      expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
      expect(settingsFile.readAsStringSync(), '''
plugins {
    // id("com.android.application") version "9.0.1" apply false
    /* id("org.jetbrains.kotlin.android") version "2.3.20" apply false */
    /*
     * id("com.android.application") version "9.0.1" apply false
     * id("org.jetbrains.kotlin.android") version "2.3.20" apply false
     */
    id("com.android.application") version "$templateAndroidGradlePluginVersion" apply false // active AGP
    id("org.jetbrains.kotlin.android") version "$templateKotlinGradlePluginVersion" apply false
}
''');
    });

    test(
      'bails out safely on duplicate plugin declarations including unstarred block comments',
      () async {
        const settings = '''
plugins {
    /*
    id("com.android.application") version "9.1.0" apply false
    */
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}
''';
        final String wrapper = gradleWrapper('9.3.1');
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: wrapper,
          settings: settings,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), wrapper);
        expect(settingsFile.readAsStringSync(), settings);
        expect(logger.traceText, contains('multiple AGP or KGP'));
      },
    );

    test('honors opt-out flags and distributionSha256Sum atomically across both files', () async {
      final String baseWrapper = gradleWrapper('9.1.0');
      final String baseSettings = appSettingsKts(agp: '9.0.1', kgp: '2.3.20');

      final cases = <String, ({String wrapper, String settings})>{
        'Gradle wrapper opt-out flag': (
          wrapper: '$baseWrapper# $gradleWrapperUpgradeOptOutFlag\n',
          settings: baseSettings,
        ),
        'settings opt-out flag': (
          wrapper: baseWrapper,
          settings: '// $pluginVersionOptOutFlag\n$baseSettings',
        ),
        'distributionSha256Sum with =': (
          wrapper: '${baseWrapper}distributionSha256Sum=abc123\n',
          settings: baseSettings,
        ),
        'distributionSha256Sum with :': (
          wrapper: '${baseWrapper}distributionSha256Sum: abc123\n',
          settings: baseSettings,
        ),
      };

      for (final MapEntry<String, ({String wrapper, String settings})> entry in cases.entries) {
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: entry.value.wrapper,
          settings: entry.value.settings,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), entry.value.wrapper, reason: entry.key);
        expect(settingsFile.readAsStringSync(), entry.value.settings, reason: entry.key);
      }
    });

    group('builtInKotlin handling', () {
      test('skips 3.47 template when android.builtInKotlin=true (with or without KGP)', () async {
        final String wrapper = gradleWrapper('9.3.1');
        for (final kgp in <String?>['2.4.0', null]) {
          final String settings = appSettingsKts(agp: '9.1.0', kgp: kgp);
          final (
            :File wrapperFile,
            :File settingsFile,
            gradlePropertiesFile: _,
          ) = writeProjectFiles(
            wrapper: wrapper,
            settings: settings,
            gradleProperties: gradlePropertiesContent(builtInKotlin: true),
          );

          await TemplateDependencyVersionMigration(project.android, logger).migrate();

          expect(wrapperFile.readAsStringSync(), wrapper);
          expect(settingsFile.readAsStringSync(), settings);
        }
      });

      test('skips 3.47 template when gradle.properties omits android.builtInKotlin (AGP 9 default is true)', () async {
        final String wrapper = gradleWrapper('9.3.1');
        final String settings = appSettingsKts(agp: '9.1.0', kgp: '2.4.0');
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: wrapper,
          settings: settings,
          gradleProperties: gradlePropertiesContent(builtInKotlin: null),
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), wrapper);
        expect(settingsFile.readAsStringSync(), settings);
      });

      test('uses the last uncommented android.builtInKotlin entry in gradle.properties', () async {
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: gradleWrapper('9.3.1'),
          settings: appSettingsKts(agp: '9.1.0', kgp: '2.4.0'),
          gradleProperties:
              'android.builtInKotlin=true\n'
              'android.builtInKotlin = false\n'
              '# android.builtInKotlin=true\n',
        );

        await TemplateDependencyVersionMigration(project.android, logger).migrate();

        expect(wrapperFile.readAsStringSync(), gradleWrapper(templateDefaultGradleVersion));
        expect(
          settingsFile.readAsStringSync(),
          appSettingsKts(
            agp: templateAndroidGradlePluginVersion,
            kgp: templateKotlinGradlePluginVersion,
          ),
        );
      });

      test(
        'upgrades future built-in Kotlin templates (kgp: null) when builtInKotlin is enabled',
        () async {
          const TemplateDependencyVersions oldBuiltIn = (
            flutterRelease: 'future-old',
            gradle: '9.3.1',
            agp: '9.1.0',
            kgp: null,
          );
          const TemplateDependencyVersions newBuiltIn = (
            flutterRelease: 'future-new',
            gradle: '9.5.0',
            agp: '9.3.1',
            kgp: null,
          );
          final (
            :File wrapperFile,
            :File settingsFile,
            gradlePropertiesFile: _,
          ) = writeProjectFiles(
            wrapper: gradleWrapper('9.3.1'),
            settings: appSettingsKts(agp: '9.1.0'),
            gradleProperties: gradlePropertiesContent(builtInKotlin: true),
          );

          await TemplateDependencyVersionMigration(
            project.android,
            logger,
            historicalVersions: const <TemplateDependencyVersions>[oldBuiltIn],
            targetVersions: newBuiltIn,
          ).migrate();

          expect(wrapperFile.readAsStringSync(), gradleWrapper('9.5.0'));
          expect(settingsFile.readAsStringSync(), appSettingsKts(agp: '9.3.1'));
          expect(logger.statusText, contains('Gradle 9.3.1 -> 9.5.0, AGP 9.1.0 -> 9.3.1'));
          expect(logger.statusText, isNot(contains('KGP')));
        },
      );

      test('never migrates across standalone KGP and built-in Kotlin', () async {
        const TemplateDependencyVersions targetBuiltIn = (
          flutterRelease: 'future-builtin',
          gradle: '9.5.0',
          agp: '9.3.1',
          kgp: null,
        );
        final String wrapper = gradleWrapper('9.3.1');
        final String settings = appSettingsKts(agp: '9.1.0', kgp: '2.4.0');
        final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
          wrapper: wrapper,
          settings: settings,
          gradleProperties: gradlePropertiesContent(),
        );

        await TemplateDependencyVersionMigration(
          project.android,
          logger,
          targetVersions: targetBuiltIn,
        ).migrate();

        expect(wrapperFile.readAsStringSync(), wrapper);
        expect(settingsFile.readAsStringSync(), settings);
      });
    });

    test('only writes settings when Gradle already matches target', () async {
      const TemplateDependencyVersions sameGradleEntry = (
        flutterRelease: 'same-gradle',
        gradle: templateDefaultGradleVersion,
        agp: '9.1.0',
        kgp: '2.4.0',
      );
      final String wrapper = gradleWrapper(templateDefaultGradleVersion);
      final (:File wrapperFile, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        wrapper: wrapper,
        settings: appSettingsKts(agp: '9.1.0', kgp: '2.4.0'),
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(
        project.android,
        logger,
        historicalVersions: const <TemplateDependencyVersions>[sameGradleEntry],
      ).migrate();

      expect(wrapperFile.readAsStringSync(), wrapper);
      expect(
        settingsFile.readAsStringSync(),
        appSettingsKts(
          agp: templateAndroidGradlePluginVersion,
          kgp: templateKotlinGradlePluginVersion,
        ),
      );
      expect(logger.statusText, isNot(contains('Gradle ')));
      expect(logger.statusText, contains('AGP 9.1.0 -> $templateAndroidGradlePluginVersion'));
    });

    test('skips cleanly when wrapper or settings file is missing', () async {
      final String settings = appSettingsKts(agp: '9.1.0', kgp: '2.4.0');
      final (wrapperFile: _, :File settingsFile, gradlePropertiesFile: _) = writeProjectFiles(
        settings: settings,
        gradleProperties: gradlePropertiesContent(),
      );

      await TemplateDependencyVersionMigration(project.android, logger).migrate();
      expect(settingsFile.readAsStringSync(), settings);
      expect(logger.statusText, isEmpty);
    });

    test('rolls back gradle-wrapper.properties if writing settings fails', () async {
      var failSettingsWrite = false;
      var wrapperWrites = 0;
      final fs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          if (!failSettingsWrite || operation != FileSystemOp.write) {
            return;
          }
          if (context.endsWith('gradle-wrapper.properties')) {
            wrapperWrites++;
          } else if (context.endsWith('settings.gradle.kts')) {
            throw const FileSystemException('read-only settings');
          }
        },
      );
      final FlutterProject rollbackProject = FlutterProject.fromDirectoryTest(fs.currentDirectory);
      final String originalWrapper = gradleWrapper('9.1.0');
      final String originalSettings = appSettingsKts(agp: '9.0.1', kgp: '2.3.20');
      final File rbWrapper = fs.file('android/gradle/wrapper/gradle-wrapper.properties')
        ..createSync(recursive: true)
        ..writeAsStringSync(originalWrapper);
      fs.file('android/settings.gradle.kts')
        ..createSync(recursive: true)
        ..writeAsStringSync(originalSettings);
      fs.file('android/gradle.properties')
        ..createSync(recursive: true)
        ..writeAsStringSync(gradlePropertiesContent());

      failSettingsWrite = true;
      await TemplateDependencyVersionMigration(rollbackProject.android, logger).migrate();

      // One write for the upgrade, plus one write restoring the original contents.
      expect(wrapperWrites, 2);
      expect(rbWrapper.readAsStringSync(), originalWrapper);
      expect(logger.errorText, contains('settings.gradle.kts'));
      expect(logger.statusText, isEmpty);
    });

    test(
      'skips when target would cross major versions, downgrade, or become incompatible',
      () async {
        // Base on Flutter 3.47 (9.3.1 / 9.1.0 / 2.4.0) so a KGP-only downgrade
        // to (9.5.0 / 9.1.0 / 2.3.20) passes Gradle/AGP/KGP compatibility
        // checks and is rejected solely by the no-downgrade guard.
        const targets = <String, TemplateDependencyVersions>{
          'cross major version': (
            flutterRelease: 'agp10',
            gradle: '10.0.0',
            agp: '10.0.0',
            kgp: '2.4.20',
          ),
          'downgrade KGP': (
            flutterRelease: 'downgrade-kgp',
            gradle: '9.5.0',
            agp: '9.1.0',
            kgp: '2.3.20',
          ),
          'target AGP requires newer Gradle than target Gradle': (
            flutterRelease: 'incompatible-gradle',
            gradle: '9.3.1',
            agp: '9.3.1',
            kgp: '2.4.20',
          ),
          'target AGP incompatible with target KGP': (
            flutterRelease: 'incompatible-kgp',
            gradle: '9.5.0',
            agp: '9.3.1',
            kgp: '2.4.0',
          ),
        };
        final String wrapper = gradleWrapper('9.3.1');
        final String settings = appSettingsKts(agp: '9.1.0', kgp: '2.4.0');

        for (final MapEntry<String, TemplateDependencyVersions> entry in targets.entries) {
          final (
            :File wrapperFile,
            :File settingsFile,
            gradlePropertiesFile: _,
          ) = writeProjectFiles(
            wrapper: wrapper,
            settings: settings,
            gradleProperties: gradlePropertiesContent(),
          );

          await TemplateDependencyVersionMigration(
            project.android,
            logger,
            targetVersions: entry.value,
          ).migrate();

          expect(wrapperFile.readAsStringSync(), wrapper, reason: entry.key);
          expect(settingsFile.readAsStringSync(), settings, reason: entry.key);
        }
      },
    );

    test(
      'constants stay in sync with DependencyVersionChecker.kt and devicelab smoke tests',
      () async {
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

        // Target template constants from gradle_utils.dart must match warn*Version.
        expect(currentTemplateDependencyVersions.gradle, templateDefaultGradleVersion);
        expect(currentTemplateDependencyVersions.agp, templateAndroidGradlePluginVersion);
        expect(currentTemplateDependencyVersions.kgp, templateKotlinGradlePluginVersion);
        expect(templateDefaultGradleVersion, versionOf('warnGradleVersion'));
        expect(templateAndroidGradlePluginVersion, versionOf('warnAGPVersion'));
        expect(templateAndroidGradlePluginVersionForModule, versionOf('warnAGPVersion'));
        expect(templateKotlinGradlePluginVersion, versionOf('warnKGPVersion'));

        // Error minimum constants in gradle_utils.dart must match error*Version.
        expect(errorGradleMinVersion, versionOf('errorGradleVersion'));
        expect(errorAgpMinVersion, versionOf('errorAGPVersion'));
        expect(errorKgpMinVersion, versionOf('errorKGPVersion'));

        // Historical release tuples must stay in the current major series, in
        // ascending release order, strictly below the current template target.
        expect(historicalTemplateDependencyVersions, isNotEmpty);
        final Version targetGradle = Version.parse(currentTemplateDependencyVersions.gradle)!;
        final Version targetAgp = Version.parse(currentTemplateDependencyVersions.agp)!;
        final Version? targetKgp = currentTemplateDependencyVersions.kgp == null
            ? null
            : Version.parse(currentTemplateDependencyVersions.kgp)!;
        for (var i = 0; i < historicalTemplateDependencyVersions.length; i++) {
          final TemplateDependencyVersions entry = historicalTemplateDependencyVersions[i];
          final Version g = Version.parse(entry.gradle)!;
          final Version a = Version.parse(entry.agp)!;
          final Version? k = entry.kgp == null ? null : Version.parse(entry.kgp)!;
          expect(g.major, targetGradle.major, reason: '${entry.flutterRelease} Gradle major');
          expect(a.major, targetAgp.major, reason: '${entry.flutterRelease} AGP major');
          expect(g, lessThanOrEqualTo(targetGradle));
          expect(a, lessThanOrEqualTo(targetAgp));
          if (k != null && targetKgp != null) {
            expect(k.major, targetKgp.major, reason: '${entry.flutterRelease} KGP major');
            expect(k, lessThanOrEqualTo(targetKgp));
          }
          expect(
            g < targetGradle || a < targetAgp || (k != null && targetKgp != null && k < targetKgp),
            isTrue,
            reason: '${entry.flutterRelease} must be older than current template versions',
          );
          if (i > 0) {
            final TemplateDependencyVersions prev = historicalTemplateDependencyVersions[i - 1];
            expect(g, greaterThanOrEqualTo(Version.parse(prev.gradle)!));
            expect(a, greaterThanOrEqualTo(Version.parse(prev.agp)!));
            if (k != null && prev.kgp != null) {
              expect(k, greaterThanOrEqualTo(Version.parse(prev.kgp)!));
            }
          }
        }

        // Keep the hardcoded opt-out flags in the devicelab dependency smoke
        // tests in sync so they test pinned version tuples instead of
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
