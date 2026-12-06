// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/precache.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late FakeCache cache;

  setUp(() {
    cache = FakeCache();
    cache.isUpToDateValue = false;
  });

  test('precache description explains currently enabled platforms', () {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      platform: FakePlatform(environment: <String, String>{}),
      featureFlags: TestFeatureFlags(),
    );

    expect(command.description, contains('enabled by the current host and Flutter configuration'));
    expect(command.description, contains('flutter config --list'));
    expect(command.description, contains('(Not set)'));
  });

  test('precache should acquire lock', () async {
    final Platform platform = FakePlatform(environment: <String, String>{});
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      platform: platform,
      featureFlags: TestFeatureFlags(),
    );
    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.locked, true);
  });

  test('precache should not re-entrantly acquire lock', () async {
    final Platform platform = FakePlatform(
      operatingSystem: 'windows',
      environment: <String, String>{'FLUTTER_ROOT': 'flutter', 'FLUTTER_ALREADY_LOCKED': 'true'},
    );
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: platform,
    );
    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.locked, false);
  });

  test('precache downloads web artifacts on dev branch when feature is enabled.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isWebEnabled: true),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--web', '--no-android', '--no-ios']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.web,
      }),
    );
  });

  test('precache does not download web artifacts on dev branch when feature is enabled.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--web', '--no-android', '--no-ios']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.universal,
        DevelopmentArtifact.informative,
      }),
    );
  });

  test('precache downloads macOS artifacts on dev branch when macOS is enabled.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--macos', '--no-android', '--no-ios']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.macOS,
      }),
    );
  });

  test(
    'precache does not download macOS artifacts on dev branch when feature is enabled.',
    () async {
      final command = PrecacheCommand(
        cache: cache,
        toolContext: FakeToolContext(),
        logger: BufferLogger.test(),
        featureFlags: TestFeatureFlags(),
        platform: FakePlatform(environment: <String, String>{}),
      );
      await createTestCommandRunner(command)
          .run(const <String>['precache', '--macos', '--no-android', '--no-ios']);

      expect(
        cache.artifacts,
        unorderedEquals(<DevelopmentArtifact>{
          DevelopmentArtifact.universal,
          DevelopmentArtifact.informative,
        }),
      );
    },
  );

  test('precache downloads Windows artifacts on dev branch when feature is enabled.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--windows', '--no-android', '--no-ios']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.windows,
      }),
    );
  });

  test(
    'precache does not download Windows artifacts on dev branch when feature is enabled.',
    () async {
      final command = PrecacheCommand(
        cache: cache,
        toolContext: FakeToolContext(),
        logger: BufferLogger.test(),
        featureFlags: TestFeatureFlags(),
        platform: FakePlatform(environment: <String, String>{}),
      );
      await createTestCommandRunner(command)
          .run(const <String>['precache', '--windows', '--no-android', '--no-ios']);

      expect(
        cache.artifacts,
        unorderedEquals(<DevelopmentArtifact>{
          DevelopmentArtifact.universal,
          DevelopmentArtifact.informative,
        }),
      );
    },
  );

  test('precache downloads Linux artifacts on dev branch when feature is enabled.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--linux', '--no-android', '--no-ios']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.linux,
      }),
    );
  });

  test(
    'precache does not download Linux artifacts on dev branch when feature is enabled.',
    () async {
      final command = PrecacheCommand(
        cache: cache,
        toolContext: FakeToolContext(),
        logger: BufferLogger.test(),
        featureFlags: TestFeatureFlags(),
        platform: FakePlatform(environment: <String, String>{}),
      );
      await createTestCommandRunner(command)
          .run(const <String>['precache', '--linux', '--no-android', '--no-ios']);

      expect(
        cache.artifacts,
        unorderedEquals(<DevelopmentArtifact>{
          DevelopmentArtifact.universal,
          DevelopmentArtifact.informative,
        }),
      );
    },
  );

  test('precache exits if requesting mismatched artifacts.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );

    expect(
      createTestCommandRunner(command)
          .run(const <String>['precache', '--no-android', '--android_gen_snapshot']),
      throwsToolExit(message: '--android_gen_snapshot requires --android'),
    );
  });

  test('precache adds artifact flags to requested artifacts', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
        isFuchsiaEnabled: true,
      ),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>[
      'precache',
      '--ios',
      '--android',
      '--web',
      '--macos',
      '--linux',
      '--windows',
      '--fuchsia',
      '--flutter_runner',
    ]);
    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.iOS,
        DevelopmentArtifact.androidGenSnapshot,
        DevelopmentArtifact.androidMaven,
        DevelopmentArtifact.androidInternalBuild,
        DevelopmentArtifact.web,
        DevelopmentArtifact.macOS,
        DevelopmentArtifact.linux,
        DevelopmentArtifact.windows,
        DevelopmentArtifact.fuchsia,
        DevelopmentArtifact.flutterRunner,
      }),
    );
  });

  test('precache expands android artifacts when the android flag is used', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>['precache', '--no-ios', '--android']);
    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.androidGenSnapshot,
        DevelopmentArtifact.androidMaven,
        DevelopmentArtifact.androidInternalBuild,
      }),
    );
  });

  test('precache adds artifact flags to requested android artifacts', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>[
      'precache',
      '--no-ios',
      '--android',
      '--android_gen_snapshot',
      '--android_maven',
      '--android_internal_build',
    ]);
    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.androidGenSnapshot,
        DevelopmentArtifact.androidMaven,
        DevelopmentArtifact.androidInternalBuild,
      }),
    );
  });

  test('precache downloads iOS and Android artifacts by default', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );

    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.iOS,
        DevelopmentArtifact.androidGenSnapshot,
        DevelopmentArtifact.androidMaven,
        DevelopmentArtifact.androidInternalBuild,
      }),
    );
  });

  test('precache --all-platforms gets all artifacts', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
        isFuchsiaEnabled: true,
      ),
      platform: FakePlatform(environment: <String, String>{}),
    );

    await createTestCommandRunner(command).run(const <String>['precache', '--all-platforms']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.iOS,
        DevelopmentArtifact.androidGenSnapshot,
        DevelopmentArtifact.androidMaven,
        DevelopmentArtifact.androidInternalBuild,
        DevelopmentArtifact.web,
        DevelopmentArtifact.macOS,
        DevelopmentArtifact.linux,
        DevelopmentArtifact.windows,
        DevelopmentArtifact.fuchsia,
        DevelopmentArtifact.flutterRunner,
      }),
    );
  });

  test('precache with default artifacts does not override platform filtering', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(environment: <String, String>{}),
    );

    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.platformOverrideArtifacts, <String>{});
  });

  test('precache with explicit artifact options overrides platform filtering', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      platform: FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{'FLUTTER_ROOT': 'flutter', 'FLUTTER_ALREADY_LOCKED': 'true'},
      ),
    );

    await createTestCommandRunner(command)
        .run(const <String>['precache', '--no-ios', '--no-android', '--macos']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.macOS,
      }),
    );
    expect(cache.platformOverrideArtifacts, <String>{'macos'});
  });

  test('precache deletes artifact stampfiles when --force is provided', () async {
    cache.isUpToDateValue = true;
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>['precache', '--force']);

    expect(cache.clearedStampFiles, true);
  });

  test('precache downloads all enabled platforms if no flags are provided.', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isWindowsEnabled: true,
        isMacOSEnabled: true,
        isIOSEnabled: false,
        isAndroidEnabled: false,
      ),
      platform: FakePlatform(environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.web,
        DevelopmentArtifact.macOS,
        DevelopmentArtifact.windows,
        DevelopmentArtifact.linux, DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        // iOS and android specifically excluded
      }),
    );
  });

  test('precache --host-arch overrides cache hostPlatformOverride', () async {
    final command = PrecacheCommand(
      cache: cache,
      toolContext: FakeToolContext(),
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(operatingSystem: 'macos', environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>['precache', '--host-arch=x64']);

    expect(cache.osUtils.hostPlatformOverride, HostPlatform.darwin_x64);
  });

  test('precache invokes ExtensionArtifactManager with explicit platform filter when flags are provided and normalizes macos to darwin', () async {
    final fakeArtifactManager = FakeExtensionArtifactManager();
    final toolContext = FakeToolContext(cache: cache);
    final command = PrecacheCommand(
      cache: cache,
      logger: BufferLogger.test(),
      featureFlags: TestFeatureFlags(
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isToolExtensionsEnabled: true,
      ),
      platform: FakePlatform(),
      extensionArtifactManager: fakeArtifactManager,
      toolContext: toolContext,
    );
    await createTestCommandRunner(command)
        .run(const <String>['precache', '--linux', '--macos', '--android']);

    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(
      fakeArtifactManager.requestedTargetPlatforms,
      equals(const <String>{'linux', 'darwin', 'android'}),
    );
    expect(fakeArtifactManager.requestedForce, isFalse);
  });

  test('precache passes null targetPlatforms, forwards --force, and defers Already up-to-date until extension artifacts finish', () async {
    cache.isUpToDateValue = true;
    final loggerWithDownloads = BufferLogger.test();
    final fakeArtifactManager = FakeExtensionArtifactManager(
      downloadedArtifacts: const <String, ResolvedExtensionArtifact>{
        'custom_bin': ResolvedExtensionArtifact(path: '/cache/custom_bin'),
      },
    );
    final commandWithDownloads = PrecacheCommand(
      cache: cache,
      logger: loggerWithDownloads,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      platform: FakePlatform(),
      extensionArtifactManager: fakeArtifactManager,
      toolContext: FakeToolContext(cache: cache),
    );
    await createTestCommandRunner(commandWithDownloads).run(const <String>['precache', '--force']);

    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(fakeArtifactManager.requestedTargetPlatforms, isNull);
    expect(fakeArtifactManager.requestedForce, isTrue);
    expect(loggerWithDownloads.statusText, isNot(contains('Already up-to-date.')));

    final loggerUpToDate = BufferLogger.test();
    final commandUpToDate = PrecacheCommand(
      cache: cache,
      logger: loggerUpToDate,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      platform: FakePlatform(),
      extensionArtifactManager: FakeExtensionArtifactManager(),
      toolContext: FakeToolContext(cache: cache),
    );
    await createTestCommandRunner(commandUpToDate).run(const <String>['precache']);
    expect(loggerUpToDate.statusText, contains('Already up-to-date.'));
  });
}

class FakeCache extends Fake implements Cache {
  bool isUpToDateValue = false;
  bool clearedStampFiles = false;
  bool locked = false;
  Set<DevelopmentArtifact>? artifacts;

  @override
  Future<void> lock() async {
    locked = true;
  }

  @override
  void releaseLock() {
    locked = false;
  }

  @override
  Future<bool> isUpToDate() async => isUpToDateValue;

  @override
  Future<void> updateAll(Set<DevelopmentArtifact> requiredArtifacts, {bool offline = false}) async {
    artifacts = requiredArtifacts;
  }

  @override
  void clearStampFiles() {
    clearedStampFiles = true;
  }

  @override
  Set<String>? platformOverrideArtifacts;

  @override
  bool includeAllPlatforms = false;

  String? _flutterRoot;

  @override
  String get flutterRoot => _flutterRoot ?? '';

  @override
  set flutterRoot(String? value) => _flutterRoot = value;

  @override
  late final OperatingSystemUtils osUtils = FakeOperatingSystemUtils();
}
