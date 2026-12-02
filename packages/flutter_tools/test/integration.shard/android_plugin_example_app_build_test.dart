// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_utils.dart';

void main() {
  late Directory tempDirPluginMethodChannels;
  late Directory tempDirPluginFfi;

  setUp(() async {
    tempDirPluginMethodChannels = createResolvedTempDirectorySync('flutter_plugin_test.');
    tempDirPluginFfi = createResolvedTempDirectorySync('flutter_ffi_plugin_test.');
  });

  tearDown(() async {
    tryToDelete(tempDirPluginMethodChannels);
    tryToDelete(tempDirPluginFfi);
  });

  /// Creates a plugin from [template] in [tempDir] and returns its example app.
  Directory createPluginExampleApp({required String template, required Directory tempDir}) {
    final testName = '${template}_test';
    final ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'create',
      '--template=$template',
      '--platforms=android',
      testName,
    ], workingDirectory: tempDir.path);
    if (result.exitCode != 0) {
      throw Exception(
        'flutter create failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
      );
    }
    return tempDir.childDirectory(testName).childDirectory('example');
  }

  Future<void> testPlugin({
    required String template,
    required Directory tempDir,
    required bool hasAndroidGradleSubproject,
  }) async {
    final testName = '${template}_test';
    final Directory exampleAppDir = createPluginExampleApp(template: template, tempDir: tempDir);

    // Add build type settings that AGP rejects in a library, to check that they
    // are not copied onto library plugins.
    // Regression test for https://github.com/flutter/flutter/issues/196412.
    final File appGradleFile = exampleAppDir
        .childDirectory('android')
        .childDirectory('app')
        .childFile('build.gradle.kts');
    expect(appGradleFile, exists);
    appGradleFile.writeAsStringSync('''
${appGradleFile.readAsStringSync()}

android {
    buildFeatures {
        buildConfig = true
        resValues = true
    }
    buildTypes {
        getByName("profile") {
            applicationIdSuffix = ".profile"
            versionNameSuffix = "-PROFILE"
            buildConfigField("String", "BUILD_TYPE_NOTE", "\\"profile\\"")
            resValue("string", "build_type_note", "profile")
        }
        create("staging") {
            initWith(getByName("release"))
            isMinifyEnabled = true
            isShrinkResources = true
        }
        create("qa") {
            isDebuggable = true
        }
    }
}
''');

    ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'build',
      'apk',
      '--target-platform=android-arm',
    ], workingDirectory: exampleAppDir.path);
    expect(result.stderr, isNot(contains('Library projects cannot set applicationIdSuffix')));
    expect(result.stderr, isNot(contains('Resource shrinker cannot be used for libraries')));
    expect(result.stderr, isNot(contains('contains custom BuildConfig fields')));
    expect(result.stderr, isNot(contains('contains custom resource values')));
    if (result.exitCode != 0) {
      throw Exception(
        'flutter build failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
      );
    }

    final File exampleApk = fileSystem.file(
      fileSystem.path.join(
        exampleAppDir.path,
        'build',
        'app',
        'outputs',
        'flutter-apk',
        'app-release.apk',
      ),
    );
    expect(exampleApk, exists);

    // Plugins with an Android Gradle subproject (android/build.gradle.kts) have
    // compiled plugin classes and BuildConfig tasks to verify.
    if (hasAndroidGradleSubproject) {
      // Turn on the plugin's BuildConfig, to check which build types it treats as
      // debuggable.
      final File pluginGradleFile = tempDir
          .childDirectory(testName)
          .childDirectory('android')
          .childFile('build.gradle.kts');
      expect(pluginGradleFile, exists);
      pluginGradleFile.writeAsStringSync('''
${pluginGradleFile.readAsStringSync()}

android {
    buildFeatures {
        buildConfig = true
    }
}
''');

      // The staging build type minifies the app. Check that R8 keeps the plugin
      // classes. Also generate the plugin's BuildConfig for the checks below.
      final Directory exampleAndroidDir = exampleAppDir.childDirectory('android');
      result = processManager.runSync(<String>[
        exampleAndroidDir.childFile(platform.isWindows ? 'gradlew.bat' : 'gradlew').path,
        ':app:assembleStaging',
        ':$testName:generateStagingBuildConfig',
        ':$testName:generateQaBuildConfig',
        '-Ptarget-platform=android-arm',
      ], workingDirectory: exampleAndroidDir.path);
      if (result.exitCode != 0) {
        throw Exception('gradlew failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}');
      }

      // LibraryBuildType has no isDebuggable, so the Flutter Gradle plugin can
      // only copy it because AGP uses one class for every build type. If a
      // future AGP breaks that, the plugin's qa build type stops being
      // debuggable and this check fails.
      String pluginBuildConfig(String buildType) => exampleAppDir
          .childDirectory('build')
          .childDirectory(testName)
          .childDirectory('generated')
          .childDirectory('source')
          .childDirectory('buildConfig')
          .childDirectory(buildType)
          .childDirectory('com')
          .childDirectory('example')
          .childDirectory(testName)
          .childFile('BuildConfig.java')
          .readAsStringSync();
      final debugField = RegExp(r'boolean DEBUG = .*\btrue\b');
      expect(
        pluginBuildConfig('qa'),
        matches(debugField),
        reason: 'PluginHandler.copyLibraryBuildTypeProperties did not copy isDebuggable',
      );
      expect(
        pluginBuildConfig('staging'),
        isNot(matches(debugField)),
        reason:
            'The plugin staging build type is debuggable, but the app staging build type is not',
      );
    }

    // Clean
    result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'clean',
    ], workingDirectory: exampleAppDir.path);
    if (result.exitCode != 0) {
      throw Exception(
        'flutter clean failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
      );
    }

    // Remove Gradle wrapper
    fileSystem
        .directory(fileSystem.path.join(exampleAppDir.path, 'android', 'gradle', 'wrapper'))
        .deleteSync(recursive: true);

    // Enable R8 in gradle.properties
    final File gradleProperties = exampleAppDir
        .childDirectory('android')
        .childFile('gradle.properties');
    expect(gradleProperties, exists);

    gradleProperties.writeAsStringSync('''
org.gradle.jvmargs=-Xmx8G -XX:MaxMetaspaceSize=4G -XX:ReservedCodeCacheSize=512m -XX:+HeapDumpOnOutOfMemoryError
android.useAndroidX=true''');

    // Rebuild without the Gradle wrapper, which flutter build regenerates.
    result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'build',
      'apk',
      '--target-platform=android-arm',
    ], workingDirectory: exampleAppDir.path);
    if (result.exitCode != 0) {
      throw Exception(
        'flutter build failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
      );
    }
    expect(exampleApk, exists);
  }

  /// Builds the example app of a [template] plugin as an APK and an app bundle
  /// with `android.newDsl` and `android.builtInKotlin` enabled.
  Future<void> testPluginWithNewDslAndBuiltInKotlin({
    required String template,
    required Directory tempDir,
  }) async {
    final Directory exampleAppDir = createPluginExampleApp(template: template, tempDir: tempDir);
    final File gradleProperties = exampleAppDir
        .childDirectory('android')
        .childFile('gradle.properties');
    expect(gradleProperties, exists);
    // Replace the template's opt-outs and keep the other properties. Both
    // properties change together: with android.newDsl=true, the Kotlin plugin
    // template needs built-in Kotlin.
    // https://github.com/flutter/flutter/issues/180137
    final Iterable<String> otherProperties = gradleProperties.readAsLinesSync().where(
      (String line) => !line.contains('android.newDsl') && !line.contains('android.builtInKotlin'),
    );
    gradleProperties.writeAsStringSync(
      '${otherProperties.join('\n')}\nandroid.newDsl=true\nandroid.builtInKotlin=true\n',
    );

    for (final buildCommand in <String>['apk', 'appbundle']) {
      final ProcessResult result = processManager.runSync(<String>[
        flutterBin,
        ...getLocalEngineArguments(),
        'build',
        buildCommand,
        '--target-platform=android-arm',
      ], workingDirectory: exampleAppDir.path);
      expect(
        result.exitCode,
        0,
        reason: 'flutter build $buildCommand failed:\n${result.stderr}\n${result.stdout}',
      );
    }

    // Ask Gradle for the values it uses, which include an opt-out written back
    // to gradle.properties in any form and any -P or environment override, so
    // none of them can make the builds above pass for the wrong reason.
    final Directory exampleAndroidDir = exampleAppDir.childDirectory('android');
    final ProcessResult properties = processManager.runSync(<String>[
      exampleAndroidDir.childFile(platform.isWindows ? 'gradlew.bat' : 'gradlew').path,
      '-q',
      'properties',
    ], workingDirectory: exampleAndroidDir.path);
    expect(
      properties.exitCode,
      0,
      reason: 'gradlew properties failed:\n${properties.stderr}\n${properties.stdout}',
    );
    final List<String> propertyLines = (properties.stdout as String)
        .split('\n')
        .map((String line) => line.trim())
        .where(
          (String line) =>
              line.startsWith('android.newDsl:') || line.startsWith('android.builtInKotlin:'),
        )
        .toList();
    expect(
      propertyLines,
      unorderedEquals(<String>['android.newDsl: true', 'android.builtInKotlin: true']),
    );
  }

  test('plugin example can be built using current Flutter Gradle plugin', () async {
    await testPlugin(
      template: 'plugin',
      tempDir: tempDirPluginMethodChannels,
      hasAndroidGradleSubproject: true,
    );
  });

  test('FFI plugin example can be built using current Flutter Gradle plugin', () async {
    await testPlugin(
      template: 'plugin_ffi',
      tempDir: tempDirPluginFfi,
      hasAndroidGradleSubproject: false,
    );
  });

  test('plugin example builds with android.newDsl and android.builtInKotlin enabled', () async {
    await testPluginWithNewDslAndBuiltInKotlin(
      template: 'plugin',
      tempDir: tempDirPluginMethodChannels,
    );
  });

  test('FFI plugin example builds with android.newDsl and android.builtInKotlin enabled', () async {
    await testPluginWithNewDslAndBuiltInKotlin(template: 'plugin_ffi', tempDir: tempDirPluginFfi);
  });
}
