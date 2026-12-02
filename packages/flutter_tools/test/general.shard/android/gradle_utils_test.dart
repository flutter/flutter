// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:archive/archive.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/base/common.dart' show ToolExit;
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/base/version_range.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/project.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  group('injectGradleWrapperIfNeeded', () {
    late FileSystem fileSystem;
    late Directory gradleWrapperDirectory;
    late GradleUtils gradleUtils;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      gradleWrapperDirectory = fileSystem.directory('bin/cache/artifacts/gradle_wrapper');
      gradleWrapperDirectory.createSync(recursive: true);
      gradleWrapperDirectory.childFile('gradlew').writeAsStringSync('irrelevant');
      gradleWrapperDirectory
          .childDirectory('gradle')
          .childDirectory('wrapper')
          .createSync(recursive: true);
      gradleWrapperDirectory
          .childDirectory('gradle')
          .childDirectory('wrapper')
          .childFile('gradle-wrapper.jar')
          .writeAsStringSync('irrelevant');
      gradleUtils = GradleUtils(
        cache: Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem),
        platform: FakePlatform(environment: <String, String>{}),
        logger: BufferLogger.test(),
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );
    });

    test('injects the wrapper when all files are missing', () {
      final Directory sampleAppAndroid = fileSystem.directory('/sample-app/android');
      sampleAppAndroid.createSync(recursive: true);

      gradleUtils.injectGradleWrapperIfNeeded(sampleAppAndroid);

      expect(sampleAppAndroid.childFile('gradlew').existsSync(), isTrue);

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.jar')
            .existsSync(),
        isTrue,
      );

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.properties')
            .existsSync(),
        isTrue,
      );

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.properties')
            .readAsStringSync(),
        'distributionBase=GRADLE_USER_HOME\n'
        'distributionPath=wrapper/dists\n'
        'zipStoreBase=GRADLE_USER_HOME\n'
        'zipStorePath=wrapper/dists\n'
        'distributionUrl=https\\://services.gradle.org/distributions/gradle-$templateDefaultGradleVersion-all.zip\n',
      );
    });

    test('injects the wrapper when some files are missing', () {
      final Directory sampleAppAndroid = fileSystem.directory('/sample-app/android');
      sampleAppAndroid.createSync(recursive: true);

      // There's an existing gradlew
      sampleAppAndroid.childFile('gradlew').writeAsStringSync('existing gradlew');

      gradleUtils.injectGradleWrapperIfNeeded(sampleAppAndroid);

      expect(sampleAppAndroid.childFile('gradlew').existsSync(), isTrue);
      expect(sampleAppAndroid.childFile('gradlew').readAsStringSync(), equals('existing gradlew'));

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.jar')
            .existsSync(),
        isTrue,
      );

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.properties')
            .existsSync(),
        isTrue,
      );

      expect(
        sampleAppAndroid
            .childDirectory('gradle')
            .childDirectory('wrapper')
            .childFile('gradle-wrapper.properties')
            .readAsStringSync(),
        'distributionBase=GRADLE_USER_HOME\n'
        'distributionPath=wrapper/dists\n'
        'zipStoreBase=GRADLE_USER_HOME\n'
        'zipStorePath=wrapper/dists\n'
        'distributionUrl=https\\://services.gradle.org/distributions/gradle-$templateDefaultGradleVersion-all.zip\n',
      );
    });

    test('injects the wrapper and the Gradle version is derived from the AGP version', () {
      const testCases = <String, String>{
        // AGP version : Gradle version
        '1.0.0': '2.3',
        '3.3.1': '4.10.2',
        '3.0.0': '4.1',
        '3.0.5': '4.1',
        '3.0.9': '4.1',
        '3.1.0': '4.4',
        '3.2.0': '4.6',
        '3.3.0': '4.10.2',
        '3.4.0': '5.6.2',
        '3.5.0': '5.6.2',
        '4.0.0': '6.7',
        '4.0.5': '6.7',
        '4.1.0': '6.7',
      };

      for (final MapEntry<String, String> entry in testCases.entries) {
        final Directory sampleAppAndroid = fileSystem.systemTempDirectory.createTempSync(
          'flutter_android.',
        );
        sampleAppAndroid.childFile('build.gradle').writeAsStringSync('''
  buildscript {
      dependencies {
          classpath 'com.android.tools.build:gradle:${entry.key}'
      }
  }
  ''');
        gradleUtils.injectGradleWrapperIfNeeded(sampleAppAndroid);

        expect(sampleAppAndroid.childFile('gradlew').existsSync(), isTrue);

        expect(
          sampleAppAndroid
              .childDirectory('gradle')
              .childDirectory('wrapper')
              .childFile('gradle-wrapper.jar')
              .existsSync(),
          isTrue,
        );

        expect(
          sampleAppAndroid
              .childDirectory('gradle')
              .childDirectory('wrapper')
              .childFile('gradle-wrapper.properties')
              .existsSync(),
          isTrue,
        );

        expect(
          sampleAppAndroid
              .childDirectory('gradle')
              .childDirectory('wrapper')
              .childFile('gradle-wrapper.properties')
              .readAsStringSync(),
          'distributionBase=GRADLE_USER_HOME\n'
          'distributionPath=wrapper/dists\n'
          'zipStoreBase=GRADLE_USER_HOME\n'
          'zipStorePath=wrapper/dists\n'
          'distributionUrl=https\\://services.gradle.org/distributions/gradle-${entry.value}-all.zip\n',
        );
      }
    });

    test('returns the gradlew path', () {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('gradlew').createSync();
      androidDirectory.childFile('gradlew.bat').createSync();
      androidDirectory.childFile('gradle.properties').createSync();

      final FlutterProject flutterProject = FlutterProjectFactory(
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
        config: FakeConfig(),
      ).fromDirectory(fileSystem.currentDirectory);

      expect(gradleUtils.getExecutable(flutterProject), androidDirectory.childFile('gradlew').path);
    });
    test('getGradleFileName for notWindows', () {
      expect(getGradlewFileName(notWindowsPlatform), 'gradlew');
    });
    test('getGradleFileName for windows', () {
      expect(getGradlewFileName(windowsPlatform), 'gradlew.bat');
    });

    test('returns the gradle properties file', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final Directory wrapperDirectory =
          androidDirectory
              .childDirectory(gradleDirectoryName)
              .childDirectory(gradleWrapperDirectoryName)
            ..createSync(recursive: true);
      final File expectedFile = await wrapperDirectory
          .childFile(gradleWrapperPropertiesFilename)
          .create();
      final File gradleWrapperFile = getGradleWrapperFile(androidDirectory);
      expect(gradleWrapperFile.path, expectedFile.path);
    });

    test('returns the gradle wrapper version', () async {
      const expectedVersion = '7.4.2';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final Directory wrapperDirectory =
          androidDirectory.childDirectory('gradle').childDirectory('wrapper')
            ..createSync(recursive: true);
      wrapperDirectory.childFile('gradle-wrapper.properties').writeAsStringSync('''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https\\://services.gradle.org/distributions/gradle-$expectedVersion-all.zip
''');

      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), FakeProcessManager.empty()),
        expectedVersion,
      );
    });

    test('ignores gradle comments', () async {
      const expectedVersion = '7.4.2';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final Directory wrapperDirectory =
          androidDirectory.childDirectory('gradle').childDirectory('wrapper')
            ..createSync(recursive: true);
      wrapperDirectory.childFile('gradle-wrapper.properties').writeAsStringSync('''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
# distributionUrl=https\\://services.gradle.org/distributions/gradle-8.0.2-all.zip
distributionUrl=https\\://services.gradle.org/distributions/gradle-$expectedVersion-all.zip
# distributionUrl=https\\://services.gradle.org/distributions/gradle-8.0.2-all.zip
''');

      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), FakeProcessManager.empty()),
        expectedVersion,
      );
    });

    test('returns gradlew version, whitespace, location', () async {
      const expectedVersion = '7.4.2';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final Directory wrapperDirectory =
          androidDirectory.childDirectory('gradle').childDirectory('wrapper')
            ..createSync(recursive: true);
      // Distribution url is not the last line.
      // Whitespace around distribution url.
      wrapperDirectory.childFile('gradle-wrapper.properties').writeAsStringSync('''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl = https\\://services.gradle.org/distributions/gradle-$expectedVersion-all.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
''');

      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), FakeProcessManager.empty()),
        expectedVersion,
      );
    });

    test('does not crash on hypothetical new format', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final Directory wrapperDirectory =
          androidDirectory.childDirectory('gradle').childDirectory('wrapper')
            ..createSync(recursive: true);
      // Distribution url is not the last line.
      // Whitespace around distribution url.
      wrapperDirectory
          .childFile('gradle-wrapper.properties')
          .writeAsStringSync(
            r'distributionUrl=https\://services.gradle.org/distributions/gradle_7.4.2_all.zip',
          );

      // FakeProcessManager.any is used here and not in other getGradleVersion
      // tests because this test does not care about process fallback logic.
      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), FakeProcessManager.any()),
        isNull,
      );
    });

    test('returns the installed gradle version', () async {
      const expectedVersion = '7.4.2';
      const gradleOutput =
          '''

------------------------------------------------------------
Gradle $expectedVersion
------------------------------------------------------------

Build time:   2022-03-31 15:25:29 UTC
Revision:     540473b8118064efcc264694cbcaa4b677f61041

Kotlin:       1.5.31
Groovy:       3.0.9
Ant:          Apache Ant(TM) version 1.10.11 compiled on July 10 2021
JVM:          11.0.18 (Azul Systems, Inc. 11.0.18+10-LTS)
OS:           Mac OS X 13.2.1 aarch64
''';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final ProcessManager processManager = FakeProcessManager.empty()
        ..addCommand(
          const FakeCommand(command: <String>['gradle', gradleVersionsFlag], stdout: gradleOutput),
        );

      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), processManager),
        expectedVersion,
      );
    });

    test('returns the installed gradle with whitespace formatting', () async {
      const expectedVersion = '7.4.2';
      const gradleOutput = 'Gradle   $expectedVersion';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      final ProcessManager processManager = FakeProcessManager.empty()
        ..addCommand(
          const FakeCommand(command: <String>['gradle', gradleVersionsFlag], stdout: gradleOutput),
        );

      expect(
        await getGradleVersion(androidDirectory, BufferLogger.test(), processManager),
        expectedVersion,
      );
    });

    test('returns the AGP version when set in Groovy build file as classpath with single quotes and commented line', () async {
      const expectedVersion = '7.3.0';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        // Decoy value to ensure we ignore commented out lines.
        // classpath 'com.android.tools.build:gradle:1.1.1'
        classpath 'com.android.tools.build:gradle:$expectedVersion'
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test('returns the AGP version when set in Kotlin build file as classpath', () async {
      const expectedVersion = '7.3.0';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:$expectedVersion")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test(
      'returns the AGP version when set in Groovy build file as compileOnly with double quotes',
      () async {
        const expectedVersion = '7.1.0';
        final Directory androidDirectory = fileSystem.directory('/android')..createSync();
        androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
dependencies {
    // compileOnly "com.android.tools.build:gradle:0.1.0" // Decoy version
    compileOnly "com.android.tools.build:gradle:$expectedVersion"
}
''');

        expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
      },
    );
    test('returns the AGP version when set in Kotlin build file as compileOnly', () async {
      const expectedVersion = '7.1.0';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
dependencies {
    // compileOnly("com.android.tools.build:gradle:0.0.1") // Decoy version
    compileOnly("com.android.tools.build:gradle:$expectedVersion")
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });
    test('returns the AGP version when set in Groovy build file as plugin', () async {
      const expectedVersion = '6.8';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle').writeAsStringSync('''
plugins {
    id 'com.android.application' version '$expectedVersion' apply false
}
      ''');
      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test('returns the AGP version when set in Kotlin build file as plugin', () async {
      const expectedVersion = '7.2.0';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
plugins {
    id("com.android.application") version "$expectedVersion" apply false
}
      ''');
      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test('returns the AGP version when set in Groovy build file as plugin with comment', () async {
      const expectedVersion = '6.8';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle').writeAsStringSync('''
plugins {
    // id 'com.android.application' version '0.1' apply false // Decoy comment
    id 'com.android.application' version '$expectedVersion' apply false
}
      ''');
      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test('returns the AGP version when set in Kotlin build file as plugin with comment', () async {
      const expectedVersion = '7.2.0';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
plugins {
    // id("com.android.application") version "0.1.0" apply false // Decoy comment
    id("com.android.application") version "$expectedVersion" apply false
}
      ''');
      expect(getAgpVersion(androidDirectory, BufferLogger.test()), expectedVersion);
    });

    test('prefers the AGP version when set in Groovy, ignores Kotlin', () async {
      const versionInGroovy = '7.3.0';
      const versionInKotlin = '7.4.2';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();

      androidDirectory.childFile('build.gradle').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath 'com.android.tools.build:gradle:$versionInGroovy'
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:$versionInKotlin")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), versionInGroovy);
    });

    test('returns null when AGP version not set', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }
    dependencies {
    }
}
allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), null);
    });
    test('returns the AGP version when beta', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle').writeAsStringSync(r'''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath 'com.android.tools.build:gradle:7.3.0-beta03'
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), '7.3.0');
    });

    test('returns the AGP version when in Groovy settings as plugin', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // File must exist and can not have agp defined.
      androidDirectory.childFile('build.gradle').writeAsStringSync(r'');
      androidDirectory.childFile('settings.gradle').writeAsStringSync(r'''
pluginManagement {
    plugins {
        id 'dev.flutter.flutter-gradle-plugin' version '1.0.0' apply false
        id 'dev.flutter.flutter-plugin-loader' version '1.0.0'
        // Decoy value to ensure we ignore commented out lines.
        // id 'com.android.application' version '6.1.0' apply false
        id 'com.android.application' version '8.1.0' apply false
    }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), '8.1.0');
    });

    test('returns the AGP version when in Kotlin settings as plugin', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // File must exist and cannot have agp defined.
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync(r'');
      androidDirectory.childFile('settings.gradle.kts').writeAsStringSync(r'''
pluginManagement {
  plugins {
      id("dev.flutter.flutter-plugin-loader") version "1.0.0"
      // Decoy value to ensure we ignore commented out lines.
      // id("com.android.application") version "6.1.0" apply false /
      id("com.android.application") version "7.5.0" apply false
  }
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), '7.5.0');
    });

    test(
      'returns the AGP version when in Kotlin settings as plugin adversarial commenting',
      () async {
        final Directory androidDirectory = fileSystem.directory('/android')..createSync();
        // File must exist and cannot have agp defined.
        androidDirectory.childFile('build.gradle.kts').writeAsStringSync(r'');
        androidDirectory.childFile('settings.gradle.kts').writeAsStringSync(r'''
pluginManagement {
  plugins {
      id("dev.flutter.flutter-plugin-loader") version "1.0.0"
      // Decoy value to ensure we ignore commented out lines.
      // id("com.android.application") version "6.1.0" apply false /
      id("com.android.application") version "7.5.0" apply false // id("com.android.application") version "6.2.0" apply false
  }
}
''');

        expect(getAgpVersion(androidDirectory, BufferLogger.test()), '7.5.0');
      },
    );
    test('returns null when agp version is misconfigured', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
plugins {
    `java-gradle-plugin`
    `groovy`
}

dependencies {
    // intentional typo
    compileOnl("com.android.tools.build:gradle:7.3.0")
}
''');

      expect(getAgpVersion(androidDirectory, BufferLogger.test()), null);
    });

    group('validates gradle/agp versions', () {
      final testData = <GradleAgpTestData>[
        // Values too new *these need to be updated* when
        // max known gradle and max known agp versions are updated:
        // Newer AGP version supports max gradle version.
        GradleAgpTestData(
          true,
          agpVersion: '9.4',
          gradleVersion: maxKnownAndSupportedGradleVersion,
        ),
        // Newer AGP version does not even meet current gradle version requirements.
        GradleAgpTestData(false, agpVersion: '9.4', gradleVersion: '7.3'),
        // Newer AGP version requires newer gradle version.
        GradleAgpTestData(true, agpVersion: '9.4', gradleVersion: '9.5.0'),

        // Template versions of Gradle/AGP.
        GradleAgpTestData(
          true,
          agpVersion: templateAndroidGradlePluginVersion,
          gradleVersion: templateDefaultGradleVersion,
        ),
        GradleAgpTestData(
          true,
          agpVersion: templateAndroidGradlePluginVersionForModule,
          gradleVersion: templateDefaultGradleVersion,
        ),

        // Minimums as defined in
        // https://developer.android.com/studio/releases/gradle-plugin#updating-gradle
        GradleAgpTestData(true, agpVersion: '9.2', gradleVersion: '9.4.1'),
        // AGP 9.2 fails to apply with "Minimum supported Gradle version is 9.4.1".
        GradleAgpTestData(false, agpVersion: '9.2', gradleVersion: '9.3.1'),
        GradleAgpTestData(true, agpVersion: '9.0', gradleVersion: '9.0.0'),
        GradleAgpTestData(true, agpVersion: '8.13', gradleVersion: '8.13'),
        GradleAgpTestData(true, agpVersion: '8.12', gradleVersion: '8.13'),
        GradleAgpTestData(true, agpVersion: '8.11', gradleVersion: '8.13'),
        GradleAgpTestData(true, agpVersion: '8.10', gradleVersion: '8.11.1'),
        GradleAgpTestData(true, agpVersion: '8.9', gradleVersion: '8.11.1'),
        GradleAgpTestData(true, agpVersion: '8.8', gradleVersion: '8.10.2'),
        GradleAgpTestData(true, agpVersion: '8.7', gradleVersion: '8.9'),
        GradleAgpTestData(true, agpVersion: '8.5', gradleVersion: '8.7'),
        GradleAgpTestData(true, agpVersion: '8.4', gradleVersion: '8.6'),
        GradleAgpTestData(true, agpVersion: '8.3', gradleVersion: '8.4'),
        GradleAgpTestData(true, agpVersion: '8.2', gradleVersion: '8.2'),
        GradleAgpTestData(true, agpVersion: '8.1', gradleVersion: '8.0'),
        GradleAgpTestData(true, agpVersion: '8.0', gradleVersion: '8.0'),
        GradleAgpTestData(true, agpVersion: '7.4', gradleVersion: '7.5'),
        GradleAgpTestData(true, agpVersion: '7.3', gradleVersion: '7.4'),
        GradleAgpTestData(true, agpVersion: '7.2', gradleVersion: '7.3.3'),
        GradleAgpTestData(true, agpVersion: '7.1', gradleVersion: '7.2'),
        GradleAgpTestData(true, agpVersion: '7.0', gradleVersion: '7.0'),
        GradleAgpTestData(true, agpVersion: '4.2.0', gradleVersion: '6.7.1'),
        GradleAgpTestData(true, agpVersion: '4.1.0', gradleVersion: '6.5'),
        GradleAgpTestData(true, agpVersion: '4.0.0', gradleVersion: '6.1.1'),
        GradleAgpTestData(true, agpVersion: '3.6.0', gradleVersion: '5.6.4'),
        GradleAgpTestData(true, agpVersion: '3.5.0', gradleVersion: '5.4.1'),
        GradleAgpTestData(true, agpVersion: '3.4.0', gradleVersion: '5.1.1'),
        GradleAgpTestData(true, agpVersion: '3.3.0', gradleVersion: '4.10.1'),
        // Values too old:
        GradleAgpTestData(false, agpVersion: '3.3.0', gradleVersion: '4.9'),
        GradleAgpTestData(false, agpVersion: '7.3', gradleVersion: '7.2'),
        GradleAgpTestData(false, agpVersion: '3.0.0', gradleVersion: '7.2'),
        // Null values:
        // ignore: avoid_redundant_argument_values
        GradleAgpTestData(false, agpVersion: null, gradleVersion: '7.2'),
        // ignore: avoid_redundant_argument_values
        GradleAgpTestData(false, agpVersion: '3.0.0', gradleVersion: null),
        // ignore: avoid_redundant_argument_values
        GradleAgpTestData(false, agpVersion: null, gradleVersion: null),
        // Middle AGP cases:
        GradleAgpTestData(true, agpVersion: '8.0.1', gradleVersion: '8.0'),
        GradleAgpTestData(true, agpVersion: '7.4.1', gradleVersion: '7.5'),
        GradleAgpTestData(true, agpVersion: '7.3.1', gradleVersion: '7.4'),
        GradleAgpTestData(true, agpVersion: '7.2.1', gradleVersion: '7.3.3'),
        GradleAgpTestData(true, agpVersion: '7.1.1', gradleVersion: '7.2'),
        GradleAgpTestData(true, agpVersion: '7.0.1', gradleVersion: '7.0'),
        GradleAgpTestData(true, agpVersion: '4.2.1', gradleVersion: '6.7.1'),
        GradleAgpTestData(true, agpVersion: '4.1.1', gradleVersion: '6.5'),
        GradleAgpTestData(true, agpVersion: '4.0.1', gradleVersion: '6.1.1'),
        GradleAgpTestData(true, agpVersion: '3.6.1', gradleVersion: '5.6.4'),
        GradleAgpTestData(true, agpVersion: '3.5.1', gradleVersion: '5.4.1'),
        GradleAgpTestData(true, agpVersion: '3.4.1', gradleVersion: '5.1.1'),
        GradleAgpTestData(true, agpVersion: '3.3.1', gradleVersion: '4.10.1'),

        // Higher gradle cases:
        GradleAgpTestData(true, agpVersion: '9.0', gradleVersion: '9.0.0'),
        GradleAgpTestData(true, agpVersion: '8.13', gradleVersion: '8.14'),
        GradleAgpTestData(true, agpVersion: '8.12', gradleVersion: '9.0'),
        GradleAgpTestData(true, agpVersion: '8.11', gradleVersion: '8.14'),
        GradleAgpTestData(true, agpVersion: '8.10', gradleVersion: '8.13'),
        GradleAgpTestData(true, agpVersion: '8.9', gradleVersion: '8.13'),
        GradleAgpTestData(true, agpVersion: '8.8', gradleVersion: '8.11.1'),
        GradleAgpTestData(true, agpVersion: '8.7', gradleVersion: '8.10'),
        GradleAgpTestData(true, agpVersion: '8.5', gradleVersion: '8.8'),
        GradleAgpTestData(true, agpVersion: '8.4', gradleVersion: '8.7'),
        GradleAgpTestData(true, agpVersion: '8.3', gradleVersion: '8.5'),
        GradleAgpTestData(true, agpVersion: '8.2', gradleVersion: '8.3'),
        GradleAgpTestData(true, agpVersion: '8.1', gradleVersion: '8.1'),
        GradleAgpTestData(true, agpVersion: '7.4', gradleVersion: '8.0'),
        GradleAgpTestData(true, agpVersion: '7.3', gradleVersion: '7.5'),
        GradleAgpTestData(true, agpVersion: '7.2', gradleVersion: '7.4'),
        GradleAgpTestData(true, agpVersion: '7.1', gradleVersion: '7.3.3'),
        GradleAgpTestData(true, agpVersion: '7.0', gradleVersion: '7.2'),
        GradleAgpTestData(true, agpVersion: '4.2.0', gradleVersion: '7.0'),
        GradleAgpTestData(true, agpVersion: '4.1.0', gradleVersion: '6.7.1'),
        GradleAgpTestData(true, agpVersion: '4.0.0', gradleVersion: '6.5'),
        GradleAgpTestData(true, agpVersion: '3.6.0', gradleVersion: '6.1.1'),
        GradleAgpTestData(true, agpVersion: '3.5.0', gradleVersion: '5.6.4'),
        GradleAgpTestData(true, agpVersion: '3.4.0', gradleVersion: '5.4.1'),
        GradleAgpTestData(true, agpVersion: '3.3.0', gradleVersion: '5.1.1'),
      ];
      for (final data in testData) {
        test('(gradle, agp): (${data.gradleVersion}, ${data.agpVersion})', () {
          expect(
            validateGradleAndAgp(
              BufferLogger.test(),
              gradleV: data.gradleVersion,
              agpV: data.agpVersion,
            ),
            data.validPair ? isTrue : isFalse,
            reason: 'G: ${data.gradleVersion}, AGP: ${data.agpVersion}',
          );
        });
      }
    });

    FakeCommand createKgpVersionCommand(String kgpV, {String? gradlewPath}) {
      gradlewPath ??= fileSystem
          .directory('/android')
          .childFile(getGradlewFileName(const LocalPlatform()))
          .path;
      return FakeCommand(
        command: <String>[gradlewPath, 'kgpVersion', '-q'],
        stdout:
            '''
    KGP Version: $kgpV
    ''',
      );
    }

    test('returns the KGP fetched from kgpVersion gradle task', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // Three numbered versions.
      const kgpV2 = '1.8.22';
      final processManager2 = FakeProcessManager.list(<FakeCommand>[
        createKgpVersionCommand(kgpV2),
      ]);
      expect(await getKgpVersion(androidDirectory, BufferLogger.test(), processManager2), kgpV2);
      // 2 numbered versions
      const kgpV3 = '1.9';
      final processManager3 = FakeProcessManager.list(<FakeCommand>[
        createKgpVersionCommand(kgpV3),
      ]);
      expect(await getKgpVersion(androidDirectory, BufferLogger.test(), processManager3), kgpV3);
      final processManagerNoGradle = FakeProcessManager.empty();
      processManagerNoGradle.excludedExecutables = <String>{
        androidDirectory.childFile('gradlew').path,
        androidDirectory.childFile('gradlew.bat').path,
      };
      expect(
        await getKgpVersion(androidDirectory, BufferLogger.test(), processManagerNoGradle),
        null,
      );
    });

    test('executes gradlew.bat on Windows to find KGP version', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // File must exist and cannot have kgp defined.
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync(r'');
      const kgpVersion = '2.0.0';
      final platform = FakePlatform(operatingSystem: 'windows');
      final String gradlewPath = androidDirectory.childFile('gradlew.bat').path;
      final processManager = FakeProcessManager.list(<FakeCommand>[
        createKgpVersionCommand(kgpVersion, gradlewPath: gradlewPath),
      ]);
      expect(
        await getKgpVersion(
          androidDirectory,
          BufferLogger.test(),
          processManager,
          platform: platform,
        ),
        kgpVersion,
      );
    });

    test('returns the KGP version when in Kotlin DSL Kotlin settings as plugin', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // File must exist and cannot have kgp defined.
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync(r'');
      androidDirectory.childFile('settings.gradle.kts').writeAsStringSync(r'''
pluginManagement {
  plugins {
      id("dev.flutter.flutter-plugin-loader") version "1.0.0"
      // Decoy value to ensure we ignore commented out lines.
      // id("org.jetbrains.kotlin.android") version "6.1.0" apply false // Decoy comment
      id("org.jetbrains.kotlin.android") version "1.8.22" apply false
  }
}
''');
      final processManager = FakeProcessManager.empty();
      processManager.excludedExecutables = <String>{
        androidDirectory.childFile('gradlew').path,
        androidDirectory.childFile('gradlew.bat').path,
      };

      expect(await getKgpVersion(androidDirectory, BufferLogger.test(), processManager), '1.8.22');
    });

    test('returns the KGP version when in Groovy DSL Kotlin settings as plugin', () async {
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();
      // File must exist and cannot have kgp defined.
      androidDirectory.childFile('build.gradle.kts').writeAsStringSync(r'');
      androidDirectory.childFile('settings.gradle.kts').writeAsStringSync(r'''
pluginManagement {
  plugins {
      id "dev.flutter.flutter-plugin-loader"  version "1.0.0"
      // Decoy value to ensure we ignore commented out lines.
      // id "org.jetbrains.kotlin.android"  version "6.1.0" apply false // Decoy comment
      id "org.jetbrains.kotlin.android" version "1.8.22" apply false
  }
}
''');
      final processManager = FakeProcessManager.empty();
      processManager.excludedExecutables = <String>{
        androidDirectory.childFile('gradlew').path,
        androidDirectory.childFile('gradlew.bat').path,
      };

      expect(await getKgpVersion(androidDirectory, BufferLogger.test(), processManager), '1.8.22');
    });

    group('validates kgp/gradle versions', () {
      final testData = <GradleKgpTestData>[
        // Values too new.
        GradleKgpTestData(true, kgpVersion: '3.0', gradleVersion: '99.99'),

        // Template versions of Gradle/AGP.
        GradleKgpTestData(
          true,
          kgpVersion: templateKotlinGradlePluginVersion,
          gradleVersion: templateDefaultGradleVersion,
        ),

        // Kotlin version at the edge of support window.
        GradleKgpTestData(true, kgpVersion: '2.3.10', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.3.0', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.2.20', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.2.10', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.2.20', gradleVersion: '7.6.3'),
        GradleKgpTestData(true, kgpVersion: '2.2.10', gradleVersion: '7.6.3'),
        GradleKgpTestData(true, kgpVersion: '2.2.0', gradleVersion: '7.6.3'),
        GradleKgpTestData(true, kgpVersion: '2.1.20', gradleVersion: '8.1'),
        GradleKgpTestData(true, kgpVersion: '2.1.10', gradleVersion: '8.3'),
        GradleKgpTestData(true, kgpVersion: '2.0.21', gradleVersion: '7.6.3'),
        GradleKgpTestData(true, kgpVersion: '2.0.20', gradleVersion: '7.6.3'),
        GradleKgpTestData(true, kgpVersion: '2.0', gradleVersion: '8.5'),
        GradleKgpTestData(true, kgpVersion: '1.9.25', gradleVersion: '8.1.1'),
        GradleKgpTestData(true, kgpVersion: '1.9.20', gradleVersion: '6.8.3'),
        GradleKgpTestData(true, kgpVersion: '1.9.10', gradleVersion: '6.8.3'),
        GradleKgpTestData(true, kgpVersion: '1.9.0', gradleVersion: '7.6.0'),
        GradleKgpTestData(true, kgpVersion: '1.8.22', gradleVersion: '7.6.0'),
        GradleKgpTestData(true, kgpVersion: '1.8.20', gradleVersion: '6.8.3'),
        GradleKgpTestData(true, kgpVersion: '1.8.11', gradleVersion: '7.3.3'),
        GradleKgpTestData(true, kgpVersion: '1.8.0', gradleVersion: '7.3.3'),
        GradleKgpTestData(true, kgpVersion: '1.7.22', gradleVersion: '7.1.1'),
        GradleKgpTestData(true, kgpVersion: '1.7.20', gradleVersion: '6.7.1'),
        GradleKgpTestData(true, kgpVersion: '1.7.10', gradleVersion: '7.0.2'),
        GradleKgpTestData(true, kgpVersion: '1.7.0', gradleVersion: '6.7.1'),
        GradleKgpTestData(true, kgpVersion: '1.6.21', gradleVersion: '6.1.1'),
        GradleKgpTestData(true, kgpVersion: '1.6.20', gradleVersion: '7.0.2'),
        // Gradle at the edge of the suppport window.
        GradleKgpTestData(true, kgpVersion: '2.3.20', gradleVersion: '9.1.0'),
        GradleKgpTestData(true, kgpVersion: '2.3.10', gradleVersion: '9.0.1'),
        GradleKgpTestData(true, kgpVersion: '2.3.0', gradleVersion: '9.0.0'),
        GradleKgpTestData(true, kgpVersion: '2.2.20', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.2.10', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.2.0', gradleVersion: '8.14'),
        GradleKgpTestData(true, kgpVersion: '2.1.21', gradleVersion: '8.12.1'),
        GradleKgpTestData(true, kgpVersion: '2.1.20', gradleVersion: '8.11.1'),
        GradleKgpTestData(true, kgpVersion: '2.1.10', gradleVersion: '8.10.2'),
        GradleKgpTestData(true, kgpVersion: '2.1.10', gradleVersion: '8.9'),
        GradleKgpTestData(true, kgpVersion: '2.1.5', gradleVersion: '8.7'),
        GradleKgpTestData(true, kgpVersion: '2.1.0', gradleVersion: '8.7'),
        GradleKgpTestData(true, kgpVersion: '2.0.20', gradleVersion: '8.6'),
        GradleKgpTestData(true, kgpVersion: '2.0.1', gradleVersion: '8.4'),
        GradleKgpTestData(true, kgpVersion: '2.0.0', gradleVersion: '8.2'),
        GradleKgpTestData(true, kgpVersion: '1.9.25', gradleVersion: '8.0'),
        GradleKgpTestData(true, kgpVersion: '1.9.10', gradleVersion: '7.6.0'),
        GradleKgpTestData(true, kgpVersion: '1.9.7', gradleVersion: '7.5'),
        GradleKgpTestData(true, kgpVersion: '1.8.21', gradleVersion: '7.4'),
        GradleKgpTestData(true, kgpVersion: '1.9.0', gradleVersion: '7.3.3'),
        GradleKgpTestData(true, kgpVersion: '1.8.0', gradleVersion: '7.2'),
        GradleKgpTestData(true, kgpVersion: '1.7.0', gradleVersion: '7.0'),
        GradleKgpTestData(true, kgpVersion: '2.0.21', gradleVersion: '7.0'),
        GradleKgpTestData(true, kgpVersion: '1.7.22', gradleVersion: '6.7.1'),
        GradleKgpTestData(true, kgpVersion: '1.6.21', gradleVersion: '6.7.1'),
        GradleKgpTestData(true, kgpVersion: '1.6.21', gradleVersion: '6.5'),
        // Kotlin newer than max known.
        GradleKgpTestData(true, kgpVersion: '2.3.29', gradleVersion: '8.12.1'),
        // Kotlin too new for gradle version.
        GradleKgpTestData(false, kgpVersion: '2.3.10', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.3.0', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.2.20', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.2.10', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.2.0', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.1.20', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.1.0', gradleVersion: '7.6.2'),
        GradleKgpTestData(false, kgpVersion: '2.0.20', gradleVersion: '6.8.2'),
        GradleKgpTestData(false, kgpVersion: '1.9.0', gradleVersion: '6.8.2'),
        GradleKgpTestData(false, kgpVersion: '1.8.0', gradleVersion: '6.8.2'),
        GradleKgpTestData(false, kgpVersion: '1.7.22', gradleVersion: '6.7.0'),
        GradleKgpTestData(false, kgpVersion: '1.7.0', gradleVersion: '6.1.1'),
        // Kotlin too old for gradle version.
        GradleKgpTestData(false, kgpVersion: '2.1.10', gradleVersion: '8.11.1'),
        GradleKgpTestData(false, kgpVersion: '2.1.0', gradleVersion: '8.11'),
        GradleKgpTestData(false, kgpVersion: '2.0.0', gradleVersion: '8.6'),
        GradleKgpTestData(false, kgpVersion: '1.9.20', gradleVersion: '8.2'),
        GradleKgpTestData(false, kgpVersion: '1.9.0', gradleVersion: '7.7'),
        GradleKgpTestData(false, kgpVersion: '1.8.20', gradleVersion: '7.7'),
        GradleKgpTestData(false, kgpVersion: '1.8.0', gradleVersion: '7.4'),
        GradleKgpTestData(false, kgpVersion: '1.7.20', gradleVersion: '7.2'),
        GradleKgpTestData(false, kgpVersion: '1.7.0', gradleVersion: '7.0.3'),
        GradleKgpTestData(false, kgpVersion: '1.6.20', gradleVersion: '7.0.3'),
        // Kotlin older than oldest supported.
        GradleKgpTestData(false, kgpVersion: '1.6.19', gradleVersion: '7.0.3'),
        // Gradle older than oldest supported.
        GradleKgpTestData(false, kgpVersion: '1.6.20', gradleVersion: '4.10'),
        // Null values:
        // ignore: avoid_redundant_argument_values
        GradleKgpTestData(false, kgpVersion: null, gradleVersion: '7.2'),
        // ignore: avoid_redundant_argument_values
        GradleKgpTestData(false, kgpVersion: '2.1', gradleVersion: null),
        // ignore: avoid_redundant_argument_values
        GradleKgpTestData(false, kgpVersion: '', gradleVersion: ''),
        // ignore: avoid_redundant_argument_values
        GradleKgpTestData(false, kgpVersion: null, gradleVersion: null),
      ];
      for (final data in testData) {
        test('(KGP, Gradle): (${data.kgpVersion}, ${data.gradleVersion})', () {
          expect(
            validateGradleAndKGP(
              BufferLogger.test(),
              gradleV: data.gradleVersion,
              kgpV: data.kgpVersion,
            ),
            data.validPair ? isTrue : isFalse,
            reason: 'KGP: ${data.kgpVersion}, G: ${data.gradleVersion}',
          );
        });
      }
    });

    group('validates KGP/AGP versions', () {
      final testData = <KgpAgpTestData>[
        // Values too new.
        KgpAgpTestData(true, kgpVersion: '3.0', agpVersion: '99.99'),

        // Template versions of Gradle/AGP.
        KgpAgpTestData(
          true,
          kgpVersion: templateKotlinGradlePluginVersion,
          agpVersion: templateAndroidGradlePluginVersion,
        ),

        // Kotlin version at the edge of support window.
        KgpAgpTestData(true, kgpVersion: '2.3.20', agpVersion: '9.0.1'),
        KgpAgpTestData(true, kgpVersion: '2.3.10', agpVersion: '9.0.0'),
        KgpAgpTestData(true, kgpVersion: '2.3.0', agpVersion: '8.13.0'),
        KgpAgpTestData(true, kgpVersion: '2.3.0', agpVersion: '8.2.2'),
        KgpAgpTestData(true, kgpVersion: '2.2.20', agpVersion: '8.11.1'),
        KgpAgpTestData(true, kgpVersion: '2.2.20', agpVersion: '7.3.1'),
        KgpAgpTestData(true, kgpVersion: '2.2.0', agpVersion: '8.10.0'),
        KgpAgpTestData(true, kgpVersion: '2.1.21', agpVersion: '7.3.1'),
        KgpAgpTestData(true, kgpVersion: '2.1.20', agpVersion: '8.7.2'),
        KgpAgpTestData(true, kgpVersion: '2.1.20', agpVersion: '7.3.1'),
        // AGP Versions not "fully supported" by kotlin
        KgpAgpTestData(true, kgpVersion: '2.3.10', agpVersion: '9.1'),
        // Gradle versions inspired by
        // https://developer.android.com/build/releases/gradle-plugin#expandable-1
        KgpAgpTestData(true, kgpVersion: '2.1.5', agpVersion: '8.7'),
        KgpAgpTestData(true, kgpVersion: '2.1.10', agpVersion: '8.6'),
        KgpAgpTestData(true, kgpVersion: '2.0.21', agpVersion: '8.5'),
        KgpAgpTestData(true, kgpVersion: '2.0.20', agpVersion: '8.4'),
        KgpAgpTestData(true, kgpVersion: '2.0', agpVersion: '8.3.1'),
        KgpAgpTestData(true, kgpVersion: '2.1.5', agpVersion: '8.2'),
        KgpAgpTestData(true, kgpVersion: '1.9.25', agpVersion: '8.1'),
        KgpAgpTestData(true, kgpVersion: '1.9.20', agpVersion: '8.0'),
        KgpAgpTestData(true, kgpVersion: '1.9.10', agpVersion: '7.4'),
        KgpAgpTestData(true, kgpVersion: '1.8.20', agpVersion: '7.4'),
        KgpAgpTestData(true, kgpVersion: '1.8.21', agpVersion: '7.3'),
        KgpAgpTestData(true, kgpVersion: '1.8.11', agpVersion: '7.2.1'),
        KgpAgpTestData(true, kgpVersion: '1.8.0', agpVersion: '7.2.1'),
        KgpAgpTestData(true, kgpVersion: '1.8.0', agpVersion: '7.1'),
        KgpAgpTestData(true, kgpVersion: '1.7.20', agpVersion: '7.0.4'),
        KgpAgpTestData(true, kgpVersion: '1.7.22', agpVersion: '7.0'),
        KgpAgpTestData(true, kgpVersion: '1.8.22', agpVersion: '4.2.0'),
        KgpAgpTestData(true, kgpVersion: '1.6.20', agpVersion: '4.1.0'),
        // Kotlin newer than max known.
        KgpAgpTestData(true, kgpVersion: '2.2.29', agpVersion: '8.7.2'),
        // Kotlin too new for AGP version.
        KgpAgpTestData(false, kgpVersion: '2.2.20', agpVersion: '7.3.0'),
        KgpAgpTestData(false, kgpVersion: '2.2.0', agpVersion: '7.3.0'),
        KgpAgpTestData(false, kgpVersion: '2.1.20', agpVersion: '7.3.0'),
        KgpAgpTestData(false, kgpVersion: '2.1.10', agpVersion: '7.3.0'),
        KgpAgpTestData(false, kgpVersion: '2.0.21', agpVersion: '7.1.2'),
        KgpAgpTestData(false, kgpVersion: '2.0.0', agpVersion: '7.1.2'),
        KgpAgpTestData(false, kgpVersion: '1.9.25', agpVersion: '4.2.1'),
        KgpAgpTestData(false, kgpVersion: '1.8.20', agpVersion: '4.1.2'),
        // Kotlin too old for gradle version.
        KgpAgpTestData(false, kgpVersion: '2.2.20', agpVersion: '8.13'),
        KgpAgpTestData(false, kgpVersion: '2.2.20', agpVersion: '8.12'),
        KgpAgpTestData(false, kgpVersion: '2.0.20', agpVersion: '8.7.2'),
        KgpAgpTestData(false, kgpVersion: '2.0.20', agpVersion: '8.6'),
        KgpAgpTestData(false, kgpVersion: '2.0.0', agpVersion: '8.4'),
        KgpAgpTestData(false, kgpVersion: '1.9.20', agpVersion: '8.2'),
        KgpAgpTestData(false, kgpVersion: '1.9.0', agpVersion: '7.5'),
        KgpAgpTestData(false, kgpVersion: '1.8.20', agpVersion: '7.5'),
        KgpAgpTestData(false, kgpVersion: '1.8.1', agpVersion: '7.3'),
        KgpAgpTestData(false, kgpVersion: '1.7.20', agpVersion: '7.1'),
        KgpAgpTestData(false, kgpVersion: '1.7.0', agpVersion: '7.0.3'),
        KgpAgpTestData(false, kgpVersion: '1.6.19', agpVersion: '7.0.3'),
        // Unknown values.
        KgpAgpTestData(
          false,
          kgpVersion: oldestDocumentedKgpCompatabilityVersion,
          agpVersion: oldestConsideredAgpVersion,
        ),
        // Null values:
        // ignore: avoid_redundant_argument_values
        KgpAgpTestData(false, kgpVersion: null, agpVersion: '7.2'),
        // ignore: avoid_redundant_argument_values
        KgpAgpTestData(false, kgpVersion: '2.1', agpVersion: null),
        // ignore: avoid_redundant_argument_values
        KgpAgpTestData(false, kgpVersion: '', agpVersion: ''),
        // ignore: avoid_redundant_argument_values
        KgpAgpTestData(false, kgpVersion: null, agpVersion: null),
      ];
      for (final data in testData) {
        test('(KGP, AGP): (${data.kgpVersion}, ${data.agpVersion})', () {
          expect(
            validateAgpAndKgp(BufferLogger.test(), agpV: data.agpVersion, kgpV: data.kgpVersion),
            data.validPair ? isTrue : isFalse,
            reason: 'KGP: ${data.kgpVersion}, AGP: ${data.agpVersion}',
          );
        });
      }
    });

    group('Parse gradle version from distribution url', () {
      test('null distribution url returns null version', () {
        expect(parseGradleVersionFromDistributionUrl(null), null);
      });

      test('unparseable format returns null', () {
        const distributionUrl = 'aString';
        expect(parseGradleVersionFromDistributionUrl(distributionUrl), null);
      });

      test("recognizable 'all' format returns correct version", () {
        const distributionUrl =
            r'distributionUrl=https\://services.gradle.org/distributions/gradle-6.7-all.zip';
        expect(parseGradleVersionFromDistributionUrl(distributionUrl), '6.7');
      });

      test("recognizable 'bin' format returns correct version", () {
        const distributionUrl =
            r'distributionUrl=https\://services.gradle.org/distributions/gradle-6.7-bin.zip';
        expect(parseGradleVersionFromDistributionUrl(distributionUrl), '6.7');
      });

      test("recognizable 'rc' format returns correct version", () {
        const distributionUrl =
            r'distributionUrl=https\://services.gradle.org/distributions/gradle-8.1-rc-3-all.zip';
        expect(parseGradleVersionFromDistributionUrl(distributionUrl), '8.1');
      });

      // https://github.com/flutter/flutter/issues/197706
      const urlToVersion = <String, String?>{
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.5.0-all.zip': '9.5.0',
        r'distributionUrl=https\://github.com/gradle/gradle-distributions/releases/download/v9.5.0/gradle-9.5.0-all.zip':
            '9.5.0',
        r'distributionUrl=https\://my-mirror.corp.example/gradle/gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=https\://artifacts.example/repo/gradle-dists/gradle-9.5.0-bin.zip':
            '9.5.0',
        r'distributionUrl=file\:///opt/gradle-dists/gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl = gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=..\gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=https\://proxy.example/gradle-9.5.0-bin.zip?token=abc': '9.5.0',
        r'distributionUrl=https\://proxy.example/gradle-9.5.0-bin.zip#fragment': '9.5.0',
        r'distributionUrl=https\://my-mirror.example/gradle-8.0-bin/gradle-9.5.0-bin.zip': '9.5.0',
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.6-rc-1-bin.zip':
            '9.6',
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.0-milestone-3-bin.zip':
            '9.0',
        r'distributionUrl=https\://services.gradle.org/distributions-snapshots/gradle-9.6-20261201000000+0000-bin.zip':
            '9.6',
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-9.5.0-20261201-all.zip':
            '9.5.0',
        r'distributionUrl=http\://nexus.example/gradle/gradle-bin/7.4/gradle-bin-7.4.zip': '7.4',
        r'distributionUrl=https\://nexus.example/gradle/gradle-bin/6.8.3/gradle-bin-6.8.3-bin.zip':
            '6.8.3',
        r'distributionUrl=https\://nexus.example/gradle/gradle-all-8.14.3.zip': '8.14.3',
        r'distributionUrl=https\://jfrog.example\:443/artifactory/gradle-remote/gradle-9.5.0-bin.zip':
            '9.5.0',
        // Not a Gradle distribution file name: unknown, never a guess.
        r'distributionUrl=https\://my-mirror.example/dists/custom-build.zip': null,
        r'distributionUrl=https\://my-mirror.example/gradle-dists/latest.zip': null,
        r'distributionUrl=https\://my-mirror.example/gradle-8.0-bin/custom.zip': null,
        r'distributionUrl=https\://services.gradle.org/distributions/gradle-${GRADLE_VERSION}-bin.zip':
            null,
        r'distributionUrl=https\://repo.example/nebula-gradle/6.1.7/nebula-gradle-6.1.7-all.zip':
            null,
      };
      for (final MapEntry<String, String?>(key: String url, value: String? version)
          in urlToVersion.entries) {
        test('parses $version from $url', () {
          expect(parseGradleVersionFromDistributionUrl(url), version);
        });
      }
    });

    group('validates java/gradle versions', () {
      final testData = <JavaGradleTestData>[
        // Values too new *these need to be updated* when
        // max supported java and max known gradle versions are updated:
        // Newer tools version does not even meet current gradle version requirements.
        JavaGradleTestData(false, javaVersion: '20', gradleVersion: '7.5'),
        // Newer tools version requires newer gradle version.
        JavaGradleTestData(true, javaVersion: '20', gradleVersion: '8.1'),
        // Max known unsupported Java version.
        JavaGradleTestData(
          true,
          javaVersion: '24',
          gradleVersion: maxKnownAndSupportedGradleVersion,
        ),
        // Minimums as defined in
        // https://docs.gradle.org/current/userguide/compatibility.html#java
        JavaGradleTestData(true, javaVersion: '19', gradleVersion: '7.6'),
        JavaGradleTestData(true, javaVersion: '18', gradleVersion: '7.5'),
        JavaGradleTestData(true, javaVersion: '17', gradleVersion: '7.3'),
        JavaGradleTestData(true, javaVersion: '16', gradleVersion: '7.0'),
        JavaGradleTestData(true, javaVersion: '15', gradleVersion: '6.7'),
        JavaGradleTestData(true, javaVersion: '14', gradleVersion: '6.3'),
        JavaGradleTestData(true, javaVersion: '13', gradleVersion: '6.0'),
        JavaGradleTestData(true, javaVersion: '12', gradleVersion: '5.4'),
        JavaGradleTestData(true, javaVersion: '11', gradleVersion: '5.0'),
        JavaGradleTestData(true, javaVersion: '1.10', gradleVersion: '4.7'),
        JavaGradleTestData(true, javaVersion: '1.9', gradleVersion: '4.3'),
        JavaGradleTestData(true, javaVersion: '1.8', gradleVersion: '2.0'),
        // Gradle too old for Java version.
        JavaGradleTestData(false, javaVersion: '19', gradleVersion: '6.7'),
        JavaGradleTestData(false, javaVersion: '11', gradleVersion: '4.10.1'),
        JavaGradleTestData(false, javaVersion: '1.9', gradleVersion: '4.1'),
        // Null values:
        // ignore: avoid_redundant_argument_values
        JavaGradleTestData(false, javaVersion: null, gradleVersion: '7.2'),
        // ignore: avoid_redundant_argument_values
        JavaGradleTestData(false, javaVersion: '11', gradleVersion: null),
        // ignore: avoid_redundant_argument_values
        JavaGradleTestData(false, javaVersion: null, gradleVersion: null),
        // Middle Java cases:
        // https://www.java.com/releases/
        JavaGradleTestData(true, javaVersion: '19.0.2', gradleVersion: '8.0.2'),
        JavaGradleTestData(true, javaVersion: '19.0.2', gradleVersion: '8.0.0'),
        JavaGradleTestData(true, javaVersion: '18.0.2', gradleVersion: '8.0.2'),
        JavaGradleTestData(true, javaVersion: '17.0.3', gradleVersion: '7.5'),
        JavaGradleTestData(true, javaVersion: '16.0.1', gradleVersion: '7.3'),
        JavaGradleTestData(true, javaVersion: '15.0.2', gradleVersion: '7.3'),
        JavaGradleTestData(true, javaVersion: '14.0.1', gradleVersion: '7.0'),
        JavaGradleTestData(true, javaVersion: '13.0.2', gradleVersion: '6.7'),
        JavaGradleTestData(true, javaVersion: '12.0.2', gradleVersion: '6.3'),
        JavaGradleTestData(true, javaVersion: '11.0.18', gradleVersion: '6.0'),
        // Higher gradle cases:
        JavaGradleTestData(true, javaVersion: '19', gradleVersion: '8.0'),
        JavaGradleTestData(true, javaVersion: '18', gradleVersion: '8.0'),
        JavaGradleTestData(true, javaVersion: '17', gradleVersion: '7.5'),
        JavaGradleTestData(true, javaVersion: '16', gradleVersion: '7.3'),
        JavaGradleTestData(true, javaVersion: '15', gradleVersion: '7.3'),
        JavaGradleTestData(true, javaVersion: '14', gradleVersion: '7.0'),
        JavaGradleTestData(true, javaVersion: '13', gradleVersion: '6.7'),
        JavaGradleTestData(true, javaVersion: '12', gradleVersion: '6.3'),
        JavaGradleTestData(true, javaVersion: '11', gradleVersion: '6.0'),
        JavaGradleTestData(true, javaVersion: '1.10', gradleVersion: '5.4'),
        JavaGradleTestData(true, javaVersion: '1.9', gradleVersion: '5.0'),
        JavaGradleTestData(true, javaVersion: '1.8', gradleVersion: '4.3'),
        // https://github.com/flutter/flutter/issues/175669
        JavaGradleTestData(true, javaVersion: '17.0.15', gradleVersion: '8.13'),
        JavaGradleTestData(true, javaVersion: '21.0.7', gradleVersion: '8.13'),
      ];

      for (final data in testData) {
        test('(Java, gradle): (${data.javaVersion}, ${data.gradleVersion})', () {
          expect(
            validateJavaAndGradle(
              BufferLogger.test(),
              javaVersion: data.javaVersion,
              gradleVersion: data.gradleVersion,
            ),
            data.validPair ? isTrue : isFalse,
            reason: 'J: ${data.javaVersion}, G: ${data.gradleVersion}',
          );
        });
      }
    });
  });

  test('agp versions validation', () {
    final Version? parsedTemplateAndroidGradlePluginVersion = Version.parse(
      templateAndroidGradlePluginVersion,
    );
    final Version? parsedMaxKnownAgpVersionWithFullKotlinSupport = Version.parse(
      maxKnownAgpVersionWithFullKotlinSupport,
    );
    final Version? parsedMaxKnownAndSupportedAgpVersion = Version.parse(
      maxKnownAndSupportedAgpVersion,
    );
    final Version? parsedMaxKnownAgpVersion = Version.parse(maxKnownAgpVersion);

    expect(
      parsedTemplateAndroidGradlePluginVersion! <= parsedMaxKnownAgpVersionWithFullKotlinSupport!,
      isTrue,
      reason:
          'Template AGP version ($parsedTemplateAndroidGradlePluginVersion) '
          'is higher than maxKnownAgpVersionWithFullKotlinSupport ($parsedMaxKnownAgpVersionWithFullKotlinSupport). '
          'Please update the maxKnownAgpVersionWithFullKotlinSupport',
    );
    expect(
      parsedMaxKnownAndSupportedAgpVersion! <= parsedMaxKnownAgpVersion!,
      isTrue,
      reason:
          'maxKnownAndSupportedAgpVersion ($parsedMaxKnownAndSupportedAgpVersion) '
          'is higher than maxKnownAgpVersion ($parsedMaxKnownAgpVersion). '
          'Please update the maxKnownAgpVersion',
    );
    expect(
      parsedMaxKnownAgpVersionWithFullKotlinSupport < parsedMaxKnownAgpVersion,
      isTrue,
      reason:
          'maxKnownAgpVersionWithFullKotlinSupport ($parsedMaxKnownAgpVersionWithFullKotlinSupport) '
          'is higher than or equal to maxKnownAgpVersion ($parsedMaxKnownAgpVersion). '
          'Please update the maxKnownAgpVersion',
    );
  });

  group('getGradleVersionForAndroidPlugin', () {
    late FileSystem fileSystem;
    late Logger testLogger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      testLogger = BufferLogger.test();
    });

    test('prefers build.gradle over build.gradle.kts', () async {
      const versionInGroovy = '4.0.0';
      const versionInKotlin = '7.4.2';
      final Directory androidDirectory = fileSystem.directory('/android')..createSync();

      androidDirectory.childFile('build.gradle').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath 'com.android.tools.build:gradle:$versionInGroovy'
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      androidDirectory.childFile('build.gradle.kts').writeAsStringSync('''
buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:$versionInKotlin")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}
''');

      expect(
        getGradleVersionForAndroidPlugin(androidDirectory, testLogger),
        '6.7', // as per compatibility matrix in gradle_utils.dart
      );
    });
  });

  group('validates java/AGP versions', () {
    final testData = <JavaAgpTestData>[
      // Strictly too old Java versions for known AGP versions.
      JavaAgpTestData(false, javaVersion: '1.6', agpVersion: maxKnownAgpVersion),
      JavaAgpTestData(false, javaVersion: '1.6', agpVersion: maxKnownAndSupportedAgpVersion),
      JavaAgpTestData(false, javaVersion: '1.6', agpVersion: '4.2'),
      // Strictly too old AGP versions.
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '1.0'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '4.1'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '2.3'),
      // Strictly too new Java versions for defined AGP versions.
      JavaAgpTestData(true, javaVersion: '18', agpVersion: '4.2'),
      JavaAgpTestData(true, javaVersion: '11', agpVersion: '4.2.0'),
      JavaAgpTestData(true, javaVersion: '12', agpVersion: '7.0'),
      JavaAgpTestData(true, javaVersion: '13', agpVersion: '7.1.3'),
      JavaAgpTestData(true, javaVersion: '14', agpVersion: '7.2.2'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '7.3'),
      JavaAgpTestData(true, javaVersion: '18', agpVersion: '7.4'),
      JavaAgpTestData(true, javaVersion: '19', agpVersion: '8.0'),
      JavaAgpTestData(true, javaVersion: '19', agpVersion: '8.1'),
      JavaAgpTestData(true, javaVersion: '19', agpVersion: '8.2'),
      JavaAgpTestData(true, javaVersion: '20', agpVersion: '8.3'),
      JavaAgpTestData(true, javaVersion: '21', agpVersion: '8.4'),
      JavaAgpTestData(true, javaVersion: '21', agpVersion: '8.5'),
      JavaAgpTestData(true, javaVersion: '21', agpVersion: '8.6'),
      JavaAgpTestData(true, javaVersion: '22', agpVersion: '8.7'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.8'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.9'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.10'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.11'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.12'),
      JavaAgpTestData(true, javaVersion: '23', agpVersion: '8.13'),
      JavaAgpTestData(true, javaVersion: '25', agpVersion: '9.0'),
      // Strictly too new AGP versions.
      // *The tests that follow need to be updated* when max supported AGP versions are updated:
      JavaAgpTestData(true, javaVersion: '26', agpVersion: '10.0'),
      JavaAgpTestData(true, javaVersion: '21', agpVersion: '10.0'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '10.0'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '10.0'),
      // Java 17 & patch versions compatibility cases
      // *The tests that follow need to be updated* when maxKnownAndSupportedAgpVersion is
      // updated:
      JavaAgpTestData(true, javaVersion: '17', agpVersion: maxKnownAndSupportedAgpVersion),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '9.0'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.13'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.12'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.11'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.10'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.9.1'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.8'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.7'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.6'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.5'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.4'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.3'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.1'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '8.0'),
      JavaAgpTestData(true, javaVersion: '17', agpVersion: '7.4'),
      JavaAgpTestData(true, javaVersion: '25', agpVersion: maxKnownAndSupportedAgpVersion),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.8'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.7'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.6'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.5'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.4'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.3'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.2'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.1'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '8.0'),
      JavaAgpTestData(true, javaVersion: '17.0.3', agpVersion: '7.4'),
      // Java 11 & patch versions compatibility cases
      JavaAgpTestData(false, javaVersion: '11', agpVersion: '8.0'),
      JavaAgpTestData(true, javaVersion: '11', agpVersion: '7.4'),
      JavaAgpTestData(true, javaVersion: '11', agpVersion: '7.2'),
      JavaAgpTestData(true, javaVersion: '11', agpVersion: '7.0'),
      JavaAgpTestData(true, javaVersion: '11', agpVersion: '4.2'),
      JavaAgpTestData(false, javaVersion: '11.0.18', agpVersion: '8.0'),
      JavaAgpTestData(true, javaVersion: '11.0.18', agpVersion: '7.4'),
      JavaAgpTestData(true, javaVersion: '11.0.18', agpVersion: '7.2'),
      JavaAgpTestData(true, javaVersion: '11.0.18', agpVersion: '7.0'),
      JavaAgpTestData(true, javaVersion: '11.0.18', agpVersion: '4.2'),
      // Java 8 compatibility cases
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.0'),
      JavaAgpTestData(
        true,
        javaVersion: '1.8',
        agpVersion: oldestDocumentedJavaAgpCompatibilityVersion,
      ), // agpVersion = 4.2
      // Java versions too old for the AGP versions
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.0'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.1.3'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.2.2'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.3'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '7.4'),
      JavaAgpTestData(false, javaVersion: '12', agpVersion: '8.0'),
      JavaAgpTestData(false, javaVersion: '13', agpVersion: '8.1'),
      JavaAgpTestData(false, javaVersion: '14', agpVersion: '8.2'),
      JavaAgpTestData(false, javaVersion: '15', agpVersion: '8.3'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.4'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.5'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.6'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.7'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.8'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.9'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.10'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.11'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.12'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '8.13'),
      JavaAgpTestData(false, javaVersion: '16', agpVersion: '9.0'),
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: '4.1'),
      // Null value cases
      // ignore: avoid_redundant_argument_values
      JavaAgpTestData(false, javaVersion: null, agpVersion: '4.2'),
      // ignore: avoid_redundant_argument_values
      JavaAgpTestData(false, javaVersion: '1.8', agpVersion: null),
      // ignore: avoid_redundant_argument_values
      JavaAgpTestData(false, javaVersion: null, agpVersion: null),
    ];

    for (final data in testData) {
      test('(Java, agp): (${data.javaVersion}, ${data.agpVersion})', () {
        expect(
          validateJavaAndAgp(BufferLogger.test(), javaV: data.javaVersion, agpV: data.agpVersion),
          data.validPair ? isTrue : isFalse,
          reason: 'J: ${data.javaVersion}, AGP: ${data.agpVersion}',
        );
      });
    }
  });

  group('gradle version', () {
    test('should be compatible with the Android plugin version', () {
      // Granular versions.
      expect(getGradleVersionFor('1.0.0'), '2.3');
      expect(getGradleVersionFor('1.0.1'), '2.3');
      expect(getGradleVersionFor('1.0.2'), '2.3');
      expect(getGradleVersionFor('1.0.4'), '2.3');
      expect(getGradleVersionFor('1.0.8'), '2.3');
      expect(getGradleVersionFor('1.1.0'), '2.3');
      expect(getGradleVersionFor('1.1.2'), '2.3');
      expect(getGradleVersionFor('1.1.2'), '2.3');
      expect(getGradleVersionFor('1.1.3'), '2.3');
      // Version Ranges.
      expect(getGradleVersionFor('1.2.0'), '2.9');
      expect(getGradleVersionFor('1.3.1'), '2.9');

      expect(getGradleVersionFor('1.5.0'), '2.2.1');

      expect(getGradleVersionFor('2.0.0'), '2.13');
      expect(getGradleVersionFor('2.1.2'), '2.13');

      expect(getGradleVersionFor('2.1.3'), '2.14.1');
      expect(getGradleVersionFor('2.2.3'), '2.14.1');

      expect(getGradleVersionFor('2.3.0'), '3.3');

      expect(getGradleVersionFor('3.0.0'), '4.1');

      expect(getGradleVersionFor('3.1.0'), '4.4');

      expect(getGradleVersionFor('3.2.0'), '4.6');
      expect(getGradleVersionFor('3.2.1'), '4.6');

      expect(getGradleVersionFor('3.3.0'), '4.10.2');
      expect(getGradleVersionFor('3.3.2'), '4.10.2');

      expect(getGradleVersionFor('3.4.0'), '5.6.2');
      expect(getGradleVersionFor('3.5.0'), '5.6.2');

      expect(getGradleVersionFor('4.0.0'), '6.7');
      expect(getGradleVersionFor('4.1.0'), '6.7');

      expect(getGradleVersionFor('7.0'), '7.5');
      expect(getGradleVersionFor('7.1.2'), '7.5');
      expect(getGradleVersionFor('7.2'), '7.5');
      expect(getGradleVersionFor('8.0'), '8.0');
      expect(getGradleVersionFor('8.1'), '8.0');
      expect(getGradleVersionFor('8.2'), '8.2');
      expect(getGradleVersionFor('8.3'), '8.4');
      expect(getGradleVersionFor('8.4'), '8.6');
      expect(getGradleVersionFor('8.5'), '8.7');
      expect(getGradleVersionFor('8.7'), '8.9');
      expect(getGradleVersionFor('8.8'), '8.10.2');
      expect(getGradleVersionFor('8.9'), '8.11.1');
      expect(getGradleVersionFor('8.10'), '8.11.1');
      expect(getGradleVersionFor('8.11'), '8.14');
      expect(getGradleVersionFor('8.12'), '8.14');
      expect(getGradleVersionFor('8.13'), '8.14');
      expect(getGradleVersionFor('9.0.1'), '9.1.0');
      expect(getGradleVersionFor('9.1.0'), '9.3.1');
      expect(getGradleVersionFor('9.2.0'), '9.4.1');
      expect(getGradleVersionFor('9.3.1'), '9.5.0');
    });

    test('throws on unsupported versions', () {
      expect(
        () => getGradleVersionFor('3.6.0'),
        throwsA(predicate<Exception>((Exception e) => e is ToolExit)),
      );
    });
  });
  group('detecting valid Gradle/AGP versions for given Java version and vice versa', () {
    test('getValidGradleVersionRangeForJavaVersion returns valid Gradle version range for Java version', () {
      final Logger testLogger = BufferLogger.test();
      // Java version too high.
      expect(
        getValidGradleVersionRangeForJavaVersion(
          testLogger,
          javaV: oneMajorVersionHigherJavaVersion,
        ),
        isNull,
      );
      // Maximum known Java version.
      // *The test case that follows needs to be updated* when higher versions of Java are supported:
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '26'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '26.0.2')),
          isNull,
        ),
      );
      // Known supported Java versions.
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '25'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '25.0.2')),
          equals(const JavaGradleCompat(javaMin: '25', javaMax: '26', gradleMin: '9.1.0')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '24'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '24.0.2')),
          equals(const JavaGradleCompat(javaMin: '24', javaMax: '25', gradleMin: '8.14')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '23'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '23.0.2')),
          equals(const JavaGradleCompat(javaMin: '23', javaMax: '24', gradleMin: '8.10')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '22'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '22.0.2')),
          equals(const JavaGradleCompat(javaMin: '22', javaMax: '23', gradleMin: '8.7')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '21'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '21.0.2')),
          equals(const JavaGradleCompat(javaMin: '21', javaMax: '22', gradleMin: '8.4')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '20'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '20.0.2')),
          equals(const JavaGradleCompat(javaMin: '20', javaMax: '21', gradleMin: '8.1')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '19'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '19.0.2')),
          equals(const JavaGradleCompat(javaMin: '19', javaMax: '20', gradleMin: '7.6')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '18'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '18.0.2')),
          equals(const JavaGradleCompat(javaMin: '18', javaMax: '19', gradleMin: '7.5')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '17'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '17.0.2')),
          equals(const JavaGradleCompat(javaMin: '17', javaMax: '18', gradleMin: '7.3')),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '16'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '16.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '16',
              javaMax: '17',
              gradleMin: '7.0',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '15'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '15.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '15',
              javaMax: '16',
              gradleMin: '6.7',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '14'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '14.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '14',
              javaMax: '15',
              gradleMin: '6.3',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '13'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '13.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '13',
              javaMax: '14',
              gradleMin: '6.0',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '12'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '12.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '12',
              javaMax: '13',
              gradleMin: '5.4',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '11'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '11.0.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '11',
              javaMax: '12',
              gradleMin: '5.0',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.10'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.10.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '1.10',
              javaMax: '1.11',
              gradleMin: '4.7',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.9'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.9.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '1.9',
              javaMax: '1.10',
              gradleMin: '4.3',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      // Java 1.8 -- return oldest documented compatibility info
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.8'),
        allOf(
          equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.8.2')),
          equals(
            const JavaGradleCompat(
              javaMin: '1.8',
              javaMax: '1.9',
              gradleMin: '2.0',
              gradleMax: maxGradleVersionForJavaPre17,
            ),
          ),
        ),
      );
      // Java version too low.
      expect(
        getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.7'),
        allOf(equals(getValidGradleVersionRangeForJavaVersion(testLogger, javaV: '1.7.2')), isNull),
      );
    });

    test('getMinimumAgpVersionForJavaVersion returns minimum AGP version for Java version', () {
      final Logger testLogger = BufferLogger.test();
      // Maximum known Java version.
      // *The test case that follows needs to be updated* as higher versions of AGP are supported:
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: oneMajorVersionHigherJavaVersion),
        equals(
          const JavaAgpCompat(
            javaMin: '17',
            javaDefault: '17',
            agpMin: '8.0',
            agpMax: maxKnownAndSupportedAgpVersion,
          ),
        ),
      );
      // Known Java versions.
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '17'),
        allOf(
          equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '17.0.2')),
          equals(
            const JavaAgpCompat(
              javaMin: '17',
              javaDefault: '17',
              agpMin: '8.0',
              agpMax: maxKnownAndSupportedAgpVersion,
            ),
          ),
        ),
      );
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '15'),
        allOf(
          equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '15.0.2')),
          equals(
            const JavaAgpCompat(javaMin: '11', javaDefault: '11', agpMin: '7.0', agpMax: '7.4'),
          ),
        ),
      );
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '11'),
        allOf(
          equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '11.0.2')),
          equals(
            const JavaAgpCompat(javaMin: '11', javaDefault: '11', agpMin: '7.0', agpMax: '7.4'),
          ),
        ),
      );
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.9'),
        allOf(
          equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.9.2')),
          equals(
            const JavaAgpCompat(javaMin: '1.8', javaDefault: '1.8', agpMin: '4.2', agpMax: '4.2'),
          ),
        ),
      );
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.8'),
        allOf(
          equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.8.2')),
          equals(
            const JavaAgpCompat(javaMin: '1.8', javaDefault: '1.8', agpMin: '4.2', agpMax: '4.2'),
          ),
        ),
      );
      // Java version too low.
      expect(
        getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.7'),
        allOf(equals(getMinimumAgpVersionForJavaVersion(testLogger, javaV: '1.7.2')), isNull),
      );
    });

    test('getJavaVersionFor returns expected Java version range', () {
      // Strictly too old Gradle and AGP versions.
      expect(
        getJavaVersionFor(gradleV: '1.9', agpV: '4.1'),
        equals(const VersionRange(null, null)),
      );
      // Strictly too old Gradle or AGP version.
      expect(
        getJavaVersionFor(gradleV: '1.9', agpV: '4.2'),
        equals(const VersionRange('1.8', null)),
      );
      expect(
        getJavaVersionFor(gradleV: '2.0', agpV: '4.1'),
        equals(const VersionRange(null, '1.9')),
      );
      // Strictly too new Gradle and AGP versions.
      expect(
        getJavaVersionFor(gradleV: '9.10', agpV: '10.0'),
        equals(const VersionRange(null, null)),
      );
      // Strictly too new Gradle version and maximum version of AGP.
      //*This test case will need its expected Java range updated when a new version of AGP is supported.*
      expect(
        getJavaVersionFor(gradleV: '9.10', agpV: maxKnownAndSupportedAgpVersion),
        equals(const VersionRange('17', null)),
      );
      // Strictly too new AGP version and maximum version of Gradle.
      //*This test case will need its expected Java range updated when a new version of Gradle is supported.*
      expect(
        getJavaVersionFor(gradleV: maxKnownAndSupportedGradleVersion, agpV: '10.0'),
        equals(const VersionRange(null, oneMajorVersionHigherJavaVersion)),
      );
    });
    // Tests with a known compatible Gradle/AGP version pair.
    final List<({String agpV, String gradleV, VersionRange expected})> agpGradleData = [
      (agpV: '4.2.0', gradleV: '6.7.1', expected: const VersionRange('1.8', '16')),
      (agpV: '4.2.0', gradleV: '7.0', expected: const VersionRange('1.8', '17')),
      (agpV: '4.2.0', gradleV: '8.0', expected: const VersionRange('1.8', '20')),
      (agpV: '4.2.0', gradleV: '8.5', expected: const VersionRange('1.8', '22')),
      (agpV: '4.2.0', gradleV: '8.9.1', expected: const VersionRange('1.8', '23')),
      (agpV: '4.2.0', gradleV: '8.11', expected: const VersionRange('1.8', '24')),
      (agpV: '4.2.0', gradleV: '8.13', expected: const VersionRange('1.8', '24')),
      (agpV: '7.0', gradleV: '7.1', expected: const VersionRange('11', '17')),
      (agpV: '7.2', gradleV: '7.0', expected: const VersionRange('11', '17')),
      (agpV: '7.2', gradleV: '7.1', expected: const VersionRange('11', '17')),
      (agpV: '7.4', gradleV: '7.1', expected: const VersionRange('11', '17')),
      (agpV: '7.4', gradleV: '7.5', expected: const VersionRange('11', '19')),
      (agpV: '7.4', gradleV: '8.0', expected: const VersionRange('11', '20')),
      (agpV: '7.4', gradleV: '8.4', expected: const VersionRange('11', '22')),
      (agpV: '7.4', gradleV: '8.9.1', expected: const VersionRange('11', '23')),
      (agpV: '7.4', gradleV: '8.10', expected: const VersionRange('11', '24')),
      (agpV: '7.4', gradleV: '8.12', expected: const VersionRange('11', '24')),
      (agpV: '7.4', gradleV: '8.14', expected: const VersionRange('11', '25')),
      (agpV: '8.0', gradleV: '8.0', expected: const VersionRange('17', '20')),
      (agpV: '8.0', gradleV: '8.4', expected: const VersionRange('17', '22')),
      (agpV: '8.0', gradleV: '8.9.1', expected: const VersionRange('17', '23')),
      (agpV: '8.0', gradleV: '8.10', expected: const VersionRange('17', '24')),
      (agpV: '8.0', gradleV: '8.12', expected: const VersionRange('17', '24')),
      (agpV: '8.0', gradleV: '8.14', expected: const VersionRange('17', '25')),
      (agpV: '8.1', gradleV: '8.4', expected: const VersionRange('17', '22')),
      (agpV: '8.1', gradleV: '8.7', expected: const VersionRange('17', '23')),
      (agpV: '8.9.1', gradleV: '8.11.1', expected: const VersionRange('17', '24')),
      (agpV: '8.9.1', gradleV: '8.12', expected: const VersionRange('17', '24')),
      (agpV: '8.9.1', gradleV: '8.13', expected: const VersionRange('17', '24')),
      (agpV: '9.0', gradleV: '9.0', expected: const VersionRange('17', '25')),
      // Granular versions.
      (agpV: '8.0.1', gradleV: '8.1.1', expected: const VersionRange('17', '21')),
      (agpV: '7.2', gradleV: '7.2.2', expected: const VersionRange('11', '17')),
    ];
    for (final data in agpGradleData) {
      test('for AGP ${data.agpV}, gradle ${data.gradleV}', () {
        expect(getJavaVersionFor(agpV: data.agpV, gradleV: data.gradleV), data.expected);
      });
    }
    test('for agp/gradle', () {
      // Max values
      expect(
        getJavaVersionFor(
          agpV: maxKnownAndSupportedAgpVersion,
          gradleV: maxKnownAndSupportedGradleVersion,
        ).versionMin,
        '17',
      );
      // Template versions.
      expect(
        getJavaVersionFor(
          agpV: templateAndroidGradlePluginVersion,
          gradleV: templateAndroidGradlePluginVersion,
        ).versionMin,
        '17',
      );
    });
  });

  group('Gradle version from the unpacked wrapper distribution', () {
    late BufferLogger logger;

    setUp(() {
      logger = BufferLogger.test();
    });

    List<int> jarWithReceipt(String? versionNumber) {
      final archive = Archive();
      if (versionNumber != null) {
        final List<int> receipt = utf8.encode('isSnapshot=false\nversionNumber=$versionNumber\n');
        archive.addFile(
          ArchiveFile('org/gradle/build-receipt.properties', receipt.length, receipt),
        );
      } else {
        final List<int> dummy = utf8.encode('placeholder');
        archive.addFile(ArchiveFile('META-INF/MANIFEST.MF', dummy.length, dummy));
      }
      return ZipEncoder().encode(archive)!;
    }

    void writeWrapperProperties(
      Directory androidDir,
      String distributionUrl, {
      String distributionBase = 'GRADLE_USER_HOME',
      String distributionPath = 'wrapper/dists',
      String zipStoreBase = 'GRADLE_USER_HOME',
      String zipStorePath = 'wrapper/dists',
    }) {
      androidDir.childDirectory('gradle').childDirectory('wrapper')
        ..createSync(recursive: true)
        ..childFile('gradle-wrapper.properties').writeAsStringSync('''
distributionBase=$distributionBase
distributionPath=$distributionPath
zipStoreBase=$zipStoreBase
zipStorePath=$zipStorePath
distributionUrl=$distributionUrl
''');
    }

    /// Lays out an unpacked Gradle distribution the way the Gradle wrapper does.
    Directory install({
      required FileSystem fs,
      required String root,
      required String zipName,
      required String version,
      String distributionPath = 'wrapper/dists',
      String? zipStoreRoot,
      String zipStorePath = 'wrapper/dists',
      String hash = 'abc123',
      bool completed = true,
    }) {
      final String distName = zipName.substring(0, zipName.lastIndexOf('.'));
      final Directory hashDirectory = fs.directory(
        fs.path.join(root, distributionPath, distName, hash),
      )..createSync(recursive: true);
      final Directory lib = hashDirectory.childDirectory('gradle-$version').childDirectory('lib')
        ..createSync(recursive: true);
      lib.childFile('gradle-base-services-$version.jar').writeAsBytesSync(jarWithReceipt(version));
      // A decoy jar that also starts with gradle-base-services-.
      lib.childFile('gradle-base-services-groovy-$version.jar').writeAsStringSync('not a zip');
      if (completed) {
        final Directory zipHashDirectory = fs.directory(
          fs.path.join(zipStoreRoot ?? root, zipStorePath, distName, hash),
        )..createSync(recursive: true);
        zipHashDirectory.childFile('$zipName.ok').createSync();
      }
      return hashDirectory;
    }

    group('on POSIX', () {
      late FileSystem fileSystem;
      late Directory androidDirectory;

      setUp(() {
        fileSystem = MemoryFileSystem.test();
        androidDirectory = fileSystem.directory('/project/android')..createSync(recursive: true);
      });

      Platform posixPlatform([Map<String, String> environment = const <String, String>{}]) =>
          FakePlatform(environment: <String, String>{'HOME': '/home/user', ...environment});

      Future<String?> version({Map<String, String> environment = const <String, String>{}}) =>
          getGradleVersionFromFile(androidDirectory, logger, platform: posixPlatform(environment));

      test('reads the version when the file name has none', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://my-mirror.example/dists/custom-build.zip',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'custom-build.zip',
          version: '8.14.3',
        );

        expect(await version(), '8.14.3');
      });

      test('reads the version for a GitHub release URL', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://github.com/gradle/gradle-distributions/releases/download/v9.5.0/gradle-9.5.0-all.zip',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-all.zip',
          version: '9.5.0',
        );

        expect(await version(), '9.5.0');
      });

      test('preserves pre-release qualifiers from build-receipt.properties', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://services.gradle.org/distributions/gradle-9.5.0-rc-1-bin.zip',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-rc-1-bin.zip',
          version: '9.5.0-rc-1',
        );

        expect(await version(), '9.5.0-rc-1');
      });

      test('prefers the unpacked version over the file name', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-all.zip');
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-all.zip',
          version: '8.0',
        );

        expect(await version(), '8.0');
      });

      test('matches PathAssembler.getDistName on %2F and guards against traversal', () async {
        // %2F decodes before taking the last '/' segment -> 'b.zip' (distName 'b').
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/dir/a%2Fb.zip');
        install(fs: fileSystem, root: '/home/user/.gradle', zipName: 'b.zip', version: '9.4.1');
        expect(await version(), '9.4.1');

        // '..%2Fescape.zip' decodes to '../escape.zip' -> 'escape.zip', never escaping wrapper/dists.
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/dir/..%2Fescape.zip');
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          distributionPath: 'wrapper',
          zipName: 'escape.zip',
          version: '1.0',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'escape.zip',
          version: '9.4.2',
        );
        expect(await version(), '9.4.2');

        // '..%5Cescape.zip' contains a decoded backslash and must be rejected.
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/dir/..%5Cescape.zip');
        expect(await version(), isNull);
      });

      test('falls back to the file name when nothing is unpacked', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://services.gradle.org/distributions/gradle-9.5.0-bin.zip',
        );

        expect(await version(), '9.5.0');
      });

      test('falls back to the file name when the unpack did not complete', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
          completed: false,
        );

        expect(await version(), '9.5.0');
      });

      test('ignores incomplete installs next to one completed install', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'latest.zip',
          version: '9.5.0',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'latest.zip',
          version: '1.0',
          hash: 'partial',
          completed: false,
        );

        expect(await version(), '9.5.0');
      });

      test('falls back to the file name when several installs completed', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '2.0',
          hash: 'other',
        );

        expect(await version(), '9.5.0');
        expect(logger.traceText, contains('Found 2 completed installs'));
      });

      test('falls back when hash directory does not contain exactly one root directory', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        final Directory hashDir = install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
        );
        // 2 root directories under <hash>.
        hashDir.childDirectory('extra-root').createSync();
        expect(await version(), '9.5.0');

        // 0 root directories under <hash>.
        hashDir.childDirectory('gradle-1.0').deleteSync(recursive: true);
        hashDir.childDirectory('extra-root').deleteSync(recursive: true);
        expect(await version(), '9.5.0');
      });

      test('falls back when lib does not contain exactly one base-services jar', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        final Directory hashDir = install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
        );
        final Directory lib = hashDir.childDirectory('gradle-1.0').childDirectory('lib');
        // 2 matching jars.
        lib.childFile('gradle-base-services-2.0.jar').writeAsBytesSync(jarWithReceipt('2.0'));
        expect(await version(), '9.5.0');

        // Missing lib directory.
        lib.deleteSync(recursive: true);
        expect(await version(), '9.5.0');
      });

      test('falls back when jar is missing build-receipt.properties or versionNumber', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        final File jar =
            install(
                  fs: fileSystem,
                  root: '/home/user/.gradle',
                  zipName: 'gradle-9.5.0-bin.zip',
                  version: '1.0',
                )
                .childDirectory('gradle-1.0')
                .childDirectory('lib')
                .childFile('gradle-base-services-1.0.jar');

        // Valid jar without org/gradle/build-receipt.properties.
        jar.writeAsBytesSync(jarWithReceipt(null));
        expect(await version(), '9.5.0');

        // Valid jar with empty versionNumber=.
        jar.writeAsBytesSync(jarWithReceipt(''));
        expect(await version(), '9.5.0');
      });

      test('returns null, not a guess, when nothing identifies the version', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');

        expect(await version(), isNull);
      });

      test('falls back to the file name when the jar is corrupt', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        install(
              fs: fileSystem,
              root: '/home/user/.gradle',
              zipName: 'gradle-9.5.0-bin.zip',
              version: '1.0',
            )
            .childDirectory('gradle-1.0')
            .childDirectory('lib')
            .childFile('gradle-base-services-1.0.jar')
            .writeAsStringSync('corrupt');

        expect(await version(), '9.5.0');
      });

      test('uses GRADLE_USER_HOME', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(fs: fileSystem, root: '/cache/gradle', zipName: 'latest.zip', version: '9.4.1');

        expect(
          await version(environment: <String, String>{'GRADLE_USER_HOME': '/cache/gradle'}),
          '9.4.1',
        );
      });

      test('treats empty GRADLE_USER_HOME as androidDirectory, not HOME/.gradle', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(fs: fileSystem, root: '/home/user/.gradle', zipName: 'latest.zip', version: '1.0');
        install(fs: fileSystem, root: '/project/android', zipName: 'latest.zip', version: '9.4.1');

        expect(await version(environment: <String, String>{'GRADLE_USER_HOME': ''}), '9.4.1');
      });

      test('-Dgradle.user.home in GRADLE_OPTS beats JAVA_OPTS and GRADLE_USER_HOME', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(fs: fileSystem, root: '/opts/gradle', zipName: 'latest.zip', version: '9.4.1');
        install(fs: fileSystem, root: '/cache/gradle', zipName: 'latest.zip', version: '1.0');

        expect(
          await version(
            environment: <String, String>{
              'GRADLE_USER_HOME': '/cache/gradle',
              'JAVA_TOOL_OPTIONS': '-Dgradle.user.home=/tool/opts',
              'JDK_JAVA_OPTIONS': '-Dgradle.user.home=/jdk/opts',
              'JAVA_OPTS': '-Dgradle.user.home=/java/opts',
              'GRADLE_OPTS': '-Xmx1g "-Dgradle.user.home=/opts/gradle"',
            },
          ),
          '9.4.1',
        );
      });

      test('splits JAVA_TOOL_OPTIONS without treating # as a comment', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(fs: fileSystem, root: '/opt/tool home', zipName: 'latest.zip', version: '9.4.1');

        expect(
          await version(
            environment: <String, String>{
              'JAVA_TOOL_OPTIONS': "-Xmx1g # '-Dgradle.user.home=/opt/tool home'",
            },
          ),
          '9.4.1',
        );
      });

      test('systemProp.gradle.user.home in project gradle.properties wins', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        androidDirectory
            .childFile('gradle.properties')
            .writeAsStringSync('systemProp.gradle.user.home=../.gradle-home\n');
        install(
          fs: fileSystem,
          root: '/project/.gradle-home',
          zipName: 'latest.zip',
          version: '9.4.1',
        );
        install(fs: fileSystem, root: '/opts/gradle', zipName: 'latest.zip', version: '1.0');

        expect(
          await version(
            environment: <String, String>{'GRADLE_OPTS': '-Dgradle.user.home=/opts/gradle'},
          ),
          '9.4.1',
        );
      });

      test('uses -Duser.home (absolute and relative) when no Gradle user home is set', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(
          fs: fileSystem,
          root: '/other/home/.gradle',
          zipName: 'latest.zip',
          version: '9.4.1',
        );
        install(
          fs: fileSystem,
          root: '/project/rel-home/.gradle',
          zipName: 'latest.zip',
          version: '9.4.2',
        );

        expect(
          await version(environment: <String, String>{'GRADLE_OPTS': '-Duser.home=/other/home'}),
          '9.4.1',
        );
        expect(
          await version(environment: <String, String>{'GRADLE_OPTS': '-Duser.home=../rel-home'}),
          '9.4.2',
        );
      });

      test('honors distributionBase=PROJECT and custom distribution/zipStore paths', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://mirror.example/latest.zip',
          distributionBase: 'PROJECT',
          distributionPath: 'custom/dists',
          zipStorePath: 'custom/zips',
        );
        install(
          fs: fileSystem,
          root: '/project/android',
          distributionPath: 'custom/dists',
          zipStoreRoot: '/home/user/.gradle',
          zipStorePath: 'custom/zips',
          zipName: 'latest.zip',
          version: '9.4.1',
        );

        expect(await version(), '9.4.1');
      });

      test('leading slash in distributionPath does not discard distributionBase', () async {
        writeWrapperProperties(
          androidDirectory,
          r'https\://mirror.example/latest.zip',
          distributionPath: '/wrapper/dists',
          zipStorePath: '/wrapper/dists',
        );
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'latest.zip',
          version: '9.4.1',
        );

        expect(await version(), '9.4.1');
      });

      test('splits POSIX GRADLE_OPTS with quoted spaces and escapes', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/latest.zip');
        install(
          fs: fileSystem,
          root: '/opt/my gradle/home',
          zipName: 'latest.zip',
          version: '9.4.1',
        );

        expect(
          await version(
            environment: <String, String>{
              'GRADLE_OPTS': '-Xmx1g "-Dgradle.user.home=/opt/my gradle/home"',
            },
          ),
          '9.4.1',
        );
        expect(
          await version(
            environment: <String, String>{
              'GRADLE_OPTS': r"-Dgradle.user.home='/opt/my gradle/home'",
            },
          ),
          '9.4.1',
        );
        expect(
          await version(
            environment: <String, String>{
              'GRADLE_OPTS': r'-Dgradle.user.home=/opt/my\ gradle/home',
            },
          ),
          '9.4.1',
        );
      });

      test('falls back to URL parser when POSIX GRADLE_OPTS has malformed quotes', () async {
        writeWrapperProperties(androidDirectory, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        // Even if ~/.gradle has an install, malformed GRADLE_OPTS must not read it.
        install(
          fs: fileSystem,
          root: '/home/user/.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
        );

        expect(
          await version(
            environment: <String, String>{'GRADLE_OPTS': '-Dgradle.user.home="/unclosed'},
          ),
          '9.5.0',
        );
      });
    });

    group('on Windows', () {
      late FileSystem windowsFs;
      late Directory winAndroid;

      setUp(() {
        windowsFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
        winAndroid = windowsFs.directory(r'C:\project\android')..createSync(recursive: true);
      });

      Platform winPlatform([Map<String, String> env = const <String, String>{}]) => FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{'USERPROFILE': r'C:\Users\dev', ...env},
      );

      Future<String?> version([Map<String, String> env = const <String, String>{}]) =>
          getGradleVersionFromFile(winAndroid, logger, platform: winPlatform(env));

      test('uses USERPROFILE/.gradle by default', () async {
        writeWrapperProperties(winAndroid, r'https\://mirror.example/latest.zip');
        install(
          fs: windowsFs,
          root: r'C:\Users\dev\.gradle',
          zipName: 'latest.zip',
          version: '9.4.1',
        );

        expect(await version(), '9.4.1');
      });

      test('reads escaped Windows path from project gradle.properties', () async {
        writeWrapperProperties(winAndroid, r'https\://mirror.example/latest.zip');
        winAndroid
            .childFile('gradle.properties')
            .writeAsStringSync(
              r'systemProp.gradle.user.home=C\:\\gradle'
              '\n',
            );
        install(fs: windowsFs, root: r'C:\gradle', zipName: 'latest.zip', version: '9.4.1');

        expect(await version(), '9.4.1');
      });

      test(
        'preserves backslashes, quoted spaces, and MSVC escaped quotes in GRADLE_OPTS',
        () async {
          writeWrapperProperties(winAndroid, r'https\://mirror.example/latest.zip');
          install(fs: windowsFs, root: r'C:\gradle', zipName: 'latest.zip', version: '9.4.1');
          install(
            fs: windowsFs,
            root: r'C:\Program Files\gradle',
            zipName: 'latest.zip',
            version: '9.5.0',
          );

          expect(
            await version(<String, String>{'GRADLE_OPTS': r'-Xmx1g -Dgradle.user.home=C:\gradle'}),
            '9.4.1',
          );
          expect(
            await version(<String, String>{
              'GRADLE_OPTS': r'-Xmx1g "-Dgradle.user.home=C:\Program Files\gradle"',
            }),
            '9.5.0',
          );
          expect(
            await version(<String, String>{
              'GRADLE_OPTS': r'-Dgradle.user.home="C:\Program Files\gradle"',
            }),
            '9.5.0',
          );
          // MSVC 2n+1 backslash rule: \" inside quotes is a literal ", not a closing quote.
          expect(
            await version(<String, String>{
              'GRADLE_OPTS': r'-Dfoo="a\"b" -Dgradle.user.home=C:\gradle -Dbar="c\"d"',
            }),
            '9.4.1',
          );
          // MSVC 2n backslash rule: \\" emits a literal \ and closes the quote.
          expect(
            await version(<String, String>{
              'GRADLE_OPTS': r'"-Dgradle.user.home=C:\Program Files\gradle\\" -Xmx1g',
            }),
            '9.5.0',
          );
        },
      );

      test('supports single-quoted paths in Windows JAVA_TOOL_OPTIONS', () async {
        writeWrapperProperties(winAndroid, r'https\://mirror.example/latest.zip');
        install(fs: windowsFs, root: r'C:\My Dir', zipName: 'latest.zip', version: '9.4.1');

        expect(
          await version(<String, String>{'JAVA_TOOL_OPTIONS': r"'-Dgradle.user.home=C:\My Dir'"}),
          '9.4.1',
        );
      });

      test('falls back to URL parser when Windows GRADLE_OPTS has malformed quotes', () async {
        writeWrapperProperties(winAndroid, r'https\://mirror.example/gradle-9.5.0-bin.zip');
        install(
          fs: windowsFs,
          root: r'C:\Users\dev\.gradle',
          zipName: 'gradle-9.5.0-bin.zip',
          version: '1.0',
        );

        expect(
          await version(<String, String>{'GRADLE_OPTS': r'-Dgradle.user.home="C:\unclosed'}),
          '9.5.0',
        );
        // Single trailing backslash before " escapes the quote (unclosed per MSVC rules).
        expect(
          await version(<String, String>{'GRADLE_OPTS': r'"-Dgradle.user.home=C:\My Dir\" -Xmx1g'}),
          '9.5.0',
        );
      });
    });
  });
}

class GradleAgpTestData {
  GradleAgpTestData(this.validPair, {this.gradleVersion, this.agpVersion});
  final String? gradleVersion;
  final String? agpVersion;
  final bool validPair;
}

class GradleKgpTestData {
  GradleKgpTestData(this.validPair, {this.gradleVersion, this.kgpVersion});
  final String? gradleVersion;
  final String? kgpVersion;
  final bool validPair;
}

class KgpAgpTestData {
  KgpAgpTestData(this.validPair, {this.agpVersion, this.kgpVersion});
  final String? agpVersion;
  final String? kgpVersion;
  final bool validPair;
}

class JavaGradleTestData {
  JavaGradleTestData(this.validPair, {this.javaVersion, this.gradleVersion});
  final String? gradleVersion;
  final String? javaVersion;
  final bool validPair;
}

class JavaAgpTestData {
  JavaAgpTestData(this.validPair, {this.javaVersion, this.agpVersion});
  final String? agpVersion;
  final String? javaVersion;
  final bool validPair;
}

final Platform windowsPlatform = FakePlatform(
  operatingSystem: 'windows',
  environment: <String, String>{
    'PROGRAMFILES(X86)': r'C:\Program Files (x86)\',
    'FLUTTER_ROOT': r'C:\flutter',
    'USERPROFILE': '/',
  },
);
final Platform notWindowsPlatform = FakePlatform(
  environment: <String, String>{'FLUTTER_ROOT': r'/users/someuser/flutter'},
);
