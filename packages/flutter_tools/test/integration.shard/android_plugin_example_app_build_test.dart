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

  /// Creates a plugin from the `plugin` template in [tempDir] and returns its
  /// example app.
  Directory createPluginExampleApp({required Directory tempDir}) {
    const testName = 'plugin_test';
    final ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'create',
      '--template=plugin',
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

  /// Copies the checked-in legacy FFI plugin fixture into [tempDir], creates an
  /// Android example app that depends on it, and returns the example app.
  Directory createFfiPluginExampleApp({required Directory tempDir}) {
    final Directory fixtureSource = fileSystem
        .directory(getFlutterRoot())
        .childDirectory('dev')
        .childDirectory('integration_tests')
        .childDirectory('ffi_plugin');
    final Directory pluginDir = tempDir.childDirectory('ffi_plugin');
    copyDirectory(
      fixtureSource,
      pluginDir,
      shouldCopyDirectory: (Directory dir) =>
          dir.basename != '.dart_tool' && dir.basename != 'build',
    );
    final File pluginPubspec = pluginDir.childFile('pubspec.yaml');
    pluginPubspec.writeAsStringSync(
      pluginPubspec.readAsStringSync().replaceAll(
        RegExp(r'^resolution: workspace\r?\n', multiLine: true),
        '',
      ),
    );
    final ProcessResult result = processManager.runSync(<String>[
      flutterBin,
      ...getLocalEngineArguments(),
      'create',
      '--template=app',
      '--platforms=android',
      'example',
    ], workingDirectory: pluginDir.path);
    if (result.exitCode != 0) {
      throw Exception(
        'flutter create failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
      );
    }
    final Directory exampleDir = pluginDir.childDirectory('example');
    final File examplePubspec = exampleDir.childFile('pubspec.yaml');
    final String pubspecContent = examplePubspec.readAsStringSync().replaceAll('\r\n', '\n');
    expect(pubspecContent, contains('\ndependencies:\n'));
    examplePubspec.writeAsStringSync(
      pubspecContent.replaceFirst(
        '\ndependencies:\n',
        '\ndependencies:\n  ffi_plugin:\n    path: ../\n',
      ),
    );
    return exampleDir;
  }

  Future<void> testPlugin({required Directory exampleAppDir, bool isFfiPlugin = false}) async {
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

    if (isFfiPlugin) {
      // Does not support AGP 3.3.0.
      return;
    }

    // The staging build type minifies the app. Check that R8 keeps the plugin
    // classes.
    final Directory exampleAndroidDir = exampleAppDir.childDirectory('android');
    result = processManager.runSync(<String>[
      exampleAndroidDir.childFile(platform.isWindows ? 'gradlew.bat' : 'gradlew').path,
      ':app:assembleStaging',
      '-Ptarget-platform=android-arm',
    ], workingDirectory: exampleAndroidDir.path);
    if (result.exitCode != 0) {
      throw Exception(
        'gradlew :app:assembleStaging failed: ${result.exitCode}\n${result.stderr}\n${result.stdout}',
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

    // Run flutter build apk using AGP 3.3.0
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

  /// Builds [exampleAppDir] as an APK and an app bundle with `android.newDsl`
  /// and `android.builtInKotlin` enabled.
  Future<void> testPluginWithNewDslAndBuiltInKotlin({required Directory exampleAppDir}) async {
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
    await testPlugin(exampleAppDir: createPluginExampleApp(tempDir: tempDirPluginMethodChannels));
  });

  test('FFI plugin example can be built using current Flutter Gradle plugin', () async {
    await testPlugin(
      exampleAppDir: createFfiPluginExampleApp(tempDir: tempDirPluginFfi),
      isFfiPlugin: true,
    );
  });

  test('plugin example builds with android.newDsl and android.builtInKotlin enabled', () async {
    await testPluginWithNewDslAndBuiltInKotlin(
      exampleAppDir: createPluginExampleApp(tempDir: tempDirPluginMethodChannels),
    );
  });

  test('FFI plugin example builds with android.newDsl and android.builtInKotlin enabled', () async {
    await testPluginWithNewDslAndBuiltInKotlin(
      exampleAppDir: createFfiPluginExampleApp(tempDir: tempDirPluginFfi),
    );
  });
}
