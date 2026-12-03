// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/gradle.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart'
    show GradleUtils, templateAndroidGradlePluginVersion;
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_apk.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:process/process.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/testing.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/android_common.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart'
    show FakeFlutterVersion, FakeOperatingSystemUtils, FakeSignals, TestFeatureFlags;
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

final localFs = LocalFileSystem.test(signals: FakeSignals());
const Platform localPlatform = LocalPlatform();

Cache _createLocalCache({required Logger logger, required ProcessManager processManager}) {
  final String flutterRoot = getFlutterRoot();
  return Cache.test(
    flutterRoot: flutterRoot,
    rootOverride: localFs.directory(flutterRoot),
    fileSystem: localFs,
    logger: logger,
    platform: localPlatform,
    processManager: processManager,
  );
}

Future<String> _createAppProject(
  Directory tempDir, {
  List<String> arguments = const <String>['--no-pub', '--template=app'],
}) {
  final logger = BufferLogger.test();
  const processManager = LocalProcessManager();
  return createProject(
    tempDir,
    arguments: arguments,
    cache: _createLocalCache(logger: logger, processManager: processManager),
    fileSystem: localFs,
    logger: logger,
    os: FakeOperatingSystemUtils(),
    platform: localPlatform,
    processManager: processManager,
  );
}

void main() {
  Cache.disableLocking();

  tearDownAll(() async {
    await localFs.dispose();
  });

  group('Usage', () {
    late Directory tempDir;
    late FakeAnalytics fakeAnalytics;

    setUp(() {
      tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_packages_test.');
      fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: MemoryFileSystem.test(),
        fakeFlutterVersion: FakeFlutterVersion(),
      );
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    test('indicate the default target platforms', () async {
      final String projectPath = await _createAppProject(tempDir);

      // Without buildMode flag.
      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--debug'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'debug',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--jit-release'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'jit_release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--profile'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'profile',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--release'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );
    });

    test(
      'reports hcpp analytics false when the manifest is silent and the feature flag is off',
      () async {
        final String projectPath = await _createAppProject(tempDir);

        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );
        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.commandUsageValues(
              workflow: 'apk',
              commandHasTerminal: false,
              buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildApkBuildMode: 'release',
              buildApkSplitPerAbi: false,
              buildApkEnableHcpp: false,
            ),
          ),
        );
      },
    );

    test(
      'reports hcpp analytics from the enable-hcpp feature flag when the manifest is silent',
      () async {
        final String projectPath = await _createAppProject(tempDir);

        // The manifest does not set EnableHcpp, so the build injects the feature flag value
        // and the packaged app has HCPP on.
        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          featureFlags: TestFeatureFlags(isHcppEnabled: true),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );
        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.commandUsageValues(
              workflow: 'apk',
              commandHasTerminal: false,
              buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildApkBuildMode: 'release',
              buildApkSplitPerAbi: false,
              buildApkEnableHcpp: true,
            ),
          ),
        );
      },
    );

    test('reports hcpp analytics from an explicit --no-enable-hcpp flag', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--no-enable-hcpp'],
        projectFactory: FakeFlutterProjectFactory(tempDir),
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );
    });

    test(
      'reports hcpp analytics from an explicit --enable-hcpp flag when not in the manifest',
      () async {
        final String projectPath = await _createAppProject(tempDir);

        // The manifest does not set EnableHcpp, so the build injects the flag value and the
        // packaged app has HCPP on. Analytics has to report what was packaged, not what the
        // source manifest happened to say.
        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          arguments: <String>['--enable-hcpp'],
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );
        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.commandUsageValues(
              workflow: 'apk',
              commandHasTerminal: false,
              buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildApkBuildMode: 'release',
              buildApkSplitPerAbi: false,
              buildApkEnableHcpp: true,
            ),
          ),
        );
      },
    );

    test('reports hcpp analytics from an explicit --enable-hcpp over a manifest value', () async {
      final String projectPath = await _createAppProject(tempDir);
      final File manifestFile = localFs.file(
        localFs.path.join(projectPath, 'android', 'app', 'src', 'main', 'AndroidManifest.xml'),
      );
      manifestFile.writeAsStringSync(
        manifestFile.readAsStringSync().replaceFirst(
          '</application>',
          '    <meta-data android:name="io.flutter.embedding.android.EnableHcpp" '
              'android:value="false" />\n'
              '    </application>',
        ),
      );

      // The flag is passed at invocation time, so it wins over the checked in manifest value
      // and gradle writes true into the merged manifest. Analytics reports what is packaged.
      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--enable-hcpp'],
        projectFactory: FakeFlutterProjectFactory(tempDir),
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: true,
          ),
        ),
      );
    });

    test('Each build mode respects --target-platform', () async {
      final String projectPath = await _createAppProject(tempDir);

      // Without buildMode flag.
      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--target-platform=android-arm'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--debug', '--target-platform=android-arm'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm',
            buildApkBuildMode: 'debug',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--release', '--target-platform=android-arm'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm',
            buildApkBuildMode: 'release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--profile', '--target-platform=android-arm'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm',
            buildApkBuildMode: 'profile',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--jit-release', '--target-platform=android-arm'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'apk',
            commandHasTerminal: false,
            buildApkTargetPlatform: 'android-arm',
            buildApkBuildMode: 'jit_release',
            buildApkSplitPerAbi: false,
            buildApkEnableHcpp: false,
          ),
        ),
      );
    });

    test('split per abi', () async {
      final String projectPath = await _createAppProject(tempDir);

      final BuildApkCommand commandWithFlag = await runBuildApkCommand(
        projectPath,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--split-per-abi'],
      );

      expect(
        (await commandWithFlag.unifiedAnalyticsUsageValues('run')).eventData['buildApkSplitPerAbi'],
        isTrue,
      );

      final BuildApkCommand commandWithoutFlag = await runBuildApkCommand(
        projectPath,
        androidBuilder: FakeAndroidBuilder(),
      );
      expect(
        (await commandWithoutFlag.unifiedAnalyticsUsageValues('run'))
            .eventData['buildApkSplitPerAbi'],
        isFalse,
      );
    });

    test('build type', () async {
      final String projectPath = await _createAppProject(tempDir);

      final BuildApkCommand defaultBuildCommand = await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
      );
      final Event defaultBuildCommandUsageValues = await defaultBuildCommand
          .unifiedAnalyticsUsageValues('build');
      expect(defaultBuildCommandUsageValues.eventData['buildApkBuildMode'], 'release');

      final BuildApkCommand releaseBuildCommand = await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--release'],
      );
      final Event releaseBuildCommandUsageValues = await releaseBuildCommand
          .unifiedAnalyticsUsageValues('build');
      expect(releaseBuildCommandUsageValues.eventData['buildApkBuildMode'], 'release');

      final BuildApkCommand debugBuildCommand = await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--debug'],
      );
      final Event debugBuildCommandUsageValues = await debugBuildCommand
          .unifiedAnalyticsUsageValues('build');
      expect(debugBuildCommandUsageValues.eventData['buildApkBuildMode'], 'debug');

      final BuildApkCommand profileBuildCommand = await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--profile'],
      );
      final Event profileBuildCommandUsageValues = await profileBuildCommand
          .unifiedAnalyticsUsageValues('build');
      expect(profileBuildCommandUsageValues.eventData['buildApkBuildMode'], 'profile');

      fakeAnalytics.sentEvents.clear();
      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--profile'],
      );
    });

    test('logs success', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildApkCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
      );

      final Iterable<Event> successEvent = fakeAnalytics.sentEvents.where(
        (Event e) =>
            e.eventName == DashEvent.flutterCommandResult &&
            e.eventData['commandPath'] == 'apk' &&
            e.eventData['result'] == 'success',
      );
      expect(successEvent, isNotEmpty, reason: 'Tool should send apk success event');
    });

    group('Impeller AndroidManifest.xml setting', () {
      // Adds a key-value `<meta-data>` pair to the `<application>` tag in the
      // corresponding `AndroidManifest.xml` file, right before the closing
      // `</application>` tag.
      void writeManifestMetadata({
        required String projectPath,
        required String name,
        required String value,
      }) {
        final String manifestPath = localFs.path.join(
          projectPath,
          'android',
          'app',
          'src',
          'main',
          'AndroidManifest.xml',
        );

        // It would be unnecessarily complicated to parse this XML file and
        // insert the key-value pair, so we just insert it right before the
        // closing </application> tag.
        final String oldManifest = localFs.file(manifestPath).readAsStringSync();
        final String newManifest = oldManifest.replaceFirst(
          '</application>',
          '    <meta-data\n'
              '        android:name="$name"\n'
              '        android:value="$value" />\n'
              '    </application>',
        );
        localFs.file(manifestPath).writeAsStringSync(newManifest);
      }

      test('a default APK build reports Impeller as enabled', () async {
        final String projectPath = await _createAppProject(
          tempDir,
          arguments: <String>['--no-pub', '--template=app', '--platform=android'],
        );

        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );

        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.flutterBuildInfo(label: 'manifest-impeller-enabled', buildType: 'android'),
          ),
        );
      });

      test('EnableImpeller="true" reports an enabled event', () async {
        final String projectPath = await _createAppProject(
          tempDir,
          arguments: <String>['--no-pub', '--template=app', '--platform=android'],
        );

        writeManifestMetadata(
          projectPath: projectPath,
          name: 'io.flutter.embedding.android.EnableImpeller',
          value: 'true',
        );

        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );

        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.flutterBuildInfo(label: 'manifest-impeller-enabled', buildType: 'android'),
          ),
        );
      });

      test('EnableImpeller="false" reports a disabled event', () async {
        final String projectPath = await _createAppProject(
          tempDir,
          arguments: <String>['--no-pub', '--template=app', '--platform=android'],
        );

        writeManifestMetadata(
          projectPath: projectPath,
          name: 'io.flutter.embedding.android.EnableImpeller',
          value: 'false',
        );

        await runBuildApkCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );

        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.flutterBuildInfo(label: 'manifest-impeller-disabled', buildType: 'android'),
          ),
        );
      });
    });
  });

  group('Gradle', () {
    late Directory tempDir;
    late FakeProcessManager processManager;
    late String gradlew;
    late AndroidSdk mockAndroidSdk;
    late FakeAnalytics analytics;
    late BufferLogger logger;

    setUp(() {
      tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_packages_test.');
      gradlew = localFs.path.join(
        tempDir.path,
        'flutter_project',
        'android',
        localPlatform.isWindows ? 'gradlew.bat' : 'gradlew',
      );
      processManager = FakeProcessManager.empty();
      mockAndroidSdk = FakeAndroidSdk(localFs.directory('irrelevant'));
      analytics = getInitializedFakeAnalyticsInstance(
        fs: MemoryFileSystem.test(),
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      logger = BufferLogger.test();
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    group('AndroidSdk', () {
      test('throws throwsToolExit if AndroidSdk is null', () async {
        final String projectPath = await _createAppProject(
          tempDir,
          arguments: <String>['--no-pub', '--template=app', '--platform=android'],
        );

        await expectLater(
          () => runBuildApkCommand(
            projectPath,
            androidSdk: null,
            androidStudio: FakeAndroidStudio(),
            arguments: <String>['--no-pub'],
            logger: logger,
            processManager: processManager,
            projectFactory: FakeFlutterProjectFactory(tempDir),
          ),
          throwsToolExit(
            message: 'No Android SDK found. Try setting the ANDROID_HOME environment variable',
          ),
        );
      });
    });

    test('shrinking is enabled by default on release mode', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
          exitCode: 1,
        ),
      );

      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('--split-debug-info is enabled when an output directory is provided', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Psplit-debug-info=${tempDir.path}',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
          exitCode: 1,
        ),
      );

      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          arguments: <String>['--split-debug-info=${tempDir.path}'],
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('--extra-front-end-options are provided to gradle project', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Pextra-front-end-options=foo,bar',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
          exitCode: 1,
        ),
      );

      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          arguments: <String>['--extra-front-end-options=foo', '--extra-front-end-options=bar'],
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('shrinking is disabled when --no-shrink is passed', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
          exitCode: 1,
        ),
      );

      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          arguments: <String>['--no-shrink'],
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(message: 'Gradle task assembleRelease failed with exit code 1'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test("reports when the app isn't using AndroidX", () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      // Simulate a non-androidx project.
      tempDir
          .childDirectory('flutter_project')
          .childDirectory('android')
          .childFile('gradle.properties')
          .writeAsStringSync('android.useAndroidX=false');
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
        ),
      );

      // The command throws a [ToolExit] because it expects an APK in the file system.
      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          analytics: analytics,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(),
      );

      expect(logger.statusText, isNot(contains("Your app isn't using AndroidX")));

      expect(
        analytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'app-not-using-android-x',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: $templateAndroidGradlePluginVersion',
          ),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('reports when the app is using AndroidX', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=false',
            'assembleRelease',
          ],
        ),
      );

      // The command throws a [ToolExit] because it expects an APK in the file system.
      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          analytics: analytics,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(),
      );

      expect(
        logger.statusText,
        allOf(
          isNot(contains("[!] Your app isn't using AndroidX")),
          isNot(
            contains(
              'To avoid potential build failures, you can quickly migrate your app by '
              'following the steps on https://goo.gl/CP92wY',
            ),
          ),
        ),
      );

      expect(
        analytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'app-using-android-x',
            buildType: 'gradle',
            settings: 'androidGradlePluginVersion: $templateAndroidGradlePluginVersion',
          ),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('passes enable-hcpp and explicit-enable-hcpp to gradle for --enable-hcpp', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--no-pub', '--template=app', '--platform=android'],
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            gradlew,
            '-q',
            '-Ptarget-platform=android-arm,android-arm64,android-x64',
            '-Ptarget=${localFs.path.join(tempDir.path, 'flutter_project', 'lib', 'main.dart')}',
            '-Pbase-application-name=android.app.Application',
            '-Pdart-defines=${encodeDartDefinesMap(<String, String>{
              'FLUTTER_BUILD_NAME': '1.0.0',
              'FLUTTER_BUILD_NUMBER': '1',
              'FLUTTER_VERSION': '0.0.0', //
              'FLUTTER_CHANNEL': 'master',
              'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
              'FLUTTER_FRAMEWORK_REVISION': '11111',
              'FLUTTER_ENGINE_REVISION': 'abcde',
              'FLUTTER_DART_VERSION': '12',
            })}',
            '-Pdart-obfuscation=false',
            '-Ptrack-widget-creation=true',
            '-Ptree-shake-icons=true',
            '-Penable-hcpp=true',
            '-Pexplicit-enable-hcpp=true',
            'assembleRelease',
          ],
        ),
      );

      // The command throws a [ToolExit] because it expects an APK in the file system.
      await expectLater(
        () => runBuildApkCommand(
          projectPath,
          analytics: analytics,
          androidSdk: mockAndroidSdk,
          androidStudio: FakeAndroidStudio(),
          arguments: <String>['--enable-hcpp'],
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        ),
        throwsToolExit(),
      );

      expect(processManager, hasNoRemainingExpectations);
    });
  });
}

Future<BuildApkCommand> runBuildApkCommand(
  String target, {
  Analytics? analytics,
  AndroidBuilder? androidBuilder,
  AndroidSdk? androidSdk = const _FakeAndroidSdk(),
  AndroidStudio? androidStudio,
  List<String>? arguments,
  FeatureFlags? featureFlags,
  Logger? logger,
  ProcessManager? processManager,
  FlutterProjectFactory? projectFactory,
}) async {
  final Analytics resolvedAnalytics = analytics ?? const NoOpAnalytics();
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final ProcessManager resolvedProcessManager = processManager ?? const LocalProcessManager();
  final os = FakeOperatingSystemUtils();
  final Cache cache = _createLocalCache(
    logger: resolvedLogger,
    processManager: resolvedProcessManager,
  );
  final gradleUtils = GradleUtils(
    cache: cache,
    logger: resolvedLogger,
    operatingSystemUtils: os,
    platform: localPlatform,
  );
  final processUtils = ProcessUtils(processManager: resolvedProcessManager, logger: resolvedLogger);
  final command = BuildApkCommand(
    context: _TestBuildApkCommandContext(
      analytics: resolvedAnalytics,
      androidBuilder:
          androidBuilder ??
          AndroidGradleBuilder(
            context: TestAndroidGradleBuilderContext(
              analytics: resolvedAnalytics,
              androidSdk: androidSdk,
              androidStudio: androidStudio,
              cache: cache,
              fs: localFs,
              gradleUtils: gradleUtils,
              logger: resolvedLogger,
              os: os,
              platform: localPlatform,
              processManager: resolvedProcessManager,
              processUtils: processUtils,
            ),
          ),
      androidSdk: androidSdk,
      cache: cache,
      featureFlags: featureFlags,
      fs: localFs,
      gradleUtils: gradleUtils,
      logger: resolvedLogger,
      os: os,
      platform: localPlatform,
      processUtils: processUtils,
      projectFactory: projectFactory,
    ),
  );
  final CommandRunner<void> runner = createTestCommandRunner(
    command,
    resolvedAnalytics,
    null,
    featureFlags,
  );
  await runner.run(<String>[
    'apk',
    ...?arguments,
    '--no-pub',
    localFs.path.join(target, 'lib', 'main.dart'),
  ]);
  return command;
}

class _TestBuildApkCommandContext extends TestPubAndToolingCommandContext
    implements BuildApkCommandContext {
  _TestBuildApkCommandContext({
    required this.androidBuilder,
    AndroidSdk? androidSdk,
    super.analytics,
    super.cache,
    super.featureFlags,
    super.fs,
    super.gradleUtils,
    super.logger,
    super.os,
    super.platform,
    super.processUtils,
    super.projectFactory,
  }) : androidSdkLocator = AndroidSdkLocator.fixed(androidSdk);

  @override
  final AndroidBuilder androidBuilder;

  @override
  final AndroidSdkLocator androidSdkLocator;
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  FakeAndroidSdk(this.directory);

  @override
  final Directory directory;
}

final class _FakeAndroidSdk with Fake implements AndroidSdk {
  const _FakeAndroidSdk();
}

class FakeAndroidStudio extends Fake implements AndroidStudio {
  @override
  String get javaPath => 'java';

  @override
  Version get version => Version(2021, 3, 1);
}
