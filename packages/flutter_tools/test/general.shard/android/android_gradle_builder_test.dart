// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/application_package.dart';
import 'package:flutter_tools/src/android/gradle.dart';
import 'package:flutter_tools/src/android/gradle_errors.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/common.dart' show ToolExit;
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;
import '../../src/throwing_file_system.dart';

const minimalV2EmbeddingManifest = r'''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:name="${applicationName}">
        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>
</manifest>
''';

void main() {
  group('gradle build', () {
    late BufferLogger logger;
    late FakeAnalytics fakeAnalytics;
    late MemoryFileSystem fileSystem;
    late FakeProcessManager processManager;

    setUp(() {
      processManager = FakeProcessManager.empty();
      logger = BufferLogger.test();
      fileSystem = MemoryFileSystem.test();

      fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
    });

    String sdkPath() => fileSystem.directory('android-sdk').absolute.path;
    String missingSdkPath() => fileSystem.directory('nonexistent-android-sdk').absolute.path;
    String sdkManagerPath({Platform? platform}) => fileSystem.path.join(
      sdkPath(),
      'cmdline-tools',
      'latest',
      'bin',
      (platform ?? FakePlatform()).isWindows ? 'sdkmanager.bat' : 'sdkmanager',
    );
    String sdkLicensesPath() => fileSystem.path.join(sdkPath(), 'licenses');
    String ndkPath(String version) => fileSystem.path.join(sdkPath(), 'ndk', version);
    String apkAnalyzerName() => apkAnalyzerBinaryName(FakePlatform());
    String apkAnalyzerPath() =>
        fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin', apkAnalyzerName());

    AndroidGradleBuilder createBuilder({
      ToolContext? toolContext,
      AndroidContext? androidContext,
      Analytics? analytics,
      Java? java,
      Logger? logger,
      ProcessManager? processManager,
      Artifacts? artifacts,
      GradleUtils? gradleUtils,
      Platform? platform,
      AndroidStudio? androidStudio,
      AndroidSdk? androidSdk,
    }) {
      final ToolContext resolvedToolContext =
          toolContext ??
          FakeToolContext(
            logger: logger,
            processManager: processManager,
            fs: fileSystem,
            artifacts: artifacts,
            platform: platform,
            cache: Cache.test(
              flutterRoot: '/',
              fileSystem: fileSystem,
              processManager: processManager ?? FakeProcessManager.any(),
            ),
          );
      return AndroidGradleBuilder.fromContexts(
        toolContext: resolvedToolContext,
        androidContext:
            androidContext ??
            FakeAndroidContext(
              java: java,
              gradleUtils: gradleUtils,
              androidStudio: androidStudio,
              androidSdk:
                  androidSdk ??
                  AndroidSdk(
                    resolvedToolContext.fs.directory(missingSdkPath()),
                    java: FakeJava(),
                    toolContext: resolvedToolContext,
                  ),
            ),
        analytics: analytics ?? fakeAnalytics,
      );
    }

    for (final operatingSystem in <String>['linux', 'windows']) {
      test(
        'build apk passes sdkmanager path, sdk root, and validated installed ndk versions to gradle on $operatingSystem',
        () async {
          final platform = FakePlatform(operatingSystem: operatingSystem);
          fileSystem.directory(sdkPath()).createSync(recursive: true);
          fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
          fileSystem.file(sdkManagerPath(platform: platform)).createSync(recursive: true);
          fileSystem
              .directory(ndkPath('29.0.13846066'))
              .childFile('source.properties')
              .createSync(recursive: true);
          fileSystem.directory(ndkPath('29.0.13846066-bad')).createSync(recursive: true);
          final sdk = AndroidSdk(
            fileSystem.directory(sdkPath()),
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              platform: platform,
              processManager: processManager,
            ),
          );
          final AndroidGradleBuilder builder = createBuilder(
            java: FakeJava(),
            logger: logger,
            processManager: processManager,
            artifacts: Artifacts.test(),
            analytics: fakeAnalytics,
            gradleUtils: FakeGradleUtils(),
            platform: platform,
            androidStudio: FakeAndroidStudio(),
            androidSdk: sdk,
          );
          processManager.addCommand(
            FakeCommand(
              command: <String>[
                'gradlew',
                '-q',
                '-Ptarget-platform=android-arm,android-arm64,android-x64',
                '-Ptarget=lib/main.dart',
                '-Pbase-application-name=android.app.Application',
                '-Pdart-obfuscation=false',
                '-Ptrack-widget-creation=false',
                '-Ptree-shake-icons=false',
                '-Pflutter.androidSdkRoot=${sdkPath()}',
                '-Pflutter.installedNdkVersions=29.0.13846066',
                '-Pflutter.sdkManagerPath=${sdkManagerPath(platform: platform)}',
                'assembleDevRelease',
              ],
            ),
          );

          fileSystem.file('android/gradlew').createSync(recursive: true);
          fileSystem
              .directory('android')
              .childFile('gradle.properties')
              .createSync(recursive: true);
          fileSystem.file('android/build.gradle').createSync(recursive: true);
          fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
            ..createSync(recursive: true)
            ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
          fileSystem
              .directory('build')
              .childDirectory('app')
              .childDirectory('outputs')
              .childDirectory('flutter-apk')
              .childFile('app-dev-release.apk')
              .createSync(recursive: true);

          final FlutterProject project = FlutterProject.fromDirectoryTest(
            fileSystem.currentDirectory,
          );
          project.android.appManifestFile
            ..createSync(recursive: true)
            ..writeAsStringSync(minimalV2EmbeddingManifest);

          await builder.buildGradleApp(
            project: project,
            androidBuildInfo: const AndroidBuildInfo(
              BuildInfo(
                BuildMode.release,
                'dev',
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
              ),
            ),
            target: 'lib/main.dart',
            isBuildingBundle: false,
            configOnly: false,
            localGradleErrors: const <GradleHandledError>[],
          );

          expect(processManager, hasNoRemainingExpectations);
        },
      );
    }

    test('build apk keeps skip dependency checks on the main gradle invocation when ndk provisioning is unavailable', () async {
      fileSystem.directory(sdkPath()).createSync(recursive: true);
      fileSystem.file(sdkManagerPath()).createSync(recursive: true);
      final sdk = AndroidSdk(
        fileSystem.directory(sdkPath()),
        java: FakeJava(),
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
        androidSdk: sdk,
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-PskipDependencyChecks=true',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Pflutter.androidSdkRoot=${sdkPath()}',
            '-Pflutter.installedNdkVersions=',
            'assembleDevRelease',
          ],
        ),
      );

      fileSystem.file('android/gradlew').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      fileSystem
          .directory('build')
          .childDirectory('app')
          .childDirectory('outputs')
          .childDirectory('flutter-apk')
          .childFile('app-dev-release.apk')
          .createSync(recursive: true);

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildGradleApp(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            'dev',
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
            androidGradleConfig: AndroidGradleConfig(skipBuildDependencyValidation: true),
          ),
        ),
        target: 'lib/main.dart',
        isBuildingBundle: false,
        configOnly: false,
        localGradleErrors: const <GradleHandledError>[],
      );

      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'build apk passes releaseManifestEngineShellArgs to gradle as a base64 encoded JSON string',
      () async {
        const engineShellArgs = <String>['--enable-impeller=true', '--trace-skia'];
        final String base64EngineShellArgs = base64Encode(utf8.encode(jsonEncode(engineShellArgs)));

        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem.file(sdkManagerPath()).createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-q',
              '-Ptarget-platform=android-arm,android-arm64,android-x64',
              '-Pflutter.engineShellArgs=$base64EngineShellArgs',
              '-Ptarget=lib/main.dart',
              '-Pbase-application-name=android.app.Application',
              '-Pdart-obfuscation=false',
              '-Ptrack-widget-creation=false',
              '-Ptree-shake-icons=false',
              '-Pflutter.androidSdkRoot=${sdkPath()}',
              '-Pflutter.installedNdkVersions=',
              'assembleRelease',
            ],
          ),
        );

        fileSystem.file('android/gradlew').createSync(recursive: true);
        fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
        fileSystem.file('android/build.gradle').createSync(recursive: true);
        fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
        fileSystem
            .directory('build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('flutter-apk')
            .childFile('app-release.apk')
            .createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
            releaseManifestEngineShellArgs: engineShellArgs,
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test(
      'build apk passes an empty installed ndk version list when no valid ndks are installed',
      () async {
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
        fileSystem.file(sdkManagerPath()).createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-q',
              '-Ptarget-platform=android-arm,android-arm64,android-x64',
              '-Ptarget=lib/main.dart',
              '-Pbase-application-name=android.app.Application',
              '-Pdart-obfuscation=false',
              '-Ptrack-widget-creation=false',
              '-Ptree-shake-icons=false',
              '-Pflutter.androidSdkRoot=${sdkPath()}',
              '-Pflutter.installedNdkVersions=',
              '-Pflutter.sdkManagerPath=${sdkManagerPath()}',
              'assembleDevRelease',
            ],
          ),
        );

        fileSystem.file('android/gradlew').createSync(recursive: true);
        fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
        fileSystem.file('android/build.gradle').createSync(recursive: true);
        fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
        fileSystem
            .directory('build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('flutter-apk')
            .childFile('app-dev-release.apk')
            .createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              'dev',
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('Can immediately tool exit on recognized exit code/stderr', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
          exitCode: 1,
          stderr: '\nSome gradle message\n',
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      var handlerCalled = false;
      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: <GradleHandledError>[
            GradleHandledError(
              test: (String line) {
                return line.contains('Some gradle message');
              },
              handler:
                  ({
                    required GradleUtils gradleUtils,
                    required String line,
                    required FlutterProject project,
                    required ToolContext toolContext,
                    required bool usesAndroidX,
                    Java? java,
                  }) async {
                    handlerCalled = true;
                    return GradleBuildStatus.exit;
                  },
              eventLabel: 'random-event-label',
            ),
          ],
        );
      }, throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'));

      expect(handlerCalled, isTrue);

      expect(
        fakeAnalytics.sentEvents,
        containsAll(<Event>[
          Event.flutterBuildInfo(
            label: 'app-not-using-android-x',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: null',
          ),
          Event.flutterBuildInfo(
            label: 'gradle-random-event-label-failure',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: null',
          ),
        ]),
      );

      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'gradle',
        ),
        true,
      );
    });

    test('Verbose mode for APKs includes Gradle stacktrace and sets debug log level', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: BufferLogger.test(verbose: true),
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '--full-stacktrace',
            '--info',
            '-Pverbose=true',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      fileSystem
          .directory('build')
          .childDirectory('app')
          .childDirectory('outputs')
          .childDirectory('flutter-apk')
          .childFile('app-release.apk')
          .createSync(recursive: true);

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildGradleApp(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        target: 'lib/main.dart',
        isBuildingBundle: false,
        configOnly: false,
        localGradleErrors: <GradleHandledError>[],
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('Can retry build on recognized exit code/stderr', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );

      const fakeCmd = FakeCommand(
        command: <String>[
          'gradlew',
          '-q',
          '-Ptarget-platform=android-arm,android-arm64,android-x64',
          '-Ptarget=lib/main.dart',
          '-Pbase-application-name=android.app.Application',
          '-Pdart-obfuscation=false',
          '-Ptrack-widget-creation=false',
          '-Ptree-shake-icons=false',
          'assembleRelease',
        ],
        exitCode: 1,
        stderr: '\nSome gradle message\n',
      );

      processManager.addCommand(fakeCmd);

      const maxRetries = 2;
      for (var i = 0; i < maxRetries; i++) {
        processManager.addCommand(fakeCmd);
      }

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      var testFnCalled = 0;
      await expectLater(() async {
        await builder.buildGradleApp(
          maxRetries: maxRetries,
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: <GradleHandledError>[
            GradleHandledError(
              test: (String line) {
                if (line.contains('Some gradle message')) {
                  testFnCalled++;
                  return true;
                }
                return false;
              },
              handler:
                  ({
                    required GradleUtils gradleUtils,
                    required String line,
                    required FlutterProject project,
                    required ToolContext toolContext,
                    required bool usesAndroidX,
                    Java? java,
                  }) async {
                    return GradleBuildStatus.retry;
                  },
              eventLabel: 'random-event-label',
            ),
          ],
        );
      }, throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'));

      expect(logger.statusText, contains('Retrying Gradle Build: #1, wait time: 100ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #2, wait time: 200ms'));

      expect(testFnCalled, equals(maxRetries + 1));
      expect(fakeAnalytics.sentEvents, hasLength(9));
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'gradle-random-event-label-failure',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: null',
          ),
        ),
      );
    });

    test('Gradle build retries with exponential backoff capped at kMaxRetryTime', () {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );

      const fakeCmd = FakeCommand(
        command: <String>[
          'gradlew',
          '-q',
          '-Ptarget-platform=android-arm,android-arm64,android-x64',
          '-Ptarget=lib/main.dart',
          '-Pbase-application-name=android.app.Application',
          '-Pdart-obfuscation=false',
          '-Ptrack-widget-creation=false',
          '-Ptree-shake-icons=false',
          'assembleRelease',
        ],
        exitCode: 1,
        stderr: '\nSome gradle message\n',
      );

      const maxRetries = 8;
      processManager.addCommand(fakeCmd); // Initial attempt
      for (var i = 0; i < maxRetries; i++) {
        processManager.addCommand(fakeCmd); // Retries
      }

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      fakeAsync((FakeAsync async) {
        expect(
          builder.buildGradleApp(
            maxRetries: maxRetries,
            project: project,
            androidBuildInfo: const AndroidBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
              ),
            ),
            target: 'lib/main.dart',
            isBuildingBundle: false,
            configOnly: false,
            localGradleErrors: <GradleHandledError>[
              GradleHandledError(
                test: (String line) => line.contains('Some gradle message'),
                handler:
                    ({
                      required GradleUtils gradleUtils,
                      required String line,
                      required FlutterProject project,
                      required ToolContext toolContext,
                      required bool usesAndroidX,
                      Java? java,
                    }) async {
                      return GradleBuildStatus.retry;
                    },
                eventLabel: 'random-event-label',
              ),
            ],
          ),
          throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'),
        );

        // Trigger initial build and all 8 retries step-by-step by elapsing simulated time.
        // Wait times are: 100ms, 200ms, 400ms, 800ms, 1600ms, 3200ms, 6400ms, 10000ms (capped!)
        async.elapse(const Duration(milliseconds: 100));
        async.elapse(const Duration(milliseconds: 200));
        async.elapse(const Duration(milliseconds: 400));
        async.elapse(const Duration(milliseconds: 800));
        async.elapse(const Duration(milliseconds: 1600));
        async.elapse(const Duration(milliseconds: 3200));
        async.elapse(const Duration(milliseconds: 6400));
        async.elapse(const Duration(milliseconds: 10000));
        async.flushMicrotasks();
      });

      expect(logger.statusText, contains('Retrying Gradle Build: #1, wait time: 100ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #2, wait time: 200ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #3, wait time: 400ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #4, wait time: 800ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #5, wait time: 1600ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #6, wait time: 3200ms'));
      expect(logger.statusText, contains('Retrying Gradle Build: #7, wait time: 6400ms'));
      expect(
        logger.statusText,
        contains('Retrying Gradle Build: #8, wait time: 10000ms'),
      ); // Correctly capped!
    });

    test('Converts recognized ProcessExceptions into tools exits', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
          exitCode: 1,
          stderr: '\nSome gradle message\n',
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      var handlerCalled = false;
      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: <GradleHandledError>[
            GradleHandledError(
              test: (String line) {
                return line.contains('Some gradle message');
              },
              handler:
                  ({
                    required GradleUtils gradleUtils,
                    required String line,
                    required FlutterProject project,
                    required ToolContext toolContext,
                    required bool usesAndroidX,
                    Java? java,
                  }) async {
                    handlerCalled = true;
                    return GradleBuildStatus.exit;
                  },
              eventLabel: 'random-event-label',
            ),
          ],
        );
      }, throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'));

      expect(handlerCalled, isTrue);

      expect(fakeAnalytics.sentEvents, hasLength(3));
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'gradle-random-event-label-failure',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: null',
          ),
        ),
      );
    });

    test('rethrows unrecognized ProcessException', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
          exitCode: 1,
          onRun: (_) {
            throw const ProcessException('', <String>[], 'Unrecognized');
          },
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsProcessException());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('logs success event after a successful retry', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
          exitCode: 1,
          stderr: '\nnSome gradle message\n',
        ),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      fileSystem
          .directory('build')
          .childDirectory('app')
          .childDirectory('outputs')
          .childDirectory('flutter-apk')
          .childFile('app-release.apk')
          .createSync(recursive: true);

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildGradleApp(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        target: 'lib/main.dart',
        isBuildingBundle: false,
        configOnly: false,
        localGradleErrors: <GradleHandledError>[
          GradleHandledError(
            test: (String line) {
              return line.contains('Some gradle message');
            },
            handler:
                ({
                  required GradleUtils gradleUtils,
                  required String line,
                  required FlutterProject project,
                  required ToolContext toolContext,
                  required bool usesAndroidX,
                  Java? java,
                }) async {
                  return GradleBuildStatus.retry;
                },
            eventLabel: 'random-event-label',
          ),
        ],
      );

      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'gradle-random-event-label-success',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: null',
          ),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('performs code size analysis and sends analytics', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(environment: <String, String>{'HOME': '/home'}),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Pcode-size-directory=foo',
            'assembleRelease',
          ],
        ),
      );

      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final archive = Archive()
        ..addFile(ArchiveFile('AndroidManifest.xml', 100, List<int>.filled(100, 0)))
        ..addFile(ArchiveFile('META-INF/CERT.RSA', 10, List<int>.filled(10, 0)))
        ..addFile(ArchiveFile('META-INF/CERT.SF', 10, List<int>.filled(10, 0)))
        ..addFile(ArchiveFile('lib/arm64-v8a/libapp.so', 50, List<int>.filled(50, 0)))
        ..addFile(ArchiveFile('lib/arm64-v8a/libflutter.so', 50, List<int>.filled(50, 0)));

      fileSystem
          .directory('build')
          .childDirectory('app')
          .childDirectory('outputs')
          .childDirectory('flutter-apk')
          .childFile('app-release.apk')
        ..createSync(recursive: true)
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);

      fileSystem.file('foo/snapshot.arm64-v8a.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'''
[
  {
    "l": "dart:_internal",
    "c": "SubListIterable",
    "n": "[Optimized] skip",
    "s": 2400
  }
]''');
      fileSystem.file('foo/trace.arm64-v8a.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildGradleApp(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            codeSizeDirectory: 'foo',
            packageConfigPath: '.dart_tool/package_config.json',
          ),
          targetArchs: <CpuArch>[CpuArch.arm64],
        ),
        target: 'lib/main.dart',
        isBuildingBundle: false,
        configOnly: false,
        localGradleErrors: <GradleHandledError>[],
      );

      expect(fakeAnalytics.sentEvents, contains(Event.codeSizeAnalysis(platform: 'apk')));
    });

    group('Appbundle debug symbol tests', () {
      List<String> commonCommandPortion() => <String>[
        'gradlew',
        '-q',
        '-Ptarget-platform=android-arm64,android-arm,android-x64',
        '-Ptarget=lib/main.dart',
        '-Pbase-application-name=android.app.Application',
        '-Pdart-obfuscation=false',
        '-Ptrack-widget-creation=false',
        '-Ptree-shake-icons=false',
        '-Pflutter.androidSdkRoot=${sdkPath()}',
        '-Pflutter.installedNdkVersions=',
      ];

      // Output from `<android_sdk_root>/tools/bin/apkanalyzer files list <aab>`
      // on an aab not containing debug symbols.
      const apkanalyzerOutputWithoutSymFiles = r'''
/
/META-INF/
/META-INF/MANIFEST.MF
/META-INF/ANDROIDD.RSA
/META-INF/ANDROIDD.SF
/base/
/base/root/
/base/root/kotlin/
/base/root/kotlin/reflect/
/base/root/kotlin/reflect/reflect.kotlin_builtins
/base/root/kotlin/ranges/
/base/root/kotlin/ranges/ranges.kotlin_builtins
/base/root/kotlin/kotlin.kotlin_builtins
/base/root/kotlin/internal/
/base/root/kotlin/internal/internal.kotlin_builtins
/base/root/kotlin/coroutines/
/base/root/kotlin/coroutines/coroutines.kotlin_builtins
/base/root/kotlin/collections/
/base/root/kotlin/collections/collections.kotlin_builtins
/base/root/kotlin/annotation/
/base/root/kotlin/annotation/annotation.kotlin_builtins
/base/root/kotlin-tooling-metadata.json
/base/root/META-INF/
/base/root/META-INF/version-control-info.textproto
/base/root/META-INF/services/
/base/root/META-INF/services/i0.b
/base/root/META-INF/services/i0.a
/base/root/META-INF/kotlinx_coroutines_core.version
/base/root/META-INF/kotlinx_coroutines_android.version
/base/root/META-INF/com/
/base/root/META-INF/com/android/
/base/root/META-INF/com/android/build/
/base/root/META-INF/com/android/build/gradle/
/base/root/META-INF/com/android/build/gradle/app-metadata.properties
/base/root/META-INF/androidx.window_window.version
/base/root/META-INF/androidx.window_window-java.version
/base/root/META-INF/androidx.window.extensions.core_core.version
/base/root/META-INF/androidx.viewpager_viewpager.version
/base/root/META-INF/androidx.versionedparcelable_versionedparcelable.version
/base/root/META-INF/androidx.tracing_tracing.version
/base/root/META-INF/androidx.startup_startup-runtime.version
/base/root/META-INF/androidx.savedstate_savedstate.version
/base/root/META-INF/androidx.profileinstaller_profileinstaller.version
/base/root/META-INF/androidx.loader_loader.version
/base/root/META-INF/androidx.lifecycle_lifecycle-viewmodel.version
/base/root/META-INF/androidx.lifecycle_lifecycle-viewmodel-savedstate.version
/base/root/META-INF/androidx.lifecycle_lifecycle-runtime.version
/base/root/META-INF/androidx.lifecycle_lifecycle-process.version
/base/root/META-INF/androidx.lifecycle_lifecycle-livedata.version
/base/root/META-INF/androidx.lifecycle_lifecycle-livedata-core.version
/base/root/META-INF/androidx.lifecycle_lifecycle-livedata-core-ktx.version
/base/root/META-INF/androidx.interpolator_interpolator.version
/base/root/META-INF/androidx.fragment_fragment.version
/base/root/META-INF/androidx.customview_customview.version
/base/root/META-INF/androidx.core_core.version
/base/root/META-INF/androidx.core_core-ktx.version
/base/root/META-INF/androidx.arch.core_core-runtime.version
/base/root/META-INF/androidx.annotation_annotation-experimental.version
/base/root/META-INF/androidx.activity_activity.version
/base/root/DebugProbesKt.bin
/base/resources.pb
/base/res/
/base/res/mipmap-xxxhdpi-v4/
/base/res/mipmap-xxxhdpi-v4/ic_launcher.png
/base/res/mipmap-xxhdpi-v4/
/base/res/mipmap-xxhdpi-v4/ic_launcher.png
/base/res/mipmap-xhdpi-v4/
/base/res/mipmap-xhdpi-v4/ic_launcher.png
/base/res/mipmap-mdpi-v4/
/base/res/mipmap-mdpi-v4/ic_launcher.png
/base/res/mipmap-hdpi-v4/
/base/res/mipmap-hdpi-v4/ic_launcher.png
/base/res/drawable-v21/
/base/res/drawable-v21/launch_background.xml
/base/native.pb
/base/manifest/
/base/manifest/AndroidManifest.xml
/base/lib/
/base/lib/x86_64/
/base/lib/x86_64/libflutter.so
/base/lib/x86_64/libapp.so
/base/lib/armeabi-v7a/
/base/lib/armeabi-v7a/libflutter.so
/base/lib/armeabi-v7a/libapp.so
/base/lib/arm64-v8a/
/base/lib/arm64-v8a/libflutter.so
/base/lib/arm64-v8a/libapp.so
/base/dex/
/base/dex/classes.dex
/base/assets/
/base/assets/flutter_assets/
/base/assets/flutter_assets/shaders/
/base/assets/flutter_assets/shaders/ink_sparkle.frag
/base/assets/flutter_assets/packages/
/base/assets/flutter_assets/packages/cupertino_icons/
/base/assets/flutter_assets/packages/cupertino_icons/assets/
/base/assets/flutter_assets/packages/cupertino_icons/assets/CupertinoIcons.ttf
/base/assets/flutter_assets/fonts/
/base/assets/flutter_assets/fonts/MaterialIcons-Regular.otf
/base/assets/flutter_assets/NativeAssetsManifest.json
/base/assets/flutter_assets/NOTICES.Z
/base/assets/flutter_assets/FontManifest.json
/base/assets/flutter_assets/AssetManifest.bin
/base/assets.pb
/BundleConfig.pb
/BUNDLE-METADATA/
/BUNDLE-METADATA/com.android.tools.build.profiles/
/BUNDLE-METADATA/com.android.tools.build.profiles/baseline.profm
/BUNDLE-METADATA/com.android.tools.build.profiles/baseline.prof
/BUNDLE-METADATA/com.android.tools.build.obfuscation/
/BUNDLE-METADATA/com.android.tools.build.obfuscation/proguard.map
/BUNDLE-METADATA/com.android.tools.build.libraries/
/BUNDLE-METADATA/com.android.tools.build.libraries/dependencies.pb
/BUNDLE-METADATA/com.android.tools.build.gradle/
/BUNDLE-METADATA/com.android.tools.build.gradle/app-metadata.properties
''';

      // Output from `<android_sdk_root>/tools/bin/apkanalyzer files list <aab>`
      // on an aab containing debug symbols.
      const String apkanalyzerOutputWithSymFiles =
          apkanalyzerOutputWithoutSymFiles +
          r'''
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/libflutter.so.sym
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/libapp.so.sym
''';

      // Output from `<android_sdk_root>/tools/bin/apkanalyzer files list <aab>`
      // on an aab containing the debug info and symbol tables.
      const String apkanalyzerOutputWithDebugInfoAndSymFiles =
          apkanalyzerOutputWithoutSymFiles +
          r'''
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/libflutter.so.dbg
/BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/libapp.so.dbg
''';

      void createSharedGradleFiles() {
        fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

        fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

        fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      }

      File createAabFile(BuildMode buildMode) {
        final File aabFile = fileSystem
            .directory('/build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('bundle')
            .childDirectory('$buildMode')
            .childFile('app-$buildMode.aab');

        aabFile.createSync(recursive: true);

        return aabFile;
      }

      test('build succeeds when debug symbols present for at least one architecture', () async {
        final platform = FakePlatform(environment: <String, String>{'HOME': '/home'});
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem
            .directory(fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin'))
            .childFile(apkAnalyzerName())
            .createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: platform,
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(command: List<String>.of(commonCommandPortion())..add('bundleRelease')),
        );

        createSharedGradleFiles();
        final File aabFile = createAabFile(BuildMode.release);

        processManager.addCommand(
          FakeCommand(
            command: <String>[apkAnalyzerPath(), 'files', 'list', aabFile.path],
            stdout: apkanalyzerOutputWithSymFiles,
          ),
        );

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
            targetArchs: <CpuArch>[CpuArch.arm64, CpuArch.armv7, CpuArch.x64],
          ),
          target: 'lib/main.dart',
          isBuildingBundle: true,
          configOnly: false,
          localGradleErrors: <GradleHandledError>[],
        );
      });

      test(
        'build succeeds when debug info and symbol tables present for at least one architecture',
        () async {
          final platform = FakePlatform(environment: <String, String>{'HOME': '/home'});
          fileSystem.directory(sdkPath()).createSync(recursive: true);
          fileSystem
              .directory(fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin'))
              .childFile(apkAnalyzerName())
              .createSync(recursive: true);
          final sdk = AndroidSdk(
            fileSystem.directory(sdkPath()),
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              platform: platform,
              processManager: processManager,
            ),
          );
          final AndroidGradleBuilder builder = createBuilder(
            java: FakeJava(),
            logger: logger,
            processManager: processManager,
            artifacts: Artifacts.test(),
            analytics: fakeAnalytics,
            gradleUtils: FakeGradleUtils(),
            platform: platform,
            androidStudio: FakeAndroidStudio(),
            androidSdk: sdk,
          );
          processManager.addCommand(
            FakeCommand(command: List<String>.of(commonCommandPortion())..add('bundleRelease')),
          );

          createSharedGradleFiles();
          final File aabFile = createAabFile(BuildMode.release);

          processManager.addCommand(
            FakeCommand(
              command: <String>[apkAnalyzerPath(), 'files', 'list', aabFile.path],
              stdout: apkanalyzerOutputWithDebugInfoAndSymFiles,
            ),
          );

          final FlutterProject project = FlutterProject.fromDirectoryTest(
            fileSystem.currentDirectory,
          );
          project.android.appManifestFile
            ..createSync(recursive: true)
            ..writeAsStringSync(minimalV2EmbeddingManifest);

          await builder.buildGradleApp(
            project: project,
            androidBuildInfo: const AndroidBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
              ),
              targetArchs: <CpuArch>[CpuArch.arm64, CpuArch.armv7, CpuArch.x64],
            ),
            target: 'lib/main.dart',
            isBuildingBundle: true,
            configOnly: false,
            localGradleErrors: <GradleHandledError>[],
          );
        },
      );

      test('building a debug aab does not invoke apkanalyzer', () async {
        final platform = FakePlatform(environment: <String, String>{'HOME': '/home'});
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem
            .directory(fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin'))
            .childFile(apkAnalyzerName())
            .createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: platform,
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(command: List<String>.of(commonCommandPortion())..add('bundleDebug')),
        );

        createSharedGradleFiles();
        createAabFile(BuildMode.debug);

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.debug,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
            targetArchs: <CpuArch>[CpuArch.arm64, CpuArch.armv7, CpuArch.x64],
          ),
          target: 'lib/main.dart',
          isBuildingBundle: true,
          configOnly: false,
          localGradleErrors: <GradleHandledError>[],
        );
      });

      test('throws tool exit for missing debug symbols when building release app bundle', () async {
        final platform = FakePlatform(environment: <String, String>{'HOME': '/home'});
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem
            .directory(fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin'))
            .childFile(apkAnalyzerName())
            .createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: platform,
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(command: List<String>.of(commonCommandPortion())..add('bundleRelease')),
        );

        createSharedGradleFiles();
        final File aabFile = createAabFile(BuildMode.release);

        processManager.addCommand(
          FakeCommand(
            command: <String>[
              sdk.getCmdlineToolsPath(apkAnalyzerName())!,
              'files',
              'list',
              aabFile.path,
            ],
            stdout: apkanalyzerOutputWithoutSymFiles,
          ),
        );

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await expectLater(
          () async => builder.buildGradleApp(
            project: project,
            androidBuildInfo: const AndroidBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
              ),
              targetArchs: <CpuArch>[CpuArch.arm64, CpuArch.armv7, CpuArch.x64],
            ),
            target: 'lib/main.dart',
            isBuildingBundle: true,
            configOnly: false,
            localGradleErrors: <GradleHandledError>[],
          ),
          throwsToolExit(message: failedToStripDebugSymbolsErrorMessage),
        );
      });

      test('build aab in release mode fails when apkanalyzer exit code is non zero', () async {
        final platform = FakePlatform(environment: <String, String>{'HOME': '/home'});
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem
            .directory(fileSystem.path.join(sdkPath(), 'cmdline-tools', 'latest', 'bin'))
            .childFile(apkAnalyzerName())
            .createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: platform,
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(command: List<String>.of(commonCommandPortion())..add('bundleRelease')),
        );

        createSharedGradleFiles();
        final File aabFile = createAabFile(BuildMode.release);

        processManager.addCommand(
          FakeCommand(
            command: <String>[
              sdk.getCmdlineToolsPath(apkAnalyzerName())!,
              'files',
              'list',
              aabFile.path,
            ],
            exitCode: 1,
            stdout: apkanalyzerOutputWithSymFiles,
          ),
        );

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        await expectLater(
          () async => builder.buildGradleApp(
            project: project,
            androidBuildInfo: const AndroidBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
              ),
              targetArchs: <CpuArch>[CpuArch.arm64, CpuArch.armv7, CpuArch.x64],
            ),
            target: 'lib/main.dart',
            isBuildingBundle: true,
            configOnly: false,
            localGradleErrors: <GradleHandledError>[],
          ),
          throwsToolExit(message: failedToStripDebugSymbolsErrorMessage),
        );
      });
    });

    test('indicates that an APK has been built successfully', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );
      fileSystem.directory('android').childFile('build.gradle').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);

      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      fileSystem
          .directory('build')
          .childDirectory('app')
          .childDirectory('outputs')
          .childDirectory('flutter-apk')
          .childFile('app-release.apk')
          .createSync(recursive: true);

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildGradleApp(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        target: 'lib/main.dart',
        isBuildingBundle: false,
        configOnly: false,
        localGradleErrors: const <GradleHandledError>[],
      );

      expect(
        logger.statusText,
        contains('Built build/app/outputs/flutter-apk/app-release.apk (0.0MB)'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('Uses namespace attribute if manifest lacks a package attribute', () async {
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      final AndroidSdk sdk = FakeAndroidSdk();

      fileSystem
          .directory(project.android.hostAppGradleRoot)
          .childFile('build.gradle')
          .createSync(recursive: true);

      fileSystem
          .directory(project.android.hostAppGradleRoot)
          .childDirectory('app')
          .childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
apply from: irrelevant/flutter.gradle

android {
    namespace 'com.example.foo'
}
''');

      fileSystem
          .directory(project.android.hostAppGradleRoot)
          .childDirectory('app')
          .childDirectory('src')
          .childDirectory('main')
          .childFile('AndroidManifest.xml')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:label="namespacetest"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity
            android:name=".MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
''');

      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        androidSdk: sdk,
        buildInfo: const BuildInfo(
          BuildMode.debug,
          null,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        toolContext: FakeToolContext(
          config: Config.test(),
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
          processUtils: ProcessUtils(processManager: processManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );

      expect(androidApk?.id, 'com.example.foo');
    });

    test('can call custom gradle task getBuildOptions and parse the result', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>['gradlew', '-q', 'printBuildVariants'],
          stdout: '''
BuildVariant: freeDebug
BuildVariant: paidDebug
BuildVariant: freeRelease
BuildVariant: paidRelease
BuildVariant: freeProfile
BuildVariant: paidProfile
        ''',
        ),
      );
      final List<String> actual = await builder.getBuildVariants(
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      );
      expect(actual, <String>[
        'freeDebug',
        'paidDebug',
        'freeRelease',
        'paidRelease',
        'freeProfile',
        'paidProfile',
      ]);

      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'print',
          variableName: 'android build variants',
        ),
        true,
      );
    });

    test('getBuildOptions returns empty list if gradle returns error', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>['gradlew', '-q', 'printBuildVariants'],
          stderr: '''
Gradle Crashed
        ''',
          exitCode: 1,
        ),
      );
      final List<String> actual = await builder.getBuildVariants(
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      );
      expect(actual, const <String>[]);
    });

    test(
      'can call custom gradle task outputFreeDebugAppLinkSettings and parse the result',
      () async {
        final String expectedOutputPath;
        expectedOutputPath = fileSystem.path.join(
          '/build/deeplink_data',
          'app-link-settings-freeDebug.json',
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
        );
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-q',
              '-PoutputPath=$expectedOutputPath',
              'outputFreeDebugAppLinkSettings',
            ],
          ),
        );
        await builder.outputsAppLinkSettings(
          'freeDebug',
          project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        );

        expect(
          analyticsTimingEventExists(
            sentEvents: fakeAnalytics.sentEvents,
            workflow: 'outputs',
            variableName: 'app link settings',
          ),
          true,
        );
      },
    );

    test("doesn't indicate how to consume an AAR when printHowToConsumeAar is false", () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarRelease',
          ],
        ),
      );

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await builder.buildGradleAar(
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        outputDirectory: fileSystem.directory('build/'),
        target: '',
        buildNumber: '1.0',
      );

      expect(logger.statusText, contains('Built build/outputs/repo'));
      expect(logger.statusText.contains('Consuming the Module'), isFalse);
      expect(processManager, hasNoRemainingExpectations);

      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'build',
          variableName: 'gradle-aar',
        ),
        true,
      );
    });

    test(
      'build aar passes sdkmanager path, sdk root, and validated installed ndk versions to gradle',
      () async {
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
        fileSystem.file(sdkManagerPath()).createSync(recursive: true);
        fileSystem
            .directory(ndkPath('29.0.13846066'))
            .childFile('source.properties')
            .createSync(recursive: true);
        fileSystem.directory(ndkPath('29.0.13846066-bad')).createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
              '-Pflutter-root=/',
              '-Poutput-dir=build/',
              '-Pis-plugin=false',
              '-PbuildNumber=1.0',
              '-q',
              '-Pdart-obfuscation=false',
              '-Ptrack-widget-creation=false',
              '-Ptree-shake-icons=false',
              '-Pflutter.androidSdkRoot=${sdkPath()}',
              '-Pflutter.installedNdkVersions=29.0.13846066',
              '-Pflutter.sdkManagerPath=${sdkManagerPath()}',
              '-Ptarget-platform=android-arm,android-arm64,android-x64',
              'assembleAarRelease',
            ],
          ),
        );

        final File manifestFile = fileSystem.file('pubspec.yaml');
        manifestFile.createSync(recursive: true);
        manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

        fileSystem.file('.android/gradlew').createSync(recursive: true);
        fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
        fileSystem.file('.android/build.gradle').createSync(recursive: true);
        fileSystem.directory('build/outputs/repo').createSync(recursive: true);

        await builder.buildGradleAar(
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
          outputDirectory: fileSystem.directory('build/'),
          target: '',
          buildNumber: '1.0',
        );

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    // Regression test for https://github.com/flutter/flutter/issues/162649.
    test('buildAar generates tooling for each sub-build for AARs', () async {
      addTearDown(() {
        printOnFailure(logger.statusText);
        printOnFailure(logger.errorText);
      });
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommands(const <FakeCommand>[
        FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=/build/host',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarDebug',
          ],
        ),
        FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=/build/host',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarProfile',
          ],
        ),
        FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=/build/host',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarRelease',
          ],
        ),
      ]);

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/host/outputs/repo').createSync(recursive: true);

      final generateToolingCalls = <(FlutterProject, bool)>[];
      await builder.buildAar(
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        androidBuildInfo: const <AndroidBuildInfo>{
          AndroidBuildInfo(
            BuildInfo(
              BuildMode.debug,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          AndroidBuildInfo(
            BuildInfo(
              BuildMode.profile,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
        },
        target: '',
        buildNumber: '1.0',
        generateTooling: (FlutterProject project, {required bool releaseMode}) async {
          generateToolingCalls.add((project, releaseMode));
        },
      );
      expect(processManager, hasNoRemainingExpectations);

      // Ideally, this should be checked before each invocation to the process,
      // but instead we'll assume it was invoked in the same order as the calls
      // to gradle to keep the scope of this test light.
      expect(generateToolingCalls, hasLength(3));
      expect(
        generateToolingCalls.map(((FlutterProject, bool) call) {
          return call.$2;
        }),
        <bool>[false, false, true],
        reason: 'generateTooling should omit debug metadata for release builds',
      );
    });

    test('Verbose mode for AARs includes Gradle stacktrace and sets debug log level', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: BufferLogger.test(verbose: true),
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '--full-stacktrace',
            '--info',
            '-Pverbose=true',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarRelease',
          ],
        ),
      );

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await builder.buildGradleAar(
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        outputDirectory: fileSystem.directory('build/'),
        target: '',
        buildNumber: '1.0',
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('gradle exit code and stderr is forwarded to tool exit', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=1.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            'assembleAarRelease',
          ],
          exitCode: 108,
          stderr: 'Gradle task assembleAarRelease failed with exit code 108.',
        ),
      );

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await expectLater(
        () async => builder.buildGradleAar(
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
          outputDirectory: fileSystem.directory('build/'),
          target: '',
          buildNumber: '1.0',
        ),
        throwsToolExit(
          exitCode: 108,
          message: 'Gradle task assembleAarRelease failed with exit code 108.',
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build apk uses selected local engine with arm32 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_arm',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_arm',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-arm',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );

      fileSystem.file('out/android_arm/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_arm/armeabi_v7a_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_arm/armeabi_v7a_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_arm/armeabi_v7a_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem.file('out/android_arm/flutter_embedding_release.jar').createSync(recursive: true);
      fileSystem.file('out/android_arm/flutter_embedding_release.pom').createSync(recursive: true);
      fileSystem
          .file('out/android_arm/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      fileSystem.file('android/gradlew').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build apk uses selected local engine with arm64 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_arm64',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_arm64',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-arm64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );

      fileSystem.file('out/android_arm64/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_arm64/arm64_v8a_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_arm64/arm64_v8a_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/arm64_v8a_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.jar')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.pom')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      fileSystem.file('android/gradlew').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build apk uses selected local engine with x64 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_x64',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_x64',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
          exitCode: 1,
        ),
      );

      fileSystem.file('out/android_x64/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_x64/x86_64_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_x64/x86_64_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_x64/x86_64_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem.file('out/android_x64/flutter_embedding_release.jar').createSync(recursive: true);
      fileSystem.file('out/android_x64/flutter_embedding_release.pom').createSync(recursive: true);
      fileSystem
          .file('out/android_x64/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      fileSystem.file('android/gradlew').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('honors --no-android-gradle-daemon setting', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '--no-daemon',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            'assembleRelease',
          ],
        ),
      );
      fileSystem.file('android/gradlew').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              androidGradleConfig: AndroidGradleConfig(gradleDaemon: false),
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('honors --android-project-cache-dir setting', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '--project-cache-dir=/made/up/dir',
            'assembleRelease',
          ],
        ),
      );
      fileSystem.file('android/gradlew').createSync(recursive: true);

      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await expectLater(() async {
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              androidGradleConfig: AndroidGradleConfig(projectCacheDir: '/made/up/dir'),
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
      }, throwsToolExit());
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build aar uses selected local engine with arm32 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_arm',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=2.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_arm',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-arm',
            'assembleAarRelease',
          ],
        ),
      );

      fileSystem.file('out/android_arm/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_arm/armeabi_v7a_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_arm/armeabi_v7a_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_arm/armeabi_v7a_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem.file('out/android_arm/flutter_embedding_release.jar').createSync(recursive: true);
      fileSystem.file('out/android_arm/flutter_embedding_release.pom').createSync(recursive: true);
      fileSystem
          .file('out/android_arm/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.directory('.android/gradle').createSync(recursive: true);
      fileSystem.directory('.android/gradle/wrapper').createSync(recursive: true);
      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);

      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await builder.buildGradleAar(
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        outputDirectory: fileSystem.directory('build/'),
        target: '',
        buildNumber: '2.0',
      );

      expect(
        fileSystem.link(
          'build/outputs/repo/io/flutter/flutter_embedding_release/'
          '1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b/'
          'flutter_embedding_release-1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b.pom',
        ),
        exists,
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build aar uses selected local engine with x64 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_arm64',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=2.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_arm64',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-arm64',
            'assembleAarRelease',
          ],
        ),
      );

      fileSystem.file('out/android_arm64/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_arm64/arm64_v8a_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_arm64/arm64_v8a_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/arm64_v8a_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.jar')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.pom')
          .createSync(recursive: true);
      fileSystem
          .file('out/android_arm64/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.directory('.android/gradle').createSync(recursive: true);
      fileSystem.directory('.android/gradle/wrapper').createSync(recursive: true);
      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await builder.buildGradleAar(
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        outputDirectory: fileSystem.directory('build/'),
        target: '',
        buildNumber: '2.0',
      );

      expect(
        fileSystem.link(
          'build/outputs/repo/io/flutter/flutter_embedding_release/'
          '1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b/'
          'flutter_embedding_release-1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b.pom',
        ),
        exists,
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build aar uses selected local engine on x64 ABI', () async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.testLocalEngine(
          localEngine: 'out/android_x64',
          localEngineHost: 'out/host_release',
        ),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'gradlew',
            '-I=/packages/flutter_tools/gradle/aar_init_script.gradle',
            '-Pflutter-root=/',
            '-Poutput-dir=build/',
            '-Pis-plugin=false',
            '-PbuildNumber=2.0',
            '-q',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Plocal-engine-repo=/.tmp_rand0/flutter_tool_local_engine_repo.rand0',
            '-Plocal-engine-build-mode=release',
            '-Plocal-engine-out=out/android_x64',
            '-Plocal-engine-host-out=out/host_release',
            '-Ptarget-platform=android-x64',
            'assembleAarRelease',
          ],
        ),
      );

      fileSystem.file('out/android_x64/flutter_embedding_release.pom')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<project>
  <version>1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b</version>
  <dependencies>
  </dependencies>
</project>
''');
      fileSystem.file('out/android_x64/x86_64_release.pom').createSync(recursive: true);
      fileSystem.file('out/android_x64/x86_64_release.jar').createSync(recursive: true);
      fileSystem
          .file('out/android_x64/x86_64_release.maven-metadata.xml')
          .createSync(recursive: true);
      fileSystem.file('out/android_x64/flutter_embedding_release.jar').createSync(recursive: true);
      fileSystem.file('out/android_x64/flutter_embedding_release.pom').createSync(recursive: true);
      fileSystem
          .file('out/android_x64/flutter_embedding_release.maven-metadata.xml')
          .createSync(recursive: true);

      final File manifestFile = fileSystem.file('pubspec.yaml');
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
        flutter:
          module:
            androidPackage: com.example.test
        ''');

      fileSystem.directory('.android/gradle').createSync(recursive: true);
      fileSystem.directory('.android/gradle/wrapper').createSync(recursive: true);
      fileSystem.file('.android/gradlew').createSync(recursive: true);
      fileSystem.file('.android/gradle.properties').writeAsStringSync('irrelevant');
      fileSystem.file('.android/build.gradle').createSync(recursive: true);
      fileSystem.directory('build/outputs/repo').createSync(recursive: true);

      await builder.buildGradleAar(
        androidBuildInfo: const AndroidBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
        ),
        project: FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        outputDirectory: fileSystem.directory('build/'),
        target: '',
        buildNumber: '2.0',
      );

      expect(
        fileSystem.link(
          'build/outputs/repo/io/flutter/flutter_embedding_release/'
          '1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b/'
          'flutter_embedding_release-1.0.0-73fd6b049a80bcea2db1f26c7cee434907cd188b.pom',
        ),
        exists,
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('build apk throws ToolExit when Java and Gradle versions are incompatible', () async {
      fileSystem.directory(sdkPath()).createSync(recursive: true);
      fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
      fileSystem.file(sdkManagerPath()).createSync(recursive: true);
      fileSystem
          .directory(ndkPath('29.0.13846066'))
          .childFile('source.properties')
          .createSync(recursive: true);
      fileSystem.directory(ndkPath('29.0.13846066-bad')).createSync(recursive: true);
      final sdk = AndroidSdk(
        fileSystem.directory(sdkPath()),
        java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
        logger: logger,
        processManager: processManager,
        artifacts: Artifacts.test(),
        analytics: fakeAnalytics,
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
        androidStudio: FakeAndroidStudio(),
        androidSdk: sdk,
      );

      // Setup incompatible gradle version (e.g. 8.0 for Java 21) in gradle-wrapper.properties
      fileSystem.file('android/gradle/wrapper/gradle-wrapper.properties')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          r'distributionUrl=https://services.gradle.org/distributions/gradle-8.0-all.zip',
        );

      fileSystem.file('android/gradlew').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      processManager.addCommand(
        FakeCommand(
          command: <String>[
            'gradlew',
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=lib/main.dart',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=false',
            '-Ptree-shake-icons=false',
            '-Pflutter.androidSdkRoot=${sdkPath()}',
            '-Pflutter.installedNdkVersions=29.0.13846066',
            '-Pflutter.sdkManagerPath=${sdkManagerPath()}',
            'assembleDevRelease',
          ],
          exitCode: 1,
        ),
      );

      await expectLater(
        () => builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              'dev',
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        ),
        throwsToolExit(
          message:
              'Gradle build failed due to Java/Gradle incompatibility.\n'
              'The Java version used for the build is 21.0.0, which is incompatible with Gradle 8.0.\n'
              'To fix this, you can either:\n'
              "  1. Upgrade your project's Gradle version (typically in gradle-wrapper.properties to a version matching the range: compatible Gradle versions for Java 21.0.0 are 8.4 or newer).\n"
              '  2. Use a different Java version for Flutter by running `flutter config --jdk-dir=<path>`.',
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    Future<void> runFailedApkBuild({
      required String gradleVersion,
      required _FailingGradleProcessManager failingProcessManager,
    }) async {
      final AndroidGradleBuilder builder = createBuilder(
        java: FakeJava(),
        logger: logger,
        processManager: failingProcessManager,
        artifacts: Artifacts.test(),
        gradleUtils: FakeGradleUtils(),
        platform: FakePlatform(),
      );

      // Java .properties files escape ':' as '\:' (matching what Gradle writes).
      fileSystem.file('android/gradle/wrapper/gradle-wrapper.properties')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          r'distributionUrl=https\://github.com/gradle/gradle-distributions/'
          'releases/download/v$gradleVersion/gradle-$gradleVersion-all.zip',
        );

      fileSystem.file('android/build.gradle').createSync(recursive: true);
      fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
      fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
        ..createSync(recursive: true)
        ..writeAsStringSync('apply from: irrelevant/flutter.gradle');

      final FlutterProject project = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
      project.android.appManifestFile
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      await builder.buildApk(
        project: project,
        androidBuildInfo: const AndroidBuildInfo(BuildInfo.debug),
        target: 'lib/main.dart',
      );
    }

    test('build apk does not report Java/Gradle incompatibility for a compatible Gradle version '
        'served from a URL with hyphens (#197706)', () async {
      final failingProcessManager = _FailingGradleProcessManager();

      await expectLater(
        () => runFailedApkBuild(
          gradleVersion: templateDefaultGradleVersion,
          failingProcessManager: failingProcessManager,
        ),
        throwsToolExit(message: 'Gradle task assembleDebug failed with exit code 1'),
      );
      expect(failingProcessManager.startCalls, 1);
      expect(logger.warningText, isEmpty);
    });

    test('build apk reports Java/Gradle incompatibility for an incompatible Gradle version '
        'served from a URL with hyphens (#197706)', () async {
      final failingProcessManager = _FailingGradleProcessManager();
      const incompatibleGradleVersion = '7.0';

      await expectLater(
        () => runFailedApkBuild(
          gradleVersion: incompatibleGradleVersion,
          failingProcessManager: failingProcessManager,
        ),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            allOf(
              contains('Java/Gradle incompatibility'),
              contains('Gradle $incompatibleGradleVersion'),
            ),
          ),
        ),
      );
      expect(failingProcessManager.startCalls, 1);
    });

    test(
      'build apk succeeds when Java and Gradle versions are incompatible but Gradle build succeeds',
      () async {
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
        fileSystem.file(sdkManagerPath()).createSync(recursive: true);
        fileSystem
            .directory(ndkPath('29.0.13846066'))
            .childFile('source.properties')
            .createSync(recursive: true);
        fileSystem.directory(ndkPath('29.0.13846066-bad')).createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );

        // Setup incompatible gradle version (e.g. 8.0 for Java 21) in gradle-wrapper.properties
        fileSystem.file('android/gradle/wrapper/gradle-wrapper.properties')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            r'distributionUrl=https://services.gradle.org/distributions/gradle-8.0-all.zip',
          );

        fileSystem.file('android/gradlew').createSync(recursive: true);
        fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
        fileSystem.file('android/build.gradle').createSync(recursive: true);
        fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
        fileSystem
            .directory('build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('flutter-apk')
            .childFile('app-dev-release.apk')
            .createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-q',
              '-Ptarget-platform=android-arm,android-arm64,android-x64',
              '-Ptarget=lib/main.dart',
              '-Pbase-application-name=android.app.Application',
              '-Pdart-obfuscation=false',
              '-Ptrack-widget-creation=false',
              '-Ptree-shake-icons=false',
              '-Pflutter.androidSdkRoot=${sdkPath()}',
              '-Pflutter.installedNdkVersions=29.0.13846066',
              '-Pflutter.sdkManagerPath=${sdkManagerPath()}',
              'assembleDevRelease',
            ],
          ),
        );

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              'dev',
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test(
      'skips Java and Gradle compatibility check when skipBuildDependencyValidation is true',
      () async {
        fileSystem.directory(sdkPath()).createSync(recursive: true);
        fileSystem.directory(sdkLicensesPath()).createSync(recursive: true);
        fileSystem.file(sdkManagerPath()).createSync(recursive: true);
        fileSystem
            .directory(ndkPath('29.0.13846066'))
            .childFile('source.properties')
            .createSync(recursive: true);
        fileSystem.directory(ndkPath('29.0.13846066-bad')).createSync(recursive: true);
        final sdk = AndroidSdk(
          fileSystem.directory(sdkPath()),
          java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );
        final AndroidGradleBuilder builder = createBuilder(
          java: FakeJava(version: const Version.withText(21, 0, 0, '21.0.0')),
          logger: logger,
          processManager: processManager,
          artifacts: Artifacts.test(),
          analytics: fakeAnalytics,
          gradleUtils: FakeGradleUtils(),
          platform: FakePlatform(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );

        // Setup incompatible gradle version (e.g. 8.0 for Java 21) in gradle-wrapper.properties
        // This would normally fail unless skipped.
        fileSystem.file('android/gradle/wrapper/gradle-wrapper.properties')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            r'distributionUrl=https://services.gradle.org/distributions/gradle-8.0-all.zip',
          );

        fileSystem.file('android/gradlew').createSync(recursive: true);
        fileSystem.directory('android').childFile('gradle.properties').createSync(recursive: true);
        fileSystem.file('android/build.gradle').createSync(recursive: true);
        fileSystem.directory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
        fileSystem
            .directory('build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('flutter-apk')
            .childFile('app-dev-release.apk')
            .createSync(recursive: true);

        final FlutterProject project = FlutterProject.fromDirectoryTest(
          fileSystem.currentDirectory,
        );
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);

        processManager.addCommand(
          FakeCommand(
            command: <String>[
              'gradlew',
              '-q',
              '-PskipDependencyChecks=true',
              '-Ptarget-platform=android-arm,android-arm64,android-x64',
              '-Ptarget=lib/main.dart',
              '-Pbase-application-name=android.app.Application',
              '-Pdart-obfuscation=false',
              '-Ptrack-widget-creation=false',
              '-Ptree-shake-icons=false',
              '-Pflutter.androidSdkRoot=${sdkPath()}',
              '-Pflutter.installedNdkVersions=29.0.13846066',
              '-Pflutter.sdkManagerPath=${sdkManagerPath()}',
              'assembleDevRelease',
            ],
          ),
        );

        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              'dev',
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
              androidGradleConfig: AndroidGradleConfig(skipBuildDependencyValidation: true),
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );

        expect(processManager, hasNoRemainingExpectations);
      },
    );

    group('Android CLI NDK provisioning properties', () {
      Future<void> runApkBuild({
        required FileSystem fs,
        required Directory projectDir,
        required AndroidSdk sdk,
        required FakePlatform platform,
        required List<String> expectedCommand,
      }) async {
        final pm = FakeProcessManager.list(<FakeCommand>[FakeCommand(command: expectedCommand)]);
        final FakeAnalytics analytics = getInitializedFakeAnalyticsInstance(
          fs: MemoryFileSystem.test(),
          fakeFlutterVersion: FakeFlutterVersion(),
        );
        final toolContext = FakeToolContext(
          logger: logger,
          processManager: pm,
          fs: fs,
          artifacts: Artifacts.test(),
          platform: platform,
          cache: Cache.test(flutterRoot: '/', fileSystem: fs, processManager: pm),
        );
        final AndroidGradleBuilder builder = createBuilder(
          toolContext: toolContext,
          java: FakeJava(),
          analytics: analytics,
          gradleUtils: FakeGradleUtils(),
          androidStudio: FakeAndroidStudio(),
          androidSdk: sdk,
        );
        projectDir.childFile('android/gradlew').createSync(recursive: true);
        projectDir
            .childDirectory('android')
            .childFile('gradle.properties')
            .createSync(recursive: true);
        projectDir.childFile('android/build.gradle').createSync(recursive: true);
        projectDir.childDirectory('android').childDirectory('app').childFile('build.gradle')
          ..createSync(recursive: true)
          ..writeAsStringSync('apply from: irrelevant/flutter.gradle');
        projectDir
            .childDirectory('build')
            .childDirectory('app')
            .childDirectory('outputs')
            .childDirectory('flutter-apk')
            .childFile('app-dev-release.apk')
            .createSync(recursive: true);
        final FlutterProject project = FlutterProject.fromDirectoryTest(projectDir);
        project.android.appManifestFile
          ..createSync(recursive: true)
          ..writeAsStringSync(minimalV2EmbeddingManifest);
        await builder.buildGradleApp(
          project: project,
          androidBuildInfo: const AndroidBuildInfo(
            BuildInfo(
              BuildMode.release,
              'dev',
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
            ),
          ),
          target: 'lib/main.dart',
          isBuildingBundle: false,
          configOnly: false,
          localGradleErrors: const <GradleHandledError>[],
        );
        expect(pm, hasNoRemainingExpectations);
      }

      List<String> gradleCmd(List<String> ndkProps) => <String>[
        'gradlew',
        '-q',
        '-Ptarget-platform=android-arm,android-arm64,android-x64',
        '-Ptarget=lib/main.dart',
        '-Pbase-application-name=android.app.Application',
        '-Pdart-obfuscation=false',
        '-Ptrack-widget-creation=false',
        '-Ptree-shake-icons=false',
        ...ndkProps,
        'assembleDevRelease',
      ];

      for (final isWindows in const <bool>[false, true]) {
        test(
          'passes androidCliPath and omits sdkManagerPath on ${isWindows ? 'windows' : 'linux'}',
          () async {
            final fs = MemoryFileSystem.test(
              style: isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
            );
            final platform = FakePlatform(operatingSystem: isWindows ? 'windows' : 'linux');
            final Directory sdkDir = fs.directory(isWindows ? r'C:\Android\Sdk' : '/android-sdk')
              ..createSync(recursive: true);
            sdkDir.childDirectory('licenses').childFile('android-sdk-license')
              ..createSync(recursive: true)
              ..writeAsStringSync('hash\n');
            final File cli = sdkDir.childFile(
              isWindows ? r'cmdline-tools\23\bin\android.exe' : 'cmdline-tools/23/bin/android',
            )..createSync(recursive: true);
            sdkDir
                .childFile(
                  isWindows
                      ? r'cmdline-tools\23\bin\sdkmanager.bat'
                      : 'cmdline-tools/23/bin/sdkmanager',
                )
                .createSync(recursive: true);
            final sdk = AndroidSdk(
              sdkDir,
              java: FakeJava(),
              toolContext: FakeToolContext(
                fs: fs,
                logger: logger,
                platform: platform,
                processManager: FakeProcessManager.empty(),
              ),
            );
            final Directory projectDir = fs.directory(isWindows ? r'C:\app' : '/app')..createSync();
            await runApkBuild(
              fs: fs,
              projectDir: projectDir,
              sdk: sdk,
              platform: platform,
              expectedCommand: gradleCmd(<String>[
                '-Pflutter.androidSdkRoot=${sdkDir.path}',
                '-Pflutter.installedNdkVersions=',
                '-Pflutter.internal.androidCliPath=${cli.path}',
              ]),
            );
          },
        );
      }

      test('omits androidCliPath and traces when licenses empty, preview-only, unreadable, or invalidLayout', () async {
        Future<void> expectOmitted(
          String name,
          FileSystem fs,
          Directory sdkDir, {
          required String expectedTrace,
        }) async {
          logger.clear();
          final sdk = AndroidSdk(
            sdkDir,
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fs,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: fs,
            projectDir: fs.directory('/app-$name')..createSync(),
            sdk: sdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=${sdkDir.path}',
              '-Pflutter.installedNdkVersions=',
            ]),
          );
          expect(logger.traceText, contains(expectedTrace));
        }

        // Empty licenses dir.
        final Directory sEmpty = fileSystem.directory('/s-empty')..createSync();
        sEmpty.childDirectory('licenses').createSync();
        sEmpty.childFile('cmdline-tools/23/bin/android').createSync(recursive: true);
        await expectOmitted('empty', fileSystem, sEmpty, expectedTrace: 'base license missing');

        // Preview-only.
        sEmpty
            .childDirectory('licenses')
            .childFile('android-sdk-preview-license')
            .writeAsStringSync('p');
        await expectOmitted('preview', fileSystem, sEmpty, expectedTrace: 'base license missing');

        // Unreadable licenses dir.
        final Directory sUnlist = fileSystem.directory('/s-unlist')..createSync();
        sUnlist.childDirectory('licenses').createSync();
        sUnlist.childFile('cmdline-tools/23/bin/android').createSync(recursive: true);
        final unlistFs = ThrowingFileSystem(
          fileSystem,
          throwOnList: <String>{'/s-unlist/licenses'},
        );
        await expectOmitted(
          'unlist',
          unlistFs,
          unlistFs.directory('/s-unlist'),
          expectedTrace: 'base license unreadable',
        );

        // Stat-able unreadable android-sdk-license.
        final Directory sUnopen = fileSystem.directory('/s-unopen')..createSync();
        sUnopen.childDirectory('licenses').childFile('android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        sUnopen.childFile('cmdline-tools/23/bin/android').createSync(recursive: true);
        final unopenFs = ThrowingFileSystem(
          fileSystem,
          throwOnOpen: <String>{'/s-unopen/licenses/android-sdk-license'},
        );
        await expectOmitted(
          'unopen',
          unopenFs,
          unopenFs.directory('/s-unopen'),
          expectedTrace: 'base license unreadable',
        );

        // Invalid layout: `licenses/` exists as a directory so `licensesAvailable`
        // passes, and `licenses/android-sdk-license` is a directory so
        // `checkBaseLicense` returns `invalidLayout`.
        final Directory sInvalid = fileSystem.directory('/s-invalid')..createSync();
        sInvalid
            .childDirectory('licenses')
            .childDirectory('android-sdk-license')
            .createSync(recursive: true);
        sInvalid.childFile('cmdline-tools/23/bin/android').createSync(recursive: true);
        await expectOmitted(
          'invalid',
          fileSystem,
          sInvalid,
          expectedTrace: 'base license invalidLayout',
        );
      });

      test(
        'normalizes relative, symlink/.., and spaced SDK roots consistently with local.properties',
        () async {
          fileSystem.directory('/cwd').createSync();
          fileSystem.directory('/real root/nested').createSync(recursive: true);
          fileSystem.directory('/alias').createSync();
          fileSystem.link('/alias/link').createSync('/real root/nested');
          fileSystem.directory('/cwd/sdk with spaces/licenses').createSync(recursive: true);
          fileSystem
              .file('/cwd/sdk with spaces/licenses/android-sdk-license')
              .writeAsStringSync('hash');
          fileSystem
              .file('/cwd/sdk with spaces/cmdline-tools/23/bin/android')
              .createSync(recursive: true);
          fileSystem.currentDirectory = '/cwd';

          // Relative `./sdk with spaces` from different CWD than `/proj`.
          final Directory proj1 = fileSystem.directory('/proj1')..createSync();
          final relSdk = AndroidSdk(
            fileSystem.directory('./sdk with spaces'),
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: fileSystem,
            projectDir: proj1,
            sdk: relSdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/cwd/sdk with spaces',
              '-Pflutter.installedNdkVersions=',
              '-Pflutter.internal.androidCliPath=/cwd/sdk with spaces/cmdline-tools/23/bin/android',
            ]),
          );
          final String localProps1 = proj1.childFile('android/local.properties').readAsStringSync();
          expect(localProps1, contains('sdk.dir=/cwd/sdk with spaces'));

          // `symlink/..` resolves to `/real root`.
          fileSystem.directory('/real root/licenses').createSync();
          fileSystem.file('/real root/licenses/android-sdk-license').writeAsStringSync('hash');
          fileSystem.file('/real root/cmdline-tools/23/bin/android').createSync(recursive: true);
          final Directory proj2 = fileSystem.directory('/proj2')..createSync();
          final linkSdk = AndroidSdk(
            fileSystem.directory('/alias/link/..'),
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: fileSystem,
            projectDir: proj2,
            sdk: linkSdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/real root',
              '-Pflutter.installedNdkVersions=',
              '-Pflutter.internal.androidCliPath=/real root/cmdline-tools/23/bin/android',
            ]),
          );
          final String localProps2 = proj2.childFile('android/local.properties').readAsStringSync();
          expect(localProps2, contains('sdk.dir=/real root'));

          // Unresolvable `symlink/..` omits CLI installer and preserves raw `sdk.dir`.
          final throwFs = ThrowingFileSystem(
            fileSystem,
            throwOnResolveLinks: <String>{'/alias/link/..'},
          );
          final Directory proj3 = throwFs.directory('/proj3')..createSync();
          final unresolvableSdk = AndroidSdk(
            throwFs.directory('/alias/link/..'),
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: throwFs,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: throwFs,
            projectDir: proj3,
            sdk: unresolvableSdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/alias/link/..',
              '-Pflutter.installedNdkVersions=',
            ]),
          );
          final String localProps3 = proj3.childFile('android/local.properties').readAsStringSync();
          expect(localProps3, contains('sdk.dir=/alias/link/..'));
        },
      );

      test('anchors Windows root-relative SDK path consistently across CLI, Gradle, and local.properties', () async {
        final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final winPlatform = FakePlatform(operatingSystem: 'windows');
        winFs.directory(r'C:\work\sub').createSync(recursive: true);
        winFs.directory(r'C:\Android\Sdk\licenses').createSync(recursive: true);
        winFs.file(r'C:\Android\Sdk\licenses\android-sdk-license').writeAsStringSync('hash\n');
        winFs.file(r'C:\Android\Sdk\cmdline-tools\23\bin\android.exe').createSync(recursive: true);
        winFs.currentDirectory = r'C:\work\sub';

        final Directory projectDir = winFs.directory(r'C:\app')..createSync();
        final sdk = AndroidSdk(
          winFs.directory(r'\Android\Sdk'),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: winFs,
            logger: logger,
            platform: winPlatform,
            processManager: FakeProcessManager.empty(),
          ),
        );
        await runApkBuild(
          fs: winFs,
          projectDir: projectDir,
          sdk: sdk,
          platform: winPlatform,
          expectedCommand: gradleCmd(<String>[
            r'-Pflutter.androidSdkRoot=C:\Android\Sdk',
            '-Pflutter.installedNdkVersions=',
            r'-Pflutter.internal.androidCliPath=C:\Android\Sdk\cmdline-tools\23\bin\android.exe',
          ]),
        );
        final String localProps = projectDir
            .childFile(r'android\local.properties')
            .readAsStringSync();
        expect(localProps, contains(r'sdk.dir=C:\\Android\\Sdk'));
      });

      test('short-circuits before resolveSdkTool when licenses dir is missing or throws', () async {
        final Directory sdkDir = fileSystem.directory('/sdk-nolic')..createSync();
        sdkDir.childFile('cmdline-tools/23/bin/android').createSync(recursive: true);
        var canRunCalls = 0;
        final sdkPm = FakeProcessManager.empty()
          ..onCanRun = (_, {String? workingDirectory}) {
            canRunCalls++;
            return true;
          };
        final sdk = AndroidSdk(
          sdkDir,
          java: FakeJava(),
          toolContext: FakeToolContext(fs: fileSystem, logger: logger, processManager: sdkPm),
        );
        await runApkBuild(
          fs: fileSystem,
          projectDir: fileSystem.directory('/app-nolic')..createSync(),
          sdk: sdk,
          platform: FakePlatform(),
          expectedCommand: gradleCmd(<String>[
            '-Pflutter.androidSdkRoot=/sdk-nolic',
            '-Pflutter.installedNdkVersions=',
          ]),
        );
        expect(canRunCalls, 0);

        final throwFs = ThrowingFileSystem(
          fileSystem,
          throwOnExists: <String>{'/sdk-nolic/licenses'},
        );
        final throwSdk = AndroidSdk(
          throwFs.directory('/sdk-nolic'),
          java: FakeJava(),
          toolContext: FakeToolContext(fs: throwFs, logger: logger, processManager: sdkPm),
        );
        await runApkBuild(
          fs: throwFs,
          projectDir: throwFs.directory('/app-nolic-err')..createSync(),
          sdk: throwSdk,
          platform: FakePlatform(),
          expectedCommand: gradleCmd(<String>[
            '-Pflutter.androidSdkRoot=/sdk-nolic',
            '-Pflutter.installedNdkVersions=',
          ]),
        );
        expect(canRunCalls, 0);
      });

      test(
        'keeps legacy sdkmanager on cmdline-tools 22.0 (with preview android) and empty licenses',
        () async {
          final Directory sdkDir = fileSystem.directory('/sdk-22')..createSync();
          sdkDir.childDirectory('licenses').createSync();
          sdkDir.childFile('cmdline-tools/latest/source.properties')
            ..createSync(recursive: true)
            ..writeAsStringSync('Pkg.Revision=22.0\n');
          sdkDir.childFile('cmdline-tools/latest/bin/android').createSync(recursive: true);
          final File legacy = sdkDir.childFile('cmdline-tools/latest/bin/sdkmanager')
            ..createSync(recursive: true);
          final sdk = AndroidSdk(
            sdkDir,
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: fileSystem,
            projectDir: fileSystem.directory('/app-22')..createSync(),
            sdk: sdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/sdk-22',
              '-Pflutter.installedNdkVersions=',
              '-Pflutter.sdkManagerPath=${legacy.path}',
            ]),
          );
        },
      );

      test('emits legacy sdkManagerPath even when cmdline-tools directory stat throws', () async {
        final Directory sdkDir = fileSystem.directory('/sdk-cmd-throw')..createSync();
        sdkDir.childDirectory('licenses').createSync();
        final File legacy = sdkDir.childFile('cmdline-tools/latest/bin/sdkmanager')
          ..createSync(recursive: true);
        final throwFs = ThrowingFileSystem(
          fileSystem,
          throwOnExists: <String>{'/sdk-cmd-throw/cmdline-tools'},
        );
        final sdk = AndroidSdk(
          throwFs.directory('/sdk-cmd-throw'),
          java: FakeJava(),
          toolContext: FakeToolContext(
            fs: throwFs,
            logger: logger,
            processManager: FakeProcessManager.empty(),
          ),
        );
        await runApkBuild(
          fs: throwFs,
          projectDir: throwFs.directory('/app-cmd-throw')..createSync(),
          sdk: sdk,
          platform: FakePlatform(),
          expectedCommand: gradleCmd(<String>[
            '-Pflutter.androidSdkRoot=/sdk-cmd-throw',
            '-Pflutter.installedNdkVersions=',
            '-Pflutter.sdkManagerPath=${legacy.path}',
          ]),
        );
      });

      test(
        'keeps legacy sdkmanager when cmdline-tools/19 exists even with empty licenses',
        () async {
          final Directory sdkDir = fileSystem.directory('/sdk-19')..createSync();
          sdkDir.childDirectory('licenses').createSync();
          final File legacy = sdkDir.childFile('cmdline-tools/19/bin/sdkmanager')
            ..createSync(recursive: true);
          final sdk = AndroidSdk(
            sdkDir,
            java: FakeJava(),
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: FakeProcessManager.empty(),
            ),
          );
          await runApkBuild(
            fs: fileSystem,
            projectDir: fileSystem.directory('/app-19')..createSync(),
            sdk: sdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/sdk-19',
              '-Pflutter.installedNdkVersions=',
              '-Pflutter.sdkManagerPath=${legacy.path}',
            ]),
          );
        },
      );

      test(
        'emits neither installer property when 23 android is non-executable or incomplete',
        () async {
          final Directory sdkDir = fileSystem.directory('/sdk-broken23')..createSync();
          sdkDir.childDirectory('licenses').childFile('android-sdk-license')
            ..createSync(recursive: true)
            ..writeAsStringSync('hash');
          final File cli = sdkDir.childFile('cmdline-tools/23/bin/android')
            ..createSync(recursive: true);
          sdkDir.childFile('cmdline-tools/23/bin/sdkmanager').createSync(recursive: true);
          final sdkPm = FakeProcessManager.empty()..excludedExecutables.add(cli.path);
          final sdk = AndroidSdk(
            sdkDir,
            java: FakeJava(),
            toolContext: FakeToolContext(fs: fileSystem, logger: logger, processManager: sdkPm),
          );
          await runApkBuild(
            fs: fileSystem,
            projectDir: fileSystem.directory('/app-broken23')..createSync(),
            sdk: sdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/sdk-broken23',
              '-Pflutter.installedNdkVersions=',
            ]),
          );

          cli.deleteSync();
          await runApkBuild(
            fs: fileSystem,
            projectDir: fileSystem.directory('/app-incomplete23')..createSync(),
            sdk: sdk,
            platform: FakePlatform(),
            expectedCommand: gradleCmd(<String>[
              '-Pflutter.androidSdkRoot=/sdk-broken23',
              '-Pflutter.installedNdkVersions=',
            ]),
          );
        },
      );
    });
  });
}

class FakeGradleUtils extends Fake implements GradleUtils {
  @override
  String getExecutable(FlutterProject project) {
    return 'gradlew';
  }
}

class FakeAndroidStudio extends Fake implements AndroidStudio {
  @override
  String get javaPath => '/android-studio/jbr';
}

/// A [ProcessManager] fake that fails any `gradlew` invocation with exit code 1
/// without coupling tests to the exact Gradle flags passed by the builder.
class _FailingGradleProcessManager extends Fake implements ProcessManager {
  int startCalls = 0;

  @override
  Future<Process> start(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    expect(command.first, 'gradlew');
    startCalls++;
    return FakeProcess(exitCode: 1);
  }
}
