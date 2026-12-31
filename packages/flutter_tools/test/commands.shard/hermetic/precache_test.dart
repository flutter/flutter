// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:isolate';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/precache.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late FakeCache cache;

  setUp(() {
    cache = FakeCache();
    cache.isUpToDateValue = false;
  });

  PrecacheCommand createPrecacheCommand({
    ExtensionArtifactManager? extensionArtifactManager,
    FeatureFlags? featureFlags,
    Logger? logger,
    Platform? platform,
  }) => PrecacheCommand(
    context: TestFlutterCommandContext(
      cache: cache,
      featureFlags: featureFlags ?? TestFeatureFlags(),
      logger: logger ?? BufferLogger.test(),
      platform: platform ?? FakePlatform(environment: <String, String>{}),
    ),
    extensionArtifactManager: extensionArtifactManager,
  );

  test('precache description explains currently enabled platforms', () {
    final PrecacheCommand command = createPrecacheCommand();

    expect(command.description, contains('enabled by the current host and Flutter configuration'));
    expect(command.description, contains('flutter config --list'));
    expect(command.description, contains('(Not set)'));
  });

  test('precache should acquire lock', () async {
    final Platform platform = FakePlatform(environment: <String, String>{});
    final PrecacheCommand command = createPrecacheCommand(platform: platform);
    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.locked, true);
  });

  test('precache should not re-entrantly acquire lock', () async {
    final Platform platform = FakePlatform(
      operatingSystem: 'windows',
      environment: <String, String>{'FLUTTER_ROOT': 'flutter', 'FLUTTER_ALREADY_LOCKED': 'true'},
    );
    final PrecacheCommand command = createPrecacheCommand(platform: platform);
    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.locked, false);
  });

  test('precache downloads web artifacts on dev branch when feature is enabled.', () async {
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(isWebEnabled: true),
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
    final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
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
      final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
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
      final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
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
      final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand();

    expect(
      createTestCommandRunner(command)
          .run(const <String>['precache', '--no-android', '--android_gen_snapshot']),
      throwsToolExit(message: '--android_gen_snapshot requires --android'),
    );
  });

  test('precache adds artifact flags to requested artifacts', () async {
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
        isFuchsiaEnabled: true,
      ),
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
    final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand();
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
    final PrecacheCommand command = createPrecacheCommand();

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
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
        isFuchsiaEnabled: true,
      ),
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
    final PrecacheCommand command = createPrecacheCommand();

    await createTestCommandRunner(command).run(const <String>['precache']);

    expect(cache.platformOverrideArtifacts, <String>{});
  });

  test('precache with explicit artifact options overrides platform filtering', () async {
    final PrecacheCommand command = createPrecacheCommand(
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
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    await createTestCommandRunner(command).run(const <String>['precache', '--force']);

    expect(cache.clearedStampFiles, true);
  });

  test('precache downloads all enabled platforms if no flags are provided.', () async {
    final PrecacheCommand command = createPrecacheCommand(
      featureFlags: TestFeatureFlags(
        isWebEnabled: true,
        isLinuxEnabled: true,
        isWindowsEnabled: true,
        isMacOSEnabled: true,
        isIOSEnabled: false,
        isAndroidEnabled: false,
      ),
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
    final PrecacheCommand command = createPrecacheCommand(
      platform: FakePlatform(operatingSystem: 'macos', environment: <String, String>{}),
    );
    await createTestCommandRunner(command).run(const <String>['precache', '--host-arch=x64']);

    expect(cache.osUtils.hostPlatformOverride, HostPlatform.darwin_x64);
  });

  test('precache invokes ExtensionArtifactManager with explicit platform filter when flags are provided and normalizes macos to darwin', () async {
    final fakeArtifactManager = FakeExtensionArtifactManager();
    final PrecacheCommand command = createPrecacheCommand(
      extensionArtifactManager: fakeArtifactManager,
      featureFlags: TestFeatureFlags(
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isToolExtensionsEnabled: true,
      ),
      platform: FakePlatform(),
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
        'custom_bin': ResolvedExtensionArtifact(path: '/cache/custom_bin', downloaded: true),
      },
    );
    final PrecacheCommand commandWithDownloads = createPrecacheCommand(
      extensionArtifactManager: fakeArtifactManager,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      logger: loggerWithDownloads,
      platform: FakePlatform(),
    );
    await createTestCommandRunner(commandWithDownloads).run(const <String>['precache', '--force']);

    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(fakeArtifactManager.requestedTargetPlatforms, isNull);
    expect(fakeArtifactManager.requestedForce, isTrue);
    expect(loggerWithDownloads.statusText, isNot(contains('Already up-to-date.')));

    final loggerCached = BufferLogger.test();
    final PrecacheCommand commandCached = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(
        downloadedArtifacts: const <String, ResolvedExtensionArtifact>{
          'custom_bin': ResolvedExtensionArtifact(path: '/cache/custom_bin'),
        },
      ),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      logger: loggerCached,
      platform: FakePlatform(),
    );
    await createTestCommandRunner(commandCached).run(const <String>['precache']);
    expect(loggerCached.statusText, contains('Already up-to-date.'));

    final loggerUpToDate = BufferLogger.test();
    final PrecacheCommand commandUpToDate = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(),
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      logger: loggerUpToDate,
      platform: FakePlatform(),
    );
    await createTestCommandRunner(commandUpToDate).run(const <String>['precache']);
    expect(loggerUpToDate.statusText, contains('Already up-to-date.'));
  });

  test('precache --extension-artifacts precaches only extension artifacts without updating built-in cache', () async {
    final logger = BufferLogger.test();
    final fakeArtifactManager = FakeExtensionArtifactManager(
      downloadedArtifacts: const <String, ResolvedExtensionArtifact>{
        'custom_engine': ResolvedExtensionArtifact(path: '/cache/custom_engine', downloaded: true),
      },
    );
    final PrecacheCommand command = createPrecacheCommand(
      extensionArtifactManager: fakeArtifactManager,
      featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      logger: logger,
      platform: FakePlatform(),
    );

    await createTestCommandRunner(command)
        .run(const <String>['precache', '--extension-artifacts', '--force']);

    // FlutterCommandRunner only updates engine_stamp (informative); PrecacheCommand skips built-in platform/universal artifacts.
    expect(cache.artifacts, equals(<DevelopmentArtifact>{DevelopmentArtifact.informative}));
    expect(cache.clearedStampFiles, isFalse);
    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(fakeArtifactManager.requestedTargetPlatforms, isNull);
    expect(fakeArtifactManager.requestedForce, isTrue);
    expect(fakeArtifactManager.requestedFailOnError, isTrue);
    expect(logger.statusText, isNot(contains('Already up-to-date.')));

    final cachedLogger = BufferLogger.test();
    final PrecacheCommand cachedCommand = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(
        downloadedArtifacts: const <String, ResolvedExtensionArtifact>{
          'custom_engine': ResolvedExtensionArtifact(path: '/cache/custom_engine'),
        },
      ),
      featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      logger: cachedLogger,
      platform: FakePlatform(),
    );
    await createTestCommandRunner(cachedCommand)
        .run(const <String>['precache', '--extension-artifacts']);
    expect(cachedLogger.statusText, contains('Already up-to-date.'));
  });

  test('precache --extension-target-platform filters extension target platforms and skips built-in cache unless combined with built-in flags', () async {
    final fakeArtifactManager = FakeExtensionArtifactManager();
    final PrecacheCommand extOnlyCommand = createPrecacheCommand(
      extensionArtifactManager: fakeArtifactManager,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );

    await createTestCommandRunner(extOnlyCommand)
        .run(const <String>['precache', '--extension-target-platform=elinux-arm64,elinux-x64']);

    // FlutterCommandRunner only updates engine_stamp (informative); PrecacheCommand skips built-in platform/universal artifacts.
    expect(cache.artifacts, equals(<DevelopmentArtifact>{DevelopmentArtifact.informative}));
    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(
      fakeArtifactManager.requestedTargetPlatforms,
      equals(const <String>{'elinux-arm64', 'elinux-x64'}),
    );
    expect(fakeArtifactManager.requestedFailOnError, isTrue);

    // Combining --linux with --extension-target-platform updates built-in Linux and
    // filters extensions strictly to the requested extension target platform.
    final combinedArtifactManager = FakeExtensionArtifactManager();
    final PrecacheCommand combinedCommand = createPrecacheCommand(
      extensionArtifactManager: combinedArtifactManager,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );

    await createTestCommandRunner(combinedCommand)
        .run(const <String>['precache', '--linux', '--extension-target-platform=elinux-arm64']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.linux,
      }),
    );
    expect(
      combinedArtifactManager.requestedTargetPlatforms,
      equals(const <String>{'elinux-arm64'}),
    );
    expect(combinedArtifactManager.requestedFailOnError, isTrue);
  });

  test('precache --linux --extension-artifacts updates built-in Linux and requests all extension targets', () async {
    final fakeArtifactManager = FakeExtensionArtifactManager();
    final PrecacheCommand command = createPrecacheCommand(
      extensionArtifactManager: fakeArtifactManager,
      featureFlags: TestFeatureFlags(isLinuxEnabled: true, isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );

    await createTestCommandRunner(command)
        .run(const <String>['precache', '--linux', '--extension-artifacts']);

    expect(
      cache.artifacts,
      unorderedEquals(<DevelopmentArtifact>{
        DevelopmentArtifact.informative,
        DevelopmentArtifact.universal,
        DevelopmentArtifact.linux,
      }),
    );
    expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isTrue);
    expect(fakeArtifactManager.requestedTargetPlatforms, isNull);
    expect(fakeArtifactManager.requestedFailOnError, isTrue);
  });

  test(
    'precache --no-extension-artifacts and global --no-extensions skip ExtensionArtifactManager',
    () async {
      final fakeArtifactManager = FakeExtensionArtifactManager();
      final PrecacheCommand command = createPrecacheCommand(
        extensionArtifactManager: fakeArtifactManager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        platform: FakePlatform(),
      );

      await createTestCommandRunner(command)
          .run(const <String>['precache', '--no-extension-artifacts']);

      expect(cache.artifacts, isNotNull);
      expect(fakeArtifactManager.ensureArtifactsDownloadedCalled, isFalse);

      final globalSafeModeArtifactManager = FakeExtensionArtifactManager();
      final PrecacheCommand globalSafeModeCommand = createPrecacheCommand(
        extensionArtifactManager: globalSafeModeArtifactManager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        platform: FakePlatform(),
      );
      await createTestCommandRunner(globalSafeModeCommand)
          .run(const <String>['--no-extensions', 'precache']);
      expect(globalSafeModeArtifactManager.ensureArtifactsDownloadedCalled, isFalse);
    },
  );

  test('precache validates --extension-artifacts, --extension-target-platform, global --no-extensions, and feature flag', () async {
    final PrecacheCommand conflictCommand = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(),
      featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );
    await expectLater(
      createTestCommandRunner(conflictCommand).run(const <String>[
        'precache',
        '--no-extension-artifacts',
        '--extension-target-platform=elinux-arm64',
      ]),
      throwsToolExit(message: '--extension-target-platform requires --extension-artifacts'),
    );

    final PrecacheCommand globalDisabledConflict = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(),
      featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );
    await expectLater(
      createTestCommandRunner(globalDisabledConflict)
          .run(const <String>['--no-extensions', 'precache', '--extension-artifacts']),
      throwsToolExit(
        message:
            'Cannot precache extension artifacts when tool extensions are disabled via '
            '"--no-extensions".',
      ),
    );

    final PrecacheCommand invalidPlatformCommand = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(),
      featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
      platform: FakePlatform(),
    );
    await expectLater(
      createTestCommandRunner(invalidPlatformCommand)
          .run(const <String>['precache', '--extension-target-platform=../bad']),
      throwsToolExit(
        message: 'Invalid value "../bad" for --extension-target-platform: expected a single path segment.',
      ),
    );

    final PrecacheCommand disabledCommand = createPrecacheCommand(
      extensionArtifactManager: FakeExtensionArtifactManager(),
      featureFlags: TestFeatureFlags(),
      platform: FakePlatform(),
    );
    await expectLater(
      createTestCommandRunner(disabledCommand)
          .run(const <String>['precache', '--extension-artifacts']),
      throwsToolExit(message: 'Tool extensions are not enabled'),
    );
  });

  test(
    'precache --extension-artifacts fails via ToolExit when ExtensionManager initialization fails',
    () async {
      final fs = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
      final toolContext = FakeToolContext(
        fs: fs,
        logger: logger,
        os: FakeOperatingSystemUtils(),
        platform: FakePlatform(),
      );
      final artifactManager = ExtensionArtifactManager(
        cacheDir: fs.directory('/precache_init_err_cache'),
        extensionManager: _ThrowingInitPrecacheExtensionManager(
          StateError('failed to discover extensions'),
        ),
        featureFlags: featureFlags,
        toolContext: toolContext,
      );
      final PrecacheCommand command = createPrecacheCommand(
        extensionArtifactManager: artifactManager,
        featureFlags: featureFlags,
        logger: logger,
        platform: FakePlatform(),
      );

      await expectLater(
        createTestCommandRunner(command).run(const <String>['precache', '--extension-artifacts']),
        throwsToolExit(
          message:
              'Failed to initialize tool extensions for artifacts: '
              'Bad state: failed to discover extensions',
        ),
      );
      expect(logger.statusText, isNot(contains('Already up-to-date.')));
    },
  );

  test('precache exits via ToolExit when ArtifactService throws ToolExtensionException', () async {
    cache.isUpToDateValue = true;
    final fs = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final featureFlags = TestFeatureFlags(isToolExtensionsEnabled: true);
    final toolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      os: FakeOperatingSystemUtils(),
      platform: FakePlatform(),
    );
    final manager = ExtensionManager(
      entryPoints: <ExtensionEntryPoint>[_throwingArtifactExtensionEntryPoint],
      featureFlags: featureFlags,
      toolContext: toolContext,
    );
    addTearDown(manager.dispose);
    final artifactManager = ExtensionArtifactManager(
      cacheDir: fs.directory('/precache_err_cache'),
      extensionManager: manager,
      featureFlags: featureFlags,
      toolContext: toolContext,
    );

    final PrecacheCommand command = createPrecacheCommand(
      extensionArtifactManager: artifactManager,
      featureFlags: featureFlags,
      logger: logger,
      platform: FakePlatform(),
    );

    await expectLater(
      createTestCommandRunner(command).run(const <String>['precache']),
      throwsToolExit(
        message:
            'Failed to query artifacts from extension (package:throwing_precache_ext): '
            'No artifacts published for this engine revision.',
      ),
    );
    expect(logger.statusText, isNot(contains('Already up-to-date.')));
  });
}

void _throwingArtifactExtensionEntryPoint(SendPort sendPort) {
  ToolExtensionEntryPoint.run(
    sendPort,
    <ToolExtensionService>[_ThrowingPrecacheArtifactService()],
    extensionName: 'throwing_precache_ext',
    supportedPlatforms: const <String>{'linux'},
  );
}

final class _ThrowingPrecacheArtifactService extends ArtifactService {
  @override
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
    Set<BuildMode>? buildModes,
    String? engineGitRevision,
  }) async {
    throw const ToolExtensionException('No artifacts published for this engine revision.');
  }
}

final class _ThrowingInitPrecacheExtensionManager extends FakeExtensionManager {
  _ThrowingInitPrecacheExtensionManager(this._error);

  final Object _error;

  @override
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {
    Error.throwWithStackTrace(_error, StackTrace.current);
  }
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
  Future<void> updateAll(
    Set<DevelopmentArtifact> requiredArtifacts, {
    bool offline = false,
    bool force = false,
  }) async {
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
