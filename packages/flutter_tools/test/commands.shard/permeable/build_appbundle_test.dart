// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/gradle.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart'
    show GradleUtils, templateAndroidGradlePluginVersion;
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_appbundle.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:process/process.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/android_common.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart'
    show FakeFlutterVersion, FakeOperatingSystemUtils, FakeSignals, TestFeatureFlags;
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

  group('analytics', () {
    late Directory tempDir;
    late FakeAnalytics fakeAnalytics;
    late FakeProcessInfo processInfo;

    setUp(() {
      tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_packages_test.');
      fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: MemoryFileSystem.test(),
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      processInfo = FakeProcessInfo();
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    test('indicate the default target platforms', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
      );

      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'release',
            buildBundleEnableHcpp: false,
          ),
        ),
      );
    });

    test(
      'reports hcpp analytics false when the manifest is silent and the feature flag is off',
      () async {
        final String projectPath = await _createAppProject(tempDir);

        await runBuildAppBundleCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );

        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.commandUsageValues(
              workflow: 'appbundle',
              commandHasTerminal: false,
              buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildAppBundleBuildMode: 'release',
              buildBundleEnableHcpp: false,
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
        await runBuildAppBundleCommand(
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
              workflow: 'appbundle',
              commandHasTerminal: false,
              buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildAppBundleBuildMode: 'release',
              buildBundleEnableHcpp: true,
            ),
          ),
        );
      },
    );

    test(
      'reports hcpp analytics from an explicit --enable-hcpp flag when not in the manifest',
      () async {
        final String projectPath = await _createAppProject(tempDir);

        // The manifest does not set EnableHcpp, so the build injects the flag value and the
        // packaged app has HCPP on. Analytics has to report what was packaged, not what the
        // source manifest happened to say.
        await runBuildAppBundleCommand(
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
              workflow: 'appbundle',
              commandHasTerminal: false,
              buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
              buildAppBundleBuildMode: 'release',
              buildBundleEnableHcpp: true,
            ),
          ),
        );
      },
    );

    test('reports hcpp analytics from an explicit --no-enable-hcpp flag', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildAppBundleCommand(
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
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'release',
            buildBundleEnableHcpp: false,
          ),
        ),
      );
    });

    test('alias aab', () async {
      final command = BuildAppBundleCommand(
        context: _TestBuildAppBundleCommandContext(
          androidBuilder: FakeAndroidBuilder(),
          logger: BufferLogger.test(),
          templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
          templateRenderer: const MustacheTemplateRenderer(),
        ),
      );
      expect(command.aliases, contains('aab'));
    });

    test('build type', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'release',
            buildBundleEnableHcpp: false,
          ),
        ),
      );

      fakeAnalytics.sentEvents.clear();
      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--release'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'release',
            buildBundleEnableHcpp: false,
          ),
        ),
      );

      fakeAnalytics.sentEvents.clear();
      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--debug'],
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'debug',
            buildBundleEnableHcpp: false,
          ),
        ),
      );

      fakeAnalytics.sentEvents.clear();
      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        arguments: <String>['--profile'],
      );

      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.commandUsageValues(
            workflow: 'appbundle',
            commandHasTerminal: false,
            buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
            buildAppBundleBuildMode: 'profile',
            buildBundleEnableHcpp: false,
          ),
        ),
      );
    });

    test('logs success', () async {
      final String projectPath = await _createAppProject(tempDir);

      await runBuildAppBundleCommand(
        projectPath,
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        processInfo: processInfo,
      );

      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.flutterCommandResult(
            commandPath: 'appbundle',
            result: 'success',
            commandHasTerminal: false,
            hostArch: FakeOperatingSystemUtils().hostPlatform.cliName,
            maxRss: processInfo.maxRss,
          ),
        ),
      );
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

      test('a default appbundle build reports Impeller as enabled', () async {
        final String projectPath = await _createAppProject(
          tempDir,
          arguments: <String>['--empty', '--no-pub', '--template=app'],
        );

        final Directory oldCwd = localFs.currentDirectory;
        try {
          localFs.currentDirectory = localFs.directory(projectPath);
          await runBuildAppBundleCommand(
            projectPath,
            analytics: fakeAnalytics,
            androidBuilder: FakeAndroidBuilder(),
            processInfo: processInfo,
          );
        } finally {
          localFs.currentDirectory = oldCwd;
        }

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
          arguments: <String>['--empty', '--no-pub', '--template=app'],
        );

        writeManifestMetadata(
          projectPath: projectPath,
          name: 'io.flutter.embedding.android.EnableImpeller',
          value: 'true',
        );

        final Directory oldCwd = localFs.currentDirectory;
        try {
          localFs.currentDirectory = localFs.directory(projectPath);
          await runBuildAppBundleCommand(
            projectPath,
            analytics: fakeAnalytics,
            androidBuilder: FakeAndroidBuilder(),
            processInfo: processInfo,
          );
        } finally {
          localFs.currentDirectory = oldCwd;
        }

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
          arguments: <String>['--empty', '--no-pub', '--template=app'],
        );

        writeManifestMetadata(
          projectPath: projectPath,
          name: 'io.flutter.embedding.android.EnableImpeller',
          value: 'false',
        );

        final Directory oldCwd = localFs.currentDirectory;
        try {
          localFs.currentDirectory = localFs.directory(projectPath);
          await runBuildAppBundleCommand(
            projectPath,
            analytics: fakeAnalytics,
            androidBuilder: FakeAndroidBuilder(),
            processInfo: processInfo,
          );
        } finally {
          localFs.currentDirectory = oldCwd;
        }

        expect(
          fakeAnalytics.sentEvents,
          contains(
            Event.flutterBuildInfo(label: 'manifest-impeller-disabled', buildType: 'android'),
          ),
        );
      });
    });

    test('use of the deferred components feature sends a build info event indicating so', () async {
      final String projectPath = await _createAppProject(
        tempDir,
        arguments: <String>['--empty', '--no-pub', '--template=app'],
      );

      // Add deferred manifest.
      final File pubspec = localFs.directory(projectPath).childFile('pubspec.yaml');
      final String modifiedContents = pubspec.readAsStringSync().replaceAll(
        'flutter:',
        'flutter:\n  deferred-components:',
      );
      pubspec.writeAsStringSync(modifiedContents);
      printOnFailure(pubspec.readAsStringSync());

      final Directory oldCwd = localFs.currentDirectory;
      try {
        localFs.currentDirectory = localFs.directory(projectPath);
        await runBuildAppBundleCommand(
          projectPath,
          analytics: fakeAnalytics,
          androidBuilder: FakeAndroidBuilder(),
          processInfo: processInfo,
        );
      } finally {
        localFs.currentDirectory = oldCwd;
      }

      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.flutterBuildInfo(
            label: 'build-appbundle-deferred-components',
            buildType: 'android',
          ),
        ),
      );
    });
  });

  group('Gradle', () {
    late Directory tempDir;
    late FakeProcessManager processManager;
    late FakeAndroidSdk androidSdk;
    late FakeAnalytics analytics;
    late BufferLogger logger;

    setUp(() {
      analytics = getInitializedFakeAnalyticsInstance(
        fs: MemoryFileSystem.test(),
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_packages_test.');
      processManager = FakeProcessManager.any();
      androidSdk = FakeAndroidSdk(localFs.directory('irrelevant'));
      logger = BufferLogger.test();
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    group('AndroidSdk', () {
      test('throws throwsToolExit if AndroidSdk is null', () async {
        final String projectPath = await _createAppProject(tempDir);

        await expectLater(
          () async {
            await runBuildAppBundleCommand(
              projectPath,
              androidSdk: null,
              arguments: <String>['--no-pub'],
              logger: logger,
              processManager: processManager,
              projectFactory: FakeFlutterProjectFactory(tempDir),
            );
          },
          throwsToolExit(
            message: 'No Android SDK found. Try setting the ANDROID_HOME environment variable',
          ),
        );
      });
    });

    test("reports when the app isn't using AndroidX", () async {
      final String projectPath = await _createAppProject(tempDir);
      // Simulate a non-androidx project.
      tempDir
          .childDirectory('flutter_project')
          .childDirectory('android')
          .childFile('gradle.properties')
          .writeAsStringSync('android.useAndroidX=false');

      // The command throws a [ToolExit] because it expects an AAB in the file system.
      await expectLater(() async {
        await runBuildAppBundleCommand(
          projectPath,
          analytics: analytics,
          androidSdk: androidSdk,
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );
      }, throwsToolExit());

      expect(logger.statusText, isNot(containsIgnoringWhitespace("Your app isn't using AndroidX")));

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
    });

    test('reports when the app is using AndroidX', () async {
      final String projectPath = await _createAppProject(tempDir);

      // The command throws a [ToolExit] because it expects an AAB in the file system.
      await expectLater(() async {
        await runBuildAppBundleCommand(
          projectPath,
          analytics: analytics,
          androidSdk: androidSdk,
          logger: logger,
          processManager: processManager,
          projectFactory: FakeFlutterProjectFactory(tempDir),
        );
      }, throwsToolExit());

      expect(logger.statusText, isNot(containsIgnoringWhitespace("Your app isn't using AndroidX")));
      expect(
        logger.statusText,
        isNot(
          containsIgnoringWhitespace(
            'To avoid potential build failures, you can quickly migrate your app by '
            'following the steps on https://goo.gl/CP92wY',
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
    });
  });
}

Future<BuildAppBundleCommand> runBuildAppBundleCommand(
  String target, {
  Analytics? analytics,
  AndroidBuilder? androidBuilder,
  AndroidSdk? androidSdk = const _FakeAndroidSdk(),
  List<String>? arguments,
  FeatureFlags? featureFlags,
  Logger? logger,
  ProcessInfo? processInfo,
  ProcessManager? processManager,
  FlutterProjectFactory? projectFactory,
}) async {
  final Analytics resolvedAnalytics = analytics ?? const NoOpAnalytics();
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final ProcessManager resolvedProcessManager = processManager ?? const LocalProcessManager();
  final os = FakeOperatingSystemUtils();
  final String flutterRoot = getFlutterRoot();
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
  final command = BuildAppBundleCommand(
    context: _TestBuildAppBundleCommandContext(
      analytics: resolvedAnalytics,
      androidBuilder:
          androidBuilder ??
          AndroidGradleBuilder(
            context: TestAndroidGradleBuilderContext(
              analytics: resolvedAnalytics,
              androidSdk: androidSdk,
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
      processInfo: processInfo,
      processManager: resolvedProcessManager,
      processUtils: processUtils,
      projectFactory: projectFactory,
      templatePathProvider: TemplatePathProvider(flutterRoot: flutterRoot),
      templateRenderer: const MustacheTemplateRenderer(),
    ),
  );
  final CommandRunner<void> runner = createTestCommandRunner(
    command,
    resolvedAnalytics,
    null,
    featureFlags,
  );
  await runner.run(<String>[
    'appbundle',
    ...?arguments,
    '--no-pub',
    localFs.path.join(target, 'lib', 'main.dart'),
  ]);
  return command;
}

class _TestBuildAppBundleCommandContext extends TestPubAndToolingCommandContext
    implements BuildAppBundleCommandContext {
  _TestBuildAppBundleCommandContext({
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
    super.processInfo,
    this._processManager,
    super.processUtils,
    super.projectFactory,
    super.templatePathProvider,
    super.templateRenderer,
  }) : androidSdkLocator = AndroidSdkLocator.fixed(androidSdk);

  final ProcessManager? _processManager;

  @override
  final AndroidBuilder androidBuilder;

  @override
  final AndroidSdkLocator androidSdkLocator;

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.any();
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  FakeAndroidSdk(this.directory);

  @override
  final Directory directory;
}

final class _FakeAndroidSdk with Fake implements AndroidSdk {
  const _FakeAndroidSdk();
}

class FakeProcessInfo extends Fake implements ProcessInfo {
  @override
  int maxRss = 123456789;
}
