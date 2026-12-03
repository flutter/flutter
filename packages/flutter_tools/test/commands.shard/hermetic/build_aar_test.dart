// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_aar.dart';
import 'package:flutter_tools/src/project.dart';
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

  test('will not build an AAR for a plugin', () async {
    fs.file('pubspec.yaml').writeAsStringSync('''
name: foo_bar

flutter:
  plugin:
    platforms:
      some_platform:
        null
''');

    final command = BuildAarCommand(
      context: _TestBuildAarCommandContext(
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        projectFactory: projectFactory,
      ),
    );

    expect(
      createTestCommandRunner(command).run(const <String>['aar', '--no-pub']),
      throwsToolExit(message: 'AARs can only be built from modules'),
    );
    expect(processManager, hasNoRemainingExpectations);
  });

  test('will build an AAR for a module', () async {
    fs.file('pubspec.yaml').writeAsStringSync('''
name: foo_bar

flutter:
  module:
    foo: bar
''');
    final Directory dotAndroidDir = fs.directory('.android')..createSync(recursive: true);
    dotAndroidDir.childFile('gradlew').createSync();

    final command = BuildAarCommand(
      context: _TestBuildAarCommandContext(
        analytics: fakeAnalytics,
        androidBuilder: FakeAndroidBuilder(),
        androidSdk: FakeAndroidSdk(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        projectFactory: projectFactory,
      ),
    );

    await createTestCommandRunner(command, fakeAnalytics).run(const <String>['aar', '--no-pub']);
    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.commandUsageValues(
          workflow: 'aar',
          commandHasTerminal: false,
          buildAarProjectType: 'module',
          buildAarTargetPlatform: 'android-arm,android-arm64,android-x64',
        ),
      ),
    );
  });

  test('throws ToolExit if androidSdk is null', () async {
    fs.file('pubspec.yaml').writeAsStringSync('''
name: foo_bar

flutter:
  module:
    foo: bar
''');

    final command = BuildAarCommand(
      context: _TestBuildAarCommandContext(
        androidBuilder: FakeAndroidBuilder(),
        cache: cache,
        fs: fs,
        logger: logger,
        platform: platform,
        projectFactory: projectFactory,
      ),
    );

    expect(
      createTestCommandRunner(command).run(const <String>['aar', '--no-pub']),
      throwsToolExit(message: 'No Android SDK found'),
    );
  });
}

class _TestBuildAarCommandContext extends TestPubAndToolingCommandContext
    implements BuildAarCommandContext {
  _TestBuildAarCommandContext({
    required this.androidBuilder,
    AndroidSdk? androidSdk,
    super.analytics,
    super.cache,
    super.fs,
    super.logger,
    super.platform,
    super.projectFactory,
  }) : androidSdkLocator = AndroidSdkLocator.fixed(androidSdk);

  @override
  final AndroidBuilder androidBuilder;

  @override
  final AndroidSdkLocator androidSdkLocator;
}
