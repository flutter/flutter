// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_appbundle.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/android_common.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late BufferLogger logger;
  late MemoryFileSystem fs;
  late FakeProcessManager processManager;
  late Platform platform;
  late Cache cache;
  late FakeAnalytics fakeAnalytics;
  late FlutterProjectFactory projectFactory;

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
    projectFactory = FlutterProjectFactory(fileSystem: fs, logger: logger, config: FakeConfig());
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
      context: _TestBuildAppBundleCommandContext(
        androidBuilder: FakeAndroidBuilder(),
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        projectFactory: projectFactory,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
      ),
    );
    expect(command.aliases, contains('aab'));
  });

  test('throws ToolExit if androidSdk is null', () async {
    createMinimalProject();

    final command = BuildAppBundleCommand(
      context: _TestBuildAppBundleCommandContext(
        androidBuilder: FakeAndroidBuilder(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        projectFactory: projectFactory,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
      ),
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
      context: _TestBuildAppBundleCommandContext(
        analytics: fakeAnalytics,
        androidBuilder: fakeBuilder,
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        projectFactory: projectFactory,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
      ),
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
      context: _TestBuildAppBundleCommandContext(
        androidBuilder: FakeAndroidBuilder(),
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        featureFlags: TestFeatureFlags(isHcppEnabled: true),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        projectFactory: projectFactory,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
      ),
    );

    final CommandRunner<void> runner = createTestCommandRunner(command);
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
      context: _TestBuildAppBundleCommandContext(
        analytics: fakeAnalytics,
        androidBuilder: fakeBuilder,
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        projectFactory: projectFactory,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        templateRenderer: const MustacheTemplateRenderer(),
      ),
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

class _TestBuildAppBundleCommandContext extends TestPubAndToolingCommandContext
    implements BuildAppBundleCommandContext {
  _TestBuildAppBundleCommandContext({
    required this.androidBuilder,
    AndroidSdk? androidSdk,
    super.analytics,
    super.cache,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    this._processManager,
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
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.empty();
}
