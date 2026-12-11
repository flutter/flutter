// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_appbundle.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_features.dart';
import 'package:flutter_tools/src/flutter_features_config.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:unified_analytics/testing.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/android_common.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late BufferLogger logger;
  late MemoryFileSystem fs;
  late FakeProcessManager processManager;
  late Platform platform;
  late Cache cache;
  late FakeAnalytics fakeAnalytics;
  late FakeToolContext toolContext;
  late FakeAndroidContext androidContext;

  setUpAll(() {
    Cache.disableLocking();
  });

  setUp(() {
    fs = MemoryFileSystem.test();
    final Directory flutterRoot = fs.directory('flutter');
    logger = BufferLogger.test();
    platform = FakePlatform(environment: const <String, String>{'PATH': ''});
    processManager = FakeProcessManager.empty();
    cache = Cache.test(rootOverride: flutterRoot, logger: logger, processManager: processManager);
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fs,
      fakeFlutterVersion: FakeFlutterVersion(),
    );
    toolContext = FakeToolContext(
      cache: cache,
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: processManager,
      projectFactory: FlutterProjectFactory(fileSystem: fs, logger: logger, config: FakeConfig()),
    );
    androidContext = FakeAndroidContext(androidSdk: FakeAndroidSdk());
  });

  void createMinimalProject() {
    fs.file('pubspec.yaml').writeAsStringSync('''
name: foo_bar
description: A sample app
version: 1.0.0+1
environment:
  sdk: '>=3.0.0 <4.0.0'
flutter:
  uses-material-design: true
''');
    fs.file(fs.path.join('lib', 'main.dart')).createSync(recursive: true);
    final Directory androidDir = fs.directory('android')..createSync(recursive: true);
    androidDir.childFile('build.gradle').createSync();
    final File manifestFile = androidDir.childFile('app/src/main/AndroidManifest.xml');
    manifestFile.createSync(recursive: true);
    manifestFile.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application android:label="foo_bar">
        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>
</manifest>
''');
  }

  test('has alias aab', () async {
    final command = BuildAppBundleCommand(
      androidBuilder: FakeAndroidBuilder(),
      androidContext: androidContext,
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      templateLocator: const TemplateLocator(flutterRoot: ''),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
    );
    expect(command.aliases, contains('aab'));
  });

  test('throws ToolExit if androidSdk is null', () async {
    createMinimalProject();

    final command = BuildAppBundleCommand(
      androidBuilder: FakeAndroidBuilder(),
      androidContext: FakeAndroidContext(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      templateLocator: const TemplateLocator(flutterRoot: ''),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
    );

    expect(
      createTestCommandRunner(command).run(const <String>['appbundle', '--no-pub']),
      throwsToolExit(message: 'No Android SDK found'),
    );
  });

  test('builds AppBundle successfully with default arguments', () async {
    createMinimalProject();

    var buildAabCalled = false;
    final fakeBuilder = _RecordingAndroidBuilder(
      onBuildAab:
          ({
            required FlutterProject project,
            required AndroidBuildInfo androidBuildInfo,
            required String target,
            bool validateDeferredComponents = true,
            bool deferredComponentsEnabled = false,
            bool configOnly = false,
          }) {
            buildAabCalled = true;
          },
    );

    final command = BuildAppBundleCommand(
      androidBuilder: fakeBuilder,
      androidContext: androidContext,
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      templateLocator: const TemplateLocator(flutterRoot: ''),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(analytics: fakeAnalytics, toolContext: toolContext),
    );

    await createTestCommandRunner(
      command,
      fakeAnalytics,
    ).run(const <String>['appbundle', '--no-pub']);
    expect(buildAabCalled, isTrue);
    expect(
      fakeAnalytics.sentEvents,
      contains(Event.flutterBuildInfo(label: 'manifest-impeller-enabled', buildType: 'android')),
    );
  });

  test('records unified analytics usage values', () async {
    createMinimalProject();

    final command = BuildAppBundleCommand(
      androidBuilder: FakeAndroidBuilder(),
      androidContext: androidContext,
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      templateLocator: const TemplateLocator(flutterRoot: ''),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(
        featureFlags: TestFeatureFlags(isHcppEnabled: true),
        toolContext: toolContext,
      ),
    );

    final CommandRunner<void> runner = TestFlutterCommandRunner(
      featureFlags: TestFeatureFlags(isHcppEnabled: true),
      toolContext: toolContext,
    )..addCommand(command);
    await runner.run(<String>['appbundle', '--no-pub']);
    final Event event = await command.unifiedAnalyticsUsageValues('appbundle');
    expect(
      event,
      Event.commandUsageValues(
        workflow: 'appbundle',
        commandHasTerminal: false,
        buildAppBundleTargetPlatform: 'android-arm,android-arm64,android-x64',
        buildAppBundleBuildMode: 'release',
        buildBundleEnableHcpp: true,
      ),
    );
  });

  test('passes targetPlatform and deferred components options', () async {
    createMinimalProject();

    AndroidBuildInfo? capturedBuildInfo;
    bool? capturedDeferredComponentsEnabled;
    final fakeBuilder = _RecordingAndroidBuilder(
      onBuildAab:
          ({
            required FlutterProject project,
            required AndroidBuildInfo androidBuildInfo,
            required String target,
            bool validateDeferredComponents = true,
            bool deferredComponentsEnabled = false,
            bool configOnly = false,
          }) {
            capturedBuildInfo = androidBuildInfo;
            capturedDeferredComponentsEnabled = deferredComponentsEnabled;
          },
    );

    final command = BuildAppBundleCommand(
      androidBuilder: fakeBuilder,
      androidContext: androidContext,
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      templateLocator: const TemplateLocator(flutterRoot: ''),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
    );

    await createTestCommandRunner(command).run(const <String>[
      'appbundle',
      '--no-pub',
      '--target-platform=android-arm64',
      '--profile',
      '--no-deferred-components',
    ]);

    expect(capturedBuildInfo, isNotNull);
    expect(capturedBuildInfo!.targetArchs, <CpuArch>[CpuArch.arm64]);
    expect(capturedBuildInfo!.buildInfo.mode, BuildMode.profile);
    expect(capturedDeferredComponentsEnabled, isFalse);
  });

  group('HCPP intent analytics', () {
    void writeHcppManifestValue(String value) {
      final File manifestFile = fs.file('android/app/src/main/AndroidManifest.xml');
      manifestFile.writeAsStringSync(
        manifestFile.readAsStringSync().replaceFirst(
          '</application>',
          '        <meta-data\n'
              '            android:name="io.flutter.embedding.android.EnableHcpp"\n'
              '            android:value="$value" />\n'
              '    </application>',
        ),
      );
    }

    List<Event> hcppBuildInfoEvents() {
      return fakeAnalytics.sentEvents
          .where(
            (Event event) =>
                event.eventName == DashEvent.flutterBuildInfo &&
                (event.eventData['label'] as String? ?? '').startsWith('hcpp-'),
          )
          .toList();
    }

    Future<void> runAppBundleBuild({
      List<String> extraArgs = const <String>[],
      FeatureFlags? featureFlags,
      AndroidBuilder? androidBuilder,
    }) async {
      final command = BuildAppBundleCommand(
        androidBuilder: androidBuilder ?? FakeAndroidBuilder(),
        androidContext: androidContext,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        templateLocator: const TemplateLocator(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(
          analytics: fakeAnalytics,
          featureFlags: featureFlags ?? TestFeatureFlags(),
          toolContext: toolContext,
        ),
      );
      final CommandRunner<void> runner = TestFlutterCommandRunner(
        analytics: fakeAnalytics,
        featureFlags: featureFlags ?? TestFeatureFlags(),
        toolContext: toolContext,
      )..addCommand(command);
      await runner.run(<String>['appbundle', '--no-pub', ...extraArgs]);
    }

    test('reports hcpp-default when unconfigured and channel default is off', () async {
      createMinimalProject();
      await runAppBundleBuild(featureFlags: TestFeatureFlags());
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(label: 'hcpp-default', buildType: 'android', command: 'appbundle'),
      ]);
    });

    test('reports hcpp-default when unconfigured and channel default is on', () async {
      createMinimalProject();
      await runAppBundleBuild(featureFlags: TestFeatureFlags(isHcppEnabled: true));
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(label: 'hcpp-default', buildType: 'android', command: 'appbundle'),
      ]);
    });

    test('reports config intent when feature flag is explicitly enabled', () async {
      createMinimalProject();
      await runAppBundleBuild(featureFlags: TestFeatureFlags(explicitHcppEnabled: true));
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-enabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'config',
        ),
      ]);
    });

    test('reports config intent when feature flag is explicitly disabled', () async {
      createMinimalProject();
      final featureFlags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: FlutterFeaturesConfig(
          globalConfig: FakeConfig(<String, Object?>{'enable-hcpp': false}),
          platform: platform,
          projectManifest: null,
        ),
        platform: platform,
      );
      await runAppBundleBuild(featureFlags: featureFlags);
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-disabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'config',
        ),
      ]);
    });

    test('reports manifest intent over explicit feature config', () async {
      createMinimalProject();
      writeHcppManifestValue('false');
      await runAppBundleBuild(featureFlags: TestFeatureFlags(explicitHcppEnabled: true));
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-disabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'manifest',
        ),
      ]);
    });

    test('reports manifest enabled intent over disabled feature config', () async {
      createMinimalProject();
      writeHcppManifestValue('true');
      await runAppBundleBuild(featureFlags: TestFeatureFlags(explicitHcppEnabled: false));
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-enabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'manifest',
        ),
      ]);
    });

    test('reports manifest unknown intent for placeholder over config', () async {
      createMinimalProject();
      writeHcppManifestValue(r'${enableHcpp}');
      await runAppBundleBuild(featureFlags: TestFeatureFlags(explicitHcppEnabled: true));
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-unknown',
          buildType: 'android',
          command: 'appbundle',
          settings: 'manifest',
        ),
      ]);
    });

    test('reports flag enabled intent over manifest false and config false', () async {
      createMinimalProject();
      writeHcppManifestValue('false');
      await runAppBundleBuild(
        extraArgs: const <String>['--enable-hcpp'],
        featureFlags: TestFeatureFlags(explicitHcppEnabled: false),
      );
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-enabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'flag',
        ),
      ]);
    });

    test('reports flag disabled intent over manifest true and config true', () async {
      createMinimalProject();
      writeHcppManifestValue('true');
      await runAppBundleBuild(
        extraArgs: const <String>['--no-enable-hcpp'],
        featureFlags: TestFeatureFlags(explicitHcppEnabled: true),
      );
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-disabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'flag',
        ),
      ]);
    });

    test('reports flag intent over config when manifest is silent', () async {
      createMinimalProject();
      await runAppBundleBuild(
        extraArgs: const <String>['--no-enable-hcpp'],
        featureFlags: TestFeatureFlags(explicitHcppEnabled: true),
      );
      expect(hcppBuildInfoEvents(), <Event>[
        Event.flutterBuildInfo(
          label: 'hcpp-disabled',
          buildType: 'android',
          command: 'appbundle',
          settings: 'flag',
        ),
      ]);
    });

    test('does not report HCPP intent when build fails', () async {
      createMinimalProject();
      final failingBuilder = _RecordingAndroidBuilder(
        onBuildAab:
            ({
              required FlutterProject project,
              required AndroidBuildInfo androidBuildInfo,
              required String target,
              bool validateDeferredComponents = true,
              bool deferredComponentsEnabled = false,
              bool configOnly = false,
            }) {
              throwToolExit('Gradle build failed');
            },
      );
      await expectLater(
        runAppBundleBuild(
          extraArgs: const <String>['--no-enable-hcpp'],
          androidBuilder: failingBuilder,
        ),
        throwsToolExit(message: 'Gradle build failed'),
      );
      expect(hcppBuildInfoEvents(), isEmpty);
    });
  });
}

class _RecordingAndroidBuilder extends FakeAndroidBuilder {
  _RecordingAndroidBuilder({this.onBuildAab});

  final void Function({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool validateDeferredComponents,
    bool deferredComponentsEnabled,
    bool configOnly,
  })?
  onBuildAab;

  @override
  Future<void> buildAab({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool validateDeferredComponents = true,
    bool deferredComponentsEnabled = false,
    bool configOnly = false,
  }) async {
    onBuildAab?.call(
      project: project,
      androidBuildInfo: androidBuildInfo,
      target: target,
      validateDeferredComponents: validateDeferredComponents,
      deferredComponentsEnabled: deferredComponentsEnabled,
      configOnly: configOnly,
    );
  }
}
