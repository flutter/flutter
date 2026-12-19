// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi' show Abi;

import 'package:collection/collection.dart' show IterableExtension;
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/flutter_cache.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fake_http_client.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

const unameCommandForX64 = FakeCommand(command: <String>['uname', '-m'], stdout: 'x86_64');

const unameCommandForArm64 = FakeCommand(command: <String>['uname', '-m'], stdout: 'aarch64');

void main() {
  const kWhichSysctlCommand = FakeCommand(command: <String>['which', 'sysctl']);

  // x64 host.
  const kx64CheckCommand = FakeCommand(
    command: <String>['sysctl', 'hw.optional.arm64'],
    exitCode: 1,
  );
  late FakeProcessManager fakeProcessManager;

  setUp(() {
    fakeProcessManager = FakeProcessManager.empty();
  });

  Cache createCache(Platform platform, {Abi? currentAbi}) {
    return Cache.test(
      platform: platform,
      processManager: fakeProcessManager,
      currentAbi: currentAbi,
    );
  }

  group('Cache.checkLockAcquired', () {
    setUp(() {
      Cache.enableLocking();
    });

    tearDown(() {
      // Restore locking to prevent potential side-effects in
      // tests outside this group (this option is globally shared).
      Cache.enableLocking();
    });

    test('should throw when locking is not acquired', () {
      final cache = Cache.test(processManager: FakeProcessManager.any());

      expect(cache.checkLockAcquired, throwsStateError);
    });

    test('should not throw when locking is disabled', () {
      final cache = Cache.test(processManager: FakeProcessManager.any());
      Cache.disableLocking();

      expect(cache.checkLockAcquired, returnsNormally);
    });

    test('should not throw when lock is acquired', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(
        fileSystem: fileSystem,
        flutterRoot: '',
        processManager: FakeProcessManager.any(),
      );
      fileSystem.file(fileSystem.path.join('bin', 'cache', 'lockfile')).createSync(recursive: true);

      await cache.lock();

      expect(cache.checkLockAcquired, returnsNormally);
      expect(cache.releaseLock, returnsNormally);
    }, skip: true); // https://github.com/flutter/flutter/issues/87923

    test('throws tool exit when lockfile open fails', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
      fileSystem.file(fileSystem.path.join('bin', 'cache', 'lockfile')).createSync(recursive: true);

      expect(() async => cache.lock(), throwsToolExit());
      // TODO(zanderso): implement support for lock so this can be tested with the memory file system.
    }, skip: true); // https://github.com/flutter/flutter/issues/87923

    test('should not throw when FLUTTER_ALREADY_LOCKED is set', () {
      final cache = Cache.test(
        platform: FakePlatform(environment: <String, String>{'FLUTTER_ALREADY_LOCKED': 'true'}),
        processManager: FakeProcessManager.any(),
      );

      expect(cache.checkLockAcquired, returnsNormally);
    });
  });

  group('Cache', () {
    test('Continues on failed stamp file update', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_artifact.',
      );
      final Directory downloadDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_download.',
      );
      final Cache cache = FakeSecondaryCache()
        ..version = 'asdasd'
        ..artifactDirectory = artifactDir
        ..downloadDir = downloadDir
        ..onSetStamp = (String name, String version) {
          throw const FileSystemException('stamp write failed');
        };

      final artifact = FakeSimpleArtifact(cache);
      await artifact.update(FakeArtifactUpdater(), logger, fileSystem, FakeOperatingSystemUtils());

      expect(logger.warningText, contains('stamp write failed'));
    });

    test('Continues on missing version file', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_artifact.',
      );
      final Directory downloadDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_download.',
      );
      final Cache cache = FakeSecondaryCache()
        ..version =
            null // version is missing.
        ..artifactDirectory = artifactDir
        ..downloadDir = downloadDir;

      final artifact = FakeSimpleArtifact(cache);
      await artifact.update(FakeArtifactUpdater(), logger, fileSystem, FakeOperatingSystemUtils());

      expect(logger.warningText, contains('No known version for the artifact name "fake"'));
    });

    test('MaterialFonts continues on missing version file', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_artifact.',
      );
      final Directory downloadDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_download.',
      );
      final Cache cache = FakeSecondaryCache()
        ..version =
            null // version is missing.
        ..artifactDirectory = artifactDir
        ..downloadDir = downloadDir;

      final materialFonts = MaterialFonts(cache);
      await materialFonts.update(
        FakeArtifactUpdater(),
        logger,
        fileSystem,
        FakeOperatingSystemUtils(),
      );

      expect(
        logger.warningText,
        contains('No known version for the artifact name "material_fonts"'),
      );
    });

    test('Gradle wrapper should not be up to date, if some cached artifact is not available', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
      final gradleWrapper = GradleWrapper(cache);
      final Directory directory = cache.getCacheDir(
        fileSystem.path.join('artifacts', 'gradle_wrapper'),
      );
      fileSystem
          .file(fileSystem.path.join(directory.path, 'gradle', 'wrapper', 'gradle-wrapper.jar'))
          .createSync(recursive: true);

      expect(gradleWrapper.isUpToDateInner(fileSystem), false);
    });

    test('Gradle wrapper will delete .properties/NOTICES if they exist', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_cache_test_artifact.',
      );
      final cache = FakeSecondaryCache()
        ..artifactDirectory = artifactDir
        ..version = '123456';

      final operatingSystemUtils = OperatingSystemUtils(
        processManager: FakeProcessManager.any(),
        platform: FakePlatform(),
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
      );
      final gradleWrapper = GradleWrapper(cache);
      final File propertiesFile = fileSystem.file(
        fileSystem.path.join(artifactDir.path, 'gradle', 'wrapper', 'gradle-wrapper.properties'),
      )..createSync(recursive: true);
      final File noticeFile = fileSystem.file(fileSystem.path.join(artifactDir.path, 'NOTICE'))
        ..createSync(recursive: true);

      await gradleWrapper.updateInner(FakeArtifactUpdater(), fileSystem, operatingSystemUtils);

      expect(propertiesFile, isNot(exists));
      expect(noticeFile, isNot(exists));
    });

    test('Gradle wrapper should be up to date, only if all cached artifact are available', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
      final gradleWrapper = GradleWrapper(cache);
      final Directory directory = cache.getCacheDir(
        fileSystem.path.join('artifacts', 'gradle_wrapper'),
      );
      fileSystem
          .file(fileSystem.path.join(directory.path, 'gradle', 'wrapper', 'gradle-wrapper.jar'))
          .createSync(recursive: true);
      fileSystem.file(fileSystem.path.join(directory.path, 'gradlew')).createSync(recursive: true);
      fileSystem
          .file(fileSystem.path.join(directory.path, 'gradlew.bat'))
          .createSync(recursive: true);

      expect(gradleWrapper.isUpToDateInner(fileSystem), true);
    });

    test('should not be up to date, if some cached artifact is not', () async {
      final CachedArtifact artifact1 = FakeSecondaryCachedArtifact()..upToDate = true;
      final CachedArtifact artifact2 = FakeSecondaryCachedArtifact()..upToDate = false;
      final FileSystem fileSystem = MemoryFileSystem.test();

      final cache = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2],
        processManager: FakeProcessManager.any(),
      );

      expect(await cache.isUpToDate(), isFalse);
    });

    test('should be up to date, if all cached artifacts are', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = true;
      final artifact2 = FakeSecondaryCachedArtifact()..upToDate = true;
      final FileSystem fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2],
        processManager: FakeProcessManager.any(),
      );

      expect(await cache.isUpToDate(), isTrue);
    });

    test('should update cached artifacts which are not up to date', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = true;
      final artifact2 = FakeSecondaryCachedArtifact()..upToDate = false;
      final FileSystem fileSystem = MemoryFileSystem.test();

      final cache = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2],
        processManager: FakeProcessManager.any(),
      );

      await cache.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal});
      expect(artifact1.didUpdate, false);
      expect(artifact2.didUpdate, true);
    });

    test('should update up to date cached artifacts when force is true', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = true;
      final artifact2 = FakeSecondaryCachedArtifact()..upToDate = false;
      final artifact3 = FakeSecondaryCachedArtifact()
        ..upToDate = true
        ..developmentArtifact = DevelopmentArtifact.iOS;
      final FileSystem fileSystem = MemoryFileSystem.test();

      final cache = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2, artifact3],
        processManager: FakeProcessManager.any(),
      );

      await cache.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal}, force: true);
      expect(artifact1.didUpdate, true);
      expect(artifact2.didUpdate, true);
      expect(artifact3.didUpdate, false);
    });

    test('should skip EngineCachedArtifacts when local engine is provided', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = false;
      final fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
      final artifact2 = FakeEngineCachedArtifact(cache)..upToDate = false;

      final cacheWithArtifacts = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2],
        isLocalEngineBuilder: () => true,
        processManager: FakeProcessManager.any(),
      );

      await cacheWithArtifacts.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal});
      expect(artifact1.didUpdate, true);
      expect(artifact2.didUpdate, false);
    });

    test('should skip engine_stamp artifact when local engine is provided', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = false;
      final fileSystem = MemoryFileSystem.test();
      final artifact2 = FakeEngineStampArtifact()..upToDate = false;

      final cacheWithArtifacts = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2],
        isLocalEngineBuilder: () => true,
        processManager: FakeProcessManager.any(),
      );

      await cacheWithArtifacts.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal});
      expect(artifact1.didUpdate, true);
      expect(artifact2.didUpdate, false);
    });

    test('should skip EngineCachedArtifacts and engine_stamp when local engine is provided and force is true', () async {
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = true;
      final fileSystem = MemoryFileSystem.test();
      final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
      final artifact2 = FakeEngineCachedArtifact(cache)..upToDate = true;
      final artifact3 = FakeEngineStampArtifact()..upToDate = true;

      final cacheWithArtifacts = Cache.test(
        fileSystem: fileSystem,
        artifacts: <CachedArtifact>[artifact1, artifact2, artifact3],
        isLocalEngineBuilder: () => true,
        processManager: FakeProcessManager.any(),
      );

      await cacheWithArtifacts.updateAll(<DevelopmentArtifact>{
        DevelopmentArtifact.universal,
      }, force: true);
      expect(artifact1.didUpdate, true);
      expect(artifact2.didUpdate, false);
      expect(artifact3.didUpdate, false);
    });

    test(
      "getter dyLdLibEntry concatenates the output of each artifact's dyLdLibEntry getter",
      () async {
        final artifact1 = FakeIosUsbArtifacts();
        final artifact2 = FakeIosUsbArtifacts();
        final artifact3 = FakeIosUsbArtifacts();
        artifact1.environment = <String, String>{
          'DYLD_LIBRARY_PATH': '/path/to/alpha:/path/to/beta',
        };
        artifact2.environment = <String, String>{
          'DYLD_LIBRARY_PATH': '/path/to/gamma:/path/to/delta:/path/to/epsilon',
        };
        artifact3.environment = <String, String>{'DYLD_LIBRARY_PATH': ''};
        final cache = Cache.test(
          artifacts: <CachedArtifact>[artifact1, artifact2, artifact3],
          processManager: FakeProcessManager.any(),
        );

        expect(cache.dyLdLibEntry.key, 'DYLD_LIBRARY_PATH');
        expect(
          cache.dyLdLibEntry.value,
          '/path/to/alpha:/path/to/beta:/path/to/gamma:/path/to/delta:/path/to/epsilon',
        );
      },
    );

    test('failed storage.googleapis.com download shows China warning', () async {
      final InternetAddress address = (await InternetAddress.lookup('storage.googleapis.com'))
          .first;
      final artifact1 = FakeSecondaryCachedArtifact()..upToDate = false;
      final artifact2 = FakeSecondaryCachedArtifact()
        ..upToDate = false
        ..updateException = SocketException('Connection reset by peer', address: address);

      final logger = BufferLogger.test();
      final cache = Cache.test(
        artifacts: <CachedArtifact>[artifact1, artifact2],
        processManager: FakeProcessManager.any(),
        logger: logger,
      );
      await expectLater(
        () => cache.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal}),
        throwsException,
      );
      expect(artifact1.didUpdate, true);
      // Don't continue when retrieval fails.
      expect(artifact2.didUpdate, false);
      expect(logger.errorText, contains('https://flutter.dev/to/china-setup'));
    });

    test('Invalid URI for FLUTTER_STORAGE_BASE_URL throws ToolExit', () async {
      final cache = Cache.test(
        platform: FakePlatform(
          environment: <String, String>{'FLUTTER_STORAGE_BASE_URL': ' http://foo'},
        ),
        processManager: FakeProcessManager.any(),
      );

      expect(() => cache.storageBaseUrl, throwsToolExit());
    });

    test('overridden storage base url prints warning', () async {
      final logger = BufferLogger.test();
      const baseUrl = 'https://storage.com';
      final cache = Cache.test(
        platform: FakePlatform(environment: <String, String>{'FLUTTER_STORAGE_BASE_URL': baseUrl}),
        processManager: FakeProcessManager.any(),
        logger: logger,
      );

      expect(cache.storageBaseUrl, baseUrl);
      expect(logger.warningText, contains('Flutter assets will be downloaded from $baseUrl'));
      expect(logger.statusText, isEmpty);
    });

    test('a non-empty realm is included in the storage url', () async {
      final fileSystem = MemoryFileSystem.test();
      final Directory cacheDir = fileSystem.currentDirectory
          .childDirectory('bin')
          .childDirectory('cache');
      final File engineVersionFile = cacheDir.childFile('engine.stamp');
      engineVersionFile.createSync(recursive: true);
      engineVersionFile.writeAsStringSync('abcdef');

      final File engineRealmFile = cacheDir.childFile('engine.realm');
      engineRealmFile.createSync(recursive: true);
      engineRealmFile.writeAsStringSync('flutter_archives_v2');

      final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);

      expect(cache.storageBaseUrl, contains('flutter_archives_v2'));
    });
  });

  test('flattenNameSubdirs', () {
    expect(
      flattenNameSubdirs(Uri.parse('http://flutter.dev/foo/bar'), MemoryFileSystem.test()),
      'flutter.dev/foo/bar',
    );
    expect(
      flattenNameSubdirs(Uri.parse('http://api.flutter.dev/foo/bar'), MemoryFileSystem.test()),
      'api.flutter.dev/foo/bar',
    );
    expect(
      flattenNameSubdirs(Uri.parse('https://www.flutter.dev'), MemoryFileSystem.test()),
      'www.flutter.dev',
    );
  });

  test('ArtifactSet.displayName defaults to name', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifact = FakeSimpleArtifact(cache);

    expect(artifact.name, 'fake');
    expect(artifact.displayName, 'fake');
  });

  test('ArtifactSet.downloadCount defaults to 0', () {
    final artifact = _FakeArtifactSet();

    expect(artifact.downloadCount, 0);
  });

  test('CachedArtifact.downloadCount defaults to 1', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifact = FakeSimpleArtifact(cache);

    expect(artifact.downloadCount, 1);
  });

  test('Cache.updateAll calculates progress only for downloading artifacts', () async {
    final fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final artifactUpdater = _FakeProgressRecordingArtifactUpdater();
    final artifact1 = FakeSecondaryCachedArtifact()
      ..upToDate = false
      ..artifactName = 'downloading_1'
      ..downloads = 2;
    final artifact2 = _FakeArtifactSet(name: 'non_downloading')..upToDate = false;
    final artifact3 = FakeSecondaryCachedArtifact()
      ..upToDate = false
      ..artifactName = 'downloading_2';

    final cacheWithArtifacts = Cache.test(
      fileSystem: fileSystem,
      logger: logger,
      artifacts: <ArtifactSet>[artifact1, artifact2, artifact3],
      artifactUpdater: artifactUpdater,
      processManager: FakeProcessManager.any(),
    );

    await cacheWithArtifacts.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal});

    expect(artifact1.didUpdate, true);
    expect(artifact2.didUpdate, true);
    expect(artifact3.didUpdate, true);
    expect(logger.statusText, contains('[1/2] downloading_1'));
    expect(artifactUpdater.progressContexts, <ProgressContext>[
      (artifactIndex: 1, artifactTotal: 2, downloadTotal: 2, downloadIndex: 0),
      (artifactIndex: 2, artifactTotal: 2, downloadTotal: 1, downloadIndex: 0),
    ]);
  });

  test('Cache.updateAll succeeds when all artifacts are non-downloading', () async {
    final fileSystem = MemoryFileSystem.test();
    final artifactUpdater = _FakeProgressRecordingArtifactUpdater();
    final artifact1 = _FakeArtifactSet(name: 'non_downloading_1')..upToDate = false;
    final artifact2 = _FakeArtifactSet(name: 'non_downloading_2')..upToDate = false;

    final cacheWithArtifacts = Cache.test(
      fileSystem: fileSystem,
      artifacts: <ArtifactSet>[artifact1, artifact2],
      artifactUpdater: artifactUpdater,
      processManager: FakeProcessManager.any(),
    );

    await cacheWithArtifacts.updateAll(<DevelopmentArtifact>{DevelopmentArtifact.universal});

    expect(artifact1.didUpdate, true);
    expect(artifact2.didUpdate, true);
    expect(artifactUpdater.progressContexts, isEmpty);
  });

  test('EngineCachedArtifact.downloadCount returns sum of package and binary dirs', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final cache = FakeSecondaryCache()..artifactDirectory = artifactDir;

    final artifact = FakeCachedArtifact(
      cache: cache,
      binaryDirs: <List<String>>[
        <String>['dir1', 'url1'],
        <String>['dir2', 'url2'],
      ],
      packageDirs: <String>['pkg1', 'pkg2', 'pkg3'],
      requiredArtifacts: DevelopmentArtifact.universal,
    );

    expect(artifact.downloadCount, 5);
  });

  group('ArtifactUpdater progress formatting', () {
    late FileSystem fileSystem;
    late Directory tempStorage;
    late ArtifactUpdater artifactUpdater;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      tempStorage = fileSystem.systemTempDirectory.createTempSync('temp.');
      artifactUpdater = ArtifactUpdater(
        operatingSystemUtils: FakeOperatingSystemUtils(),
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
        tempStorage: tempStorage,
        httpClient: FakeHttpClient.any(),
        platform: FakePlatform(),
        allowedBaseUrls: <String>['https://storage.googleapis.com'],
      );
    });

    test('formats single download with artifact index', () {
      artifactUpdater.setProgressContext(artifactIndex: 2, artifactTotal: 5, downloadTotal: 1);

      expect(artifactUpdater.formatProgressMessage('Test Artifact'), '[2/5] Test Artifact');
    });

    test('formats multiple downloads with tree prefix', () {
      // First download gets ├─ prefix
      artifactUpdater.setProgressContext(artifactIndex: 1, artifactTotal: 3, downloadTotal: 4);
      expect(artifactUpdater.formatProgressMessage('first'), '  ├─ [1/4] first');

      // Middle downloads also get ├─ prefix
      artifactUpdater.setProgressContext(
        artifactIndex: 1,
        artifactTotal: 3,
        downloadTotal: 4,
        downloadIndex: 1,
      );
      expect(artifactUpdater.formatProgressMessage('second'), '  ├─ [2/4] second');

      artifactUpdater.setProgressContext(
        artifactIndex: 1,
        artifactTotal: 3,
        downloadTotal: 4,
        downloadIndex: 2,
      );
      expect(artifactUpdater.formatProgressMessage('third'), '  ├─ [3/4] third');

      // Last download gets └─ prefix
      artifactUpdater.setProgressContext(
        artifactIndex: 1,
        artifactTotal: 3,
        downloadTotal: 4,
        downloadIndex: 3,
      );
      expect(artifactUpdater.formatProgressMessage('fourth'), '  └─ [4/4] fourth');
    });

    test('resetProgressContext resets download index', () {
      artifactUpdater.setProgressContext(artifactIndex: 2, artifactTotal: 5, downloadTotal: 1);
      expect(artifactUpdater.formatProgressMessage('first'), '[2/5] first');

      artifactUpdater.resetProgressContext();
      artifactUpdater.setProgressContext(artifactIndex: 1, artifactTotal: 3, downloadTotal: 1);

      // After reset, index should start fresh
      expect(artifactUpdater.formatProgressMessage('new'), '[1/3] new');
    });
  });

  group('DownloadProgress', () {
    test('fraction and percent with known total', () {
      final progress = DownloadProgress()..totalBytes = 1000;
      progress.addBytesReceived(250);

      expect(progress.fractionReceived, 0.25);
      expect(progress.percentReceived, 25);
    });

    test('fraction and percent with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(500);

      expect(progress.fractionReceived, 0.0);
      expect(progress.percentReceived, 0);
      expect(progress.hasKnownSize, false);
    });

    test('fraction clamps to 1.0 when bytesReceived exceeds total', () {
      final progress = DownloadProgress()..totalBytes = 100;
      progress.addBytesReceived(150);

      expect(progress.fractionReceived, 1.0);
      expect(progress.percentReceived, 100);
    });

    test('speed calculation', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);
      const elapsed = Duration(seconds: 2);

      expect(progress.speedBytesPerSecond(elapsed), 2500000.0);
    });

    test('speed is zero when elapsed is zero', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      expect(progress.speedBytesPerSecond(Duration.zero), 0.0);
    });

    test('timeRemaining with known total', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);
      const elapsed = Duration(seconds: 2);

      // 5MB received in 2s = 2.5MB/s, 5MB timeRemaining = 2s timeRemaining
      final Duration? rem = progress.timeRemaining(elapsed);
      expect(rem, isNotNull);
      expect(rem!.inSeconds, 2);
    });

    test('timeRemaining is null with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      expect(progress.timeRemaining(const Duration(seconds: 2)), isNull);
    });

    test('timeRemaining is null when speed is zero', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      expect(progress.timeRemaining(Duration.zero), isNull);
    });

    test('renderProgressBar at 50%', () {
      final progress = DownloadProgress()..totalBytes = 100;
      progress.addBytesReceived(50);

      final String bar = progress.renderProgressBar(20);
      expect(bar.length, 20);
      expect(bar, '${'█' * 10}${' ' * 10}');
    });

    test('renderProgressBar uses sub-character partial block', () {
      // 46% of 20 cells: totalEighths = round(0.46 * 20 * 8) = 74
      // fullBlocks=9, remainder=2 → partial='▎', emptyBlocks=10
      final progress = DownloadProgress()..totalBytes = 100;
      progress.addBytesReceived(46);

      final String bar = progress.renderProgressBar(20);
      expect(bar.length, 20);
      expect(bar, '${'█' * 9}▎${' ' * 10}');
    });

    test('renderProgressBar returns empty with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(50);

      expect(progress.renderProgressBar(20), '');
    });

    test('renderProgressBar returns empty with zero width', () {
      final progress = DownloadProgress()..totalBytes = 100;
      progress.addBytesReceived(50);

      expect(progress.renderProgressBar(0), '');
    });

    test('formatBytes with known total', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      expect(progress.formatBytes(), matches(r'^\d+\.\d+MB/\d+\.\d+MB$'));
    });

    test('formatBytes with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      expect(progress.formatBytes(), matches(r'^\d+\.\d+MB$'));
    });

    test('formatSpeed', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(2000000);

      expect(progress.formatSpeed(const Duration(seconds: 1)), matches(r'^\d+\.\d+MB/s$'));
    });

    test('formatRemaining with known total and speed', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      final String eta = progress.formatRemaining(const Duration(seconds: 2));
      expect(eta, startsWith('ETA '));
      expect(eta, contains('s'));
    });

    test('formatRemaining is empty with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      expect(progress.formatRemaining(const Duration(seconds: 2)), '');
    });

    test('formatProgressLine includes progress bar with known total', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 80,
      );

      expect(line, contains('50%'));
      expect(line, matches(r'\d+\.\d+MB/\d+\.\d+MB'));
      expect(line, contains('/s'));
      expect(line, contains('█'));
      expect(line, contains('▏'));
      expect(line, contains('▕'));
    });

    test('formatProgressLine has fixed bar width and right-aligns info', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 80,
      );

      // Bar is fixed at 28 inner chars + 2 brackets = 30 visual chars.
      // Line total must equal terminalWidth.
      expect(line.length, 80);
      // Info is right-aligned: the line must end with the info, no trailing spaces.
      expect(line, endsWith('ETA 2.0s'));
    });

    test('formatProgressLine omits bar with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 80,
      );

      expect(line, isNot(contains('█')));
      expect(line, matches(r'\d+\.\d+MB'));
      expect(line, contains('/s'));
    });

    test('formatProgressLine omits bar when terminal too narrow', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 30,
      );

      expect(line, isNot(contains('█')));
      expect(line, contains('50%'));
    });

    test('formatProgressLine never exceeds terminalWidth', () {
      final progress = DownloadProgress()..totalBytes = 10000000;
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 30,
      );

      expect(line.length, lessThanOrEqualTo(30));
    });

    test('formatProgressLine does not have trailing whitespace with unknown total', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(5000000);

      final String line = progress.formatProgressLine(
        elapsed: const Duration(seconds: 2),
        terminalWidth: 80,
      );

      expect(line, isNot(endsWith(' ')));
    });

    test('formatCompletionSummary', () {
      final progress = DownloadProgress();
      progress.addBytesReceived(21100000);

      expect(
        progress.formatCompletionSummary(const Duration(seconds: 5)),
        matches(r'^\(\d+\.\d+MB in \d+\.\d+s\)$'),
      );
    });
  });

  group('ArtifactUpdater download progress display', () {
    late FileSystem fileSystem;
    late Directory tempStorage;
    late FakeStdio stdio;
    late BufferLogger logger;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      tempStorage = fileSystem.systemTempDirectory.createTempSync('temp.');
      stdio = FakeStdio();
      logger = BufferLogger.test(terminal: Terminal.test(supportsColor: true));
    });

    test('shows ANSI progress when stdio is provided and color is supported', () async {
      final body = List<int>.filled(1000, 0);
      final updater = ArtifactUpdater(
        operatingSystemUtils: FakeOperatingSystemUtils(),
        logger: logger,
        fileSystem: fileSystem,
        tempStorage: tempStorage,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(
            Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
            response: FakeResponse(body: body),
          ),
        ]),
        platform: FakePlatform(),
        allowedBaseUrls: <String>['https://storage.googleapis.com'],
        stdio: stdio,
      );

      updater.setProgressContext(artifactIndex: 1, artifactTotal: 1, downloadTotal: 1);

      await updater.downloadZipArchive(
        'Test Artifact',
        Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
        fileSystem.directory('output')..createSync(),
      );

      final String allOutput = stdio.writtenToStdout.join();

      // Should have written the status message followed by newline
      expect(allOutput, contains('[1/1] Test Artifact'));

      // Should contain completion summary with size and time
      expect(allOutput, contains('MB in'));
      expect(allOutput, contains('s)'));

      // Should contain ANSI clear codes for cleanup
      expect(allOutput, contains('\x1B[K')); // clear to end of line
      expect(allOutput, contains('\x1B[1A')); // cursor up

      // Completion line should be right-aligned to terminal width (80).
      final String completionLine = stdio.writtenToStdout.last.replaceAll('\n', '');
      expect(completionLine.length, 80);
    });

    test('falls back to logger progress when stdio is not provided', () async {
      final updater = ArtifactUpdater(
        operatingSystemUtils: FakeOperatingSystemUtils(),
        logger: logger,
        fileSystem: fileSystem,
        tempStorage: tempStorage,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(
            Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
            response: const FakeResponse(body: <int>[0, 0, 0]),
          ),
        ]),
        platform: FakePlatform(),
        allowedBaseUrls: <String>['https://storage.googleapis.com'],
      );

      updater.setProgressContext(artifactIndex: 1, artifactTotal: 1, downloadTotal: 1);

      await updater.downloadZipArchive(
        'Test Artifact',
        Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
        fileSystem.directory('output')..createSync(),
      );

      // Without stdio, nothing should be written to stdout directly
      expect(stdio.writtenToStdout, isEmpty);
    });

    test('falls back to logger progress when color is not supported', () async {
      final noColorLogger = BufferLogger.test();

      final updater = ArtifactUpdater(
        operatingSystemUtils: FakeOperatingSystemUtils(),
        logger: noColorLogger,
        fileSystem: fileSystem,
        tempStorage: tempStorage,
        httpClient: FakeHttpClient.list(<FakeRequest>[
          FakeRequest(
            Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
            response: const FakeResponse(body: <int>[0, 0, 0]),
          ),
        ]),
        platform: FakePlatform(),
        allowedBaseUrls: <String>['https://storage.googleapis.com'],
        stdio: stdio,
      );

      updater.setProgressContext(artifactIndex: 1, artifactTotal: 1, downloadTotal: 1);

      await updater.downloadZipArchive(
        'Test Artifact',
        Uri.parse('https://storage.googleapis.com/test-artifact.zip'),
        fileSystem.directory('output')..createSync(),
      );

      // With stdio but no color support, should not write progress to stdout
      expect(stdio.writtenToStdout, isEmpty);
    });
  });

  test('EngineCachedArtifact makes binary dirs readable and executable by all', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final Directory downloadDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_download.',
    );
    final cache = FakeSecondaryCache()
      ..artifactDirectory = artifactDir
      ..downloadDir = downloadDir;
    artifactDir.childDirectory('bin_dir').createSync();
    artifactDir.childFile('unused_url_path').createSync();

    final artifact = FakeCachedArtifact(
      cache: cache,
      binaryDirs: <List<String>>[
        <String>['bin_dir', 'unused_url_path'],
      ],
      requiredArtifacts: DevelopmentArtifact.universal,
    );
    await artifact.updateInner(FakeArtifactUpdater(), fileSystem, operatingSystemUtils);
    final Directory dir = fileSystem.systemTempDirectory
        .listSync(recursive: true)
        .whereType<Directory>()
        .singleWhereOrNull((Directory directory) => directory.basename == 'bin_dir')!;

    expect(dir, isNotNull);
    expect(dir.path, artifactDir.childDirectory('bin_dir').path);
    expect(operatingSystemUtils.chmods, <List<String>>[
      <String>['/.tmp_rand0/flutter_cache_test_artifact.rand0/bin_dir', 'a+r,a+x'],
    ]);
  });

  test('EngineCachedArtifact downloads package zip from expected URL', () async {
    final operatingSystemUtils = FakeOperatingSystemUtils();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final Directory downloadDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_download.',
    );
    final cache = FakeSecondaryCache()
      ..artifactDirectory = artifactDir
      ..downloadDir = downloadDir;
    artifactDir.childDirectory('pkg').createSync();

    final artifact = FakeCachedArtifact(
      cache: cache,
      binaryDirs: <List<String>>[],
      packageDirs: <String>['package_dir'],
      requiredArtifacts: DevelopmentArtifact.universal,
    );

    Uri? packageUrl;
    final ArtifactUpdater artifactUpdater = FakeArtifactUpdater()
      ..onDownloadZipArchive = (String message, Uri url, Directory location) {
        location.childDirectory('package_dir').createSync();
        packageUrl = url;
      };

    await artifact.updateInner(artifactUpdater, fileSystem, operatingSystemUtils);
    expect(packageUrl, isNotNull);
    expect(
      packageUrl.toString(),
      'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/package_dir.zip',
    );

    final Directory dir = fileSystem.systemTempDirectory
        .listSync(recursive: true)
        .whereType<Directory>()
        .singleWhereOrNull((Directory directory) => directory.basename == 'pkg')!;
    expect(dir.path, artifactDir.childDirectory('pkg').path);
    expect(dir.childDirectory('package_dir').existsSync(), isTrue);
  });

  test('Try to remove without a parent', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory parent = fileSystem.directory('dir');
    parent.createSync();
    final Directory child = parent.childDirectory('child');
    child.createSync();
    final Directory tempStorage = parent.childDirectory('temp');
    tempStorage.createSync();
    final fakeArtifact = FakeArtifactUpdaterDownload(
      operatingSystemUtils: FakeOperatingSystemUtils(),
      logger: BufferLogger.test(),
      fileSystem: fileSystem,
      tempStorage: tempStorage,
      httpClient: HttpClient(),
      platform: FakePlatform(),
      allowedBaseUrls: <String>[],
    );
    final File file = child.childFile('file');
    file.createSync();
    fakeArtifact.addFiles(<File>[file]);
    child.deleteSync(recursive: true);
    fakeArtifact.removeDownloadedFiles();
  });

  test('IosUsbArtifacts verifies executables for libimobiledevice in isUpToDateInner', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
    final iosUsbArtifacts = IosUsbArtifacts(
      'libimobiledevice',
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
    );
    iosUsbArtifacts.location.createSync(recursive: true);
    final File ideviceSyslogFile = iosUsbArtifacts.location.childFile('idevicesyslog')
      ..createSync();

    expect(iosUsbArtifacts.isUpToDateInner(fileSystem), true);

    ideviceSyslogFile.deleteSync();

    expect(iosUsbArtifacts.isUpToDateInner(fileSystem), false);
  });

  test('IosUsbArtifacts verifies iproxy for libusbmuxd in isUpToDateInner', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
    final iosUsbArtifacts = IosUsbArtifacts(
      'libusbmuxd',
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
    );
    iosUsbArtifacts.location.createSync(recursive: true);
    final File iproxy = iosUsbArtifacts.location.childFile('iproxy')..createSync();

    expect(iosUsbArtifacts.isUpToDateInner(fileSystem), true);

    iproxy.deleteSync();

    expect(iosUsbArtifacts.isUpToDateInner(fileSystem), false);
  });

  test('IosUsbArtifacts does not verify executables for openssl in isUpToDateInner', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());
    final iosUsbArtifacts = IosUsbArtifacts(
      'openssl',
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
    );
    iosUsbArtifacts.location.createSync(recursive: true);

    expect(iosUsbArtifacts.isUpToDateInner(fileSystem), true);
  });

  test('IosUsbArtifacts uses unsigned when specified', () async {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    cache.useUnsignedMacBinaries = true;

    final iosUsbArtifacts = IosUsbArtifacts(
      'name',
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
    );
    expect(iosUsbArtifacts.archiveUri.toString(), contains('/unsigned/'));
  });

  test('IosUsbArtifacts does not use unsigned when not specified', () async {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final iosUsbArtifacts = IosUsbArtifacts(
      'name',
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
    );

    expect(iosUsbArtifacts.archiveUri.toString(), isNot(contains('/unsigned/')));
  });

  test('FlutterRunnerDebugSymbols downloads Flutter runner debug symbols', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Cache cache = FakeSecondaryCache()
      ..artifactDirectory = fileSystem.currentDirectory
      ..version = '123456';

    final packageResolver = FakeVersionedPackageResolver();
    final flutterRunnerDebugSymbols = FlutterRunnerDebugSymbols(
      cache,
      packageResolver: packageResolver,
      platform: FakePlatform(),
    );

    await flutterRunnerDebugSymbols.updateInner(
      FakeArtifactUpdater(),
      fileSystem,
      FakeOperatingSystemUtils(),
    );

    expect(packageResolver.resolved, <List<String>>[
      <String>['fuchsia-debug-symbols-x64', '123456'],
      <String>['fuchsia-debug-symbols-arm64', '123456'],
    ]);
  });

  test('FontSubset in universal artifacts', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifacts = FontSubsetArtifacts(cache, platform: FakePlatform());

    expect(artifacts.developmentArtifact, DevelopmentArtifact.universal);
  });

  test('FontSubset artifacts on x64 linux', () {
    fakeProcessManager.addCommand(unameCommandForX64);

    final Cache cache = createCache(FakePlatform(), currentAbi: Abi.linuxX64);
    final artifacts = FontSubsetArtifacts(cache, platform: FakePlatform());
    cache.includeAllPlatforms = false;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['linux-x64', 'linux-x64/font-subset.zip'],
    ]);
  });

  test('FontSubset artifacts on arm64 linux', () {
    fakeProcessManager.addCommand(unameCommandForArm64);

    final Cache cache = createCache(FakePlatform(), currentAbi: Abi.linuxArm64);
    final artifacts = FontSubsetArtifacts(cache, platform: FakePlatform());
    cache.includeAllPlatforms = false;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['linux-arm64', 'linux-arm64/font-subset.zip'],
    ]);
  });

  test('FontSubset artifacts on windows', () {
    final Cache cache = createCache(
      FakePlatform(operatingSystem: 'windows'),
      currentAbi: Abi.windowsX64,
    );
    final artifacts = FontSubsetArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'windows'),
    );
    cache.includeAllPlatforms = false;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['windows-x64', 'windows-x64/font-subset.zip'],
    ]);
  });

  test('FontSubset artifacts on macos', () {
    fakeProcessManager.addCommands(<FakeCommand>[kWhichSysctlCommand, kx64CheckCommand]);

    final Cache cache = createCache(
      FakePlatform(operatingSystem: 'macos'),
      currentAbi: Abi.macosX64,
    );
    final artifacts = FontSubsetArtifacts(cache, platform: FakePlatform(operatingSystem: 'macos'));
    cache.includeAllPlatforms = false;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['darwin-x64', 'darwin-x64/font-subset.zip'],
    ]);
  });

  test('FontSubset artifacts on fuchsia', () {
    fakeProcessManager.addCommand(unameCommandForX64);

    final Cache cache = createCache(FakePlatform(operatingSystem: 'fuchsia'));
    final artifacts = FontSubsetArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'fuchsia'),
    );
    cache.includeAllPlatforms = false;

    expect(
      artifacts.getBinaryDirs,
      throwsToolExit(message: 'Unsupported operating system: fuchsia'),
    );
  });

  test('FontSubset artifacts for all platforms on x64 hosts', () {
    fakeProcessManager.addCommand(unameCommandForX64);

    final Cache cache = createCache(
      FakePlatform(operatingSystem: 'fuchsia'),
      currentAbi: Abi.linuxX64,
    );
    final artifacts = FontSubsetArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'fuchsia'),
    );
    cache.includeAllPlatforms = true;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['darwin-x64', 'darwin-x64/font-subset.zip'],
      <String>['linux-x64', 'linux-x64/font-subset.zip'],
      <String>['windows-x64', 'windows-x64/font-subset.zip'],
    ]);
  });

  test('FontSubset artifacts for all platforms on arm64 hosts', () {
    fakeProcessManager.addCommand(unameCommandForArm64);

    final Cache cache = createCache(
      FakePlatform(operatingSystem: 'fuchsia'),
      currentAbi: Abi.linuxArm64,
    );
    final artifacts = FontSubsetArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'fuchsia'),
    );
    cache.includeAllPlatforms = true;

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['darwin-x64', 'darwin-arm64/font-subset.zip'],
      <String>['linux-arm64', 'linux-arm64/font-subset.zip'],
      <String>['windows-arm64', 'windows-arm64/font-subset.zip'],
    ]);
  });

  test('iOS engine artifacts record the checksum of artifacts.zip', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final cache = FakeSecondaryCache()..artifactDirectory = artifactDir;
    artifactDir.childFile('LICENSE').createSync();
    final File archive = fileSystem.file('downloaded.zip')..createSync();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      for (final String mode in <String>['debug', 'profile', 'release'])
        FakeCommand(
          command: <String>['xcrun', 'swift', 'package', 'compute-checksum', archive.path],
          stdout: '${mode}_checksum\n',
        ),
    ]);
    final artifacts = IOSEngineArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
      processManager: processManager,
      logger: BufferLogger.test(),
    );
    final artifactUpdater = FakeArtifactUpdater(downloadedArchive: archive)
      ..onDownloadZipArchive = (String message, Uri url, Directory location) {
        location.createSync(recursive: true);
      };

    await artifacts.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(processManager, hasNoRemainingExpectations);
    expect(
      artifactDir.childFile('ios/artifacts.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url':
            'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/ios/artifacts.zip',
        'checksum': 'debug_checksum',
      }),
    );
    expect(
      artifactDir.childFile('ios-profile/artifacts.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url': 'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/ios-profile/artifacts.zip',
        'checksum': 'profile_checksum',
      }),
    );
    expect(
      artifactDir.childFile('ios-release/artifacts.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url': 'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/ios-release/artifacts.zip',
        'checksum': 'release_checksum',
      }),
    );
  });

  test('iOS engine artifacts do not record checksums on non-macOS hosts', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final cache = FakeSecondaryCache()
      ..artifactDirectory = artifactDir
      ..includeAllPlatforms = true;
    artifactDir.childFile('LICENSE').createSync();
    final processManager = FakeProcessManager.empty();
    final artifacts = IOSEngineArtifacts(
      cache,
      platform: FakePlatform(),
      processManager: processManager,
      logger: BufferLogger.test(),
    );
    final artifactUpdater =
        FakeArtifactUpdater(downloadedArchive: fileSystem.file('downloaded.zip'))
          ..onDownloadZipArchive = (String message, Uri url, Directory location) {
            location.createSync(recursive: true);
          };

    await artifacts.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());
    expect(artifactUpdater.extractedUrls, hasLength(3));

    expect(processManager, hasNoRemainingExpectations);
    expect(artifactDir.childFile('ios/artifacts.zip.checksum.json'), isNot(exists));
  });

  test('iOS engine artifacts remove a stale checksum if it cannot be computed', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final cache = FakeSecondaryCache()..artifactDirectory = artifactDir;
    artifactDir.childFile('LICENSE').createSync();
    const artifactDirs = <String>['ios', 'ios-profile', 'ios-release'];
    final staleChecksums = <File>[
      for (final String dir in artifactDirs)
        artifactDir.childFile('$dir/artifacts.zip.checksum.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('stale_checksum'),
    ];
    final File archive = fileSystem.file('downloaded.zip')..createSync();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      for (final String _ in artifactDirs)
        FakeCommand(
          command: <String>['xcrun', 'swift', 'package', 'compute-checksum', archive.path],
          exitCode: 1,
          stderr: 'xcrun: error',
        ),
    ]);
    final logger = BufferLogger.test();
    final artifacts = IOSEngineArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
      processManager: processManager,
      logger: logger,
    );
    final artifactUpdater = FakeArtifactUpdater(downloadedArchive: archive)
      ..onDownloadZipArchive = (String message, Uri url, Directory location) {
        location.createSync(recursive: true);
      };

    await artifacts.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(processManager, hasNoRemainingExpectations);
    for (final staleChecksum in staleChecksums) {
      expect(staleChecksum, isNot(exists));
    }
    expect(logger.traceText, contains('xcrun: error'));
  });

  test('macOS engine artifacts only record the checksum of framework.zip', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Directory artifactDir = fileSystem.systemTempDirectory.createTempSync(
      'flutter_cache_test_artifact.',
    );
    final cache = FakeSecondaryCache()..artifactDirectory = artifactDir;
    final File archive = fileSystem.file('downloaded.zip')..createSync();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      for (final String mode in <String>['debug', 'profile', 'release'])
        FakeCommand(
          command: <String>['xcrun', 'swift', 'package', 'compute-checksum', archive.path],
          stdout: '${mode}_checksum\n',
        ),
    ]);
    final artifacts = MacOSEngineArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'macos'),
      processManager: processManager,
      logger: BufferLogger.test(),
    );
    final artifactUpdater = FakeArtifactUpdater(downloadedArchive: archive)
      ..onDownloadZipArchive = (String message, Uri url, Directory location) {
        location.createSync(recursive: true);
      };

    await artifacts.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(processManager, hasNoRemainingExpectations);
    expect(
      artifactDir.childFile('darwin-x64/framework.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url': 'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/darwin-x64/framework.zip',
        'checksum': 'debug_checksum',
      }),
    );
    expect(
      artifactDir.childFile('darwin-x64-profile/framework.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url': 'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/darwin-x64-profile/framework.zip',
        'checksum': 'profile_checksum',
      }),
    );
    expect(
      artifactDir.childFile('darwin-x64-release/framework.zip.checksum.json').readAsStringSync(),
      json.encode(<String, String>{
        'url': 'https://storage.googleapis.com/flutter_infra_release/flutter/abc123/darwin-x64-release/framework.zip',
        'checksum': 'release_checksum',
      }),
    );
    expect(artifactDir.childFile('darwin-x64/gen_snapshot.zip.checksum.json'), isNot(exists));
    expect(artifactDir.childFile('darwin-x64-release/artifacts.zip.checksum.json'), isNot(exists));
  });

  test('macOS desktop artifacts include all gen_snapshot binaries', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifacts = MacOSEngineArtifacts(
      cache,
      platform: FakePlatform(),
      processManager: FakeProcessManager.empty(),
      logger: BufferLogger.test(),
    );
    cache.includeAllPlatforms = false;
    cache.platformOverrideArtifacts = <String>{'macos'};

    expect(
      artifacts.getBinaryDirs(),
      containsAll(<List<String>>[
        <String>['darwin-x64', 'darwin-x64/gen_snapshot.zip'],
        <String>['darwin-x64-profile', 'darwin-x64-profile/gen_snapshot.zip'],
        <String>['darwin-x64-release', 'darwin-x64-release/gen_snapshot.zip'],
      ]),
    );
  });

  test('macOS desktop artifacts ignore filtering when requested', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifacts = MacOSEngineArtifacts(
      cache,
      platform: FakePlatform(),
      processManager: FakeProcessManager.empty(),
      logger: BufferLogger.test(),
    );
    cache.includeAllPlatforms = false;
    cache.platformOverrideArtifacts = <String>{'macos'};

    expect(artifacts.getBinaryDirs(), isNotEmpty);
  });

  test('Windows desktop artifacts ignore filtering when requested', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifacts = WindowsEngineArtifacts(cache, platform: FakePlatform());
    cache.includeAllPlatforms = false;
    cache.platformOverrideArtifacts = <String>{'windows'};

    expect(artifacts.getBinaryDirs(), isNotEmpty);
  });

  test('Windows desktop artifacts include profile and release artifacts', () {
    final cache = Cache.test(processManager: FakeProcessManager.any());
    final artifacts = WindowsEngineArtifacts(
      cache,
      platform: FakePlatform(operatingSystem: 'windows'),
    );

    expect(
      artifacts.getBinaryDirs(),
      containsAll(<Matcher>[contains(contains('profile')), contains(contains('release'))]),
    );
  });

  test('Linux desktop artifacts ignore filtering when requested', () {
    fakeProcessManager.addCommand(unameCommandForX64);

    final Cache cache = createCache(FakePlatform());
    final artifacts = LinuxEngineArtifacts(cache, platform: FakePlatform(operatingSystem: 'macos'));
    cache.includeAllPlatforms = false;
    cache.platformOverrideArtifacts = <String>{'linux'};

    expect(artifacts.getBinaryDirs(), isNotEmpty);
  });

  test('Linux desktop artifacts for x64 include profile and release artifacts', () {
    fakeProcessManager.addCommand(unameCommandForX64);

    final Cache cache = createCache(FakePlatform(), currentAbi: Abi.linuxX64);
    final artifacts = LinuxEngineArtifacts(cache, platform: FakePlatform());

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['linux-x64', 'linux-x64-debug/linux-x64-flutter-gtk.zip'],
      <String>['linux-x64-profile', 'linux-x64-profile/linux-x64-flutter-gtk.zip'],
      <String>['linux-x64-release', 'linux-x64-release/linux-x64-flutter-gtk.zip'],
    ]);
  });

  test('Linux desktop artifacts for arm64 include profile and release artifacts', () {
    fakeProcessManager.addCommand(unameCommandForArm64);

    final Cache cache = createCache(FakePlatform(), currentAbi: Abi.linuxArm64);
    final artifacts = LinuxEngineArtifacts(cache, platform: FakePlatform());

    expect(artifacts.getBinaryDirs(), <List<String>>[
      <String>['linux-arm64', 'linux-arm64-debug/linux-arm64-flutter-gtk.zip'],
      <String>['linux-arm64-profile', 'linux-arm64-profile/linux-arm64-flutter-gtk.zip'],
      <String>['linux-arm64-release', 'linux-arm64-release/linux-arm64-flutter-gtk.zip'],
    ]);
  });

  test('Cache can delete stampfiles of artifacts', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifactSet = FakeIosUsbArtifacts();
    final logger = BufferLogger.test();

    artifactSet.stampName = 'STAMP';
    final cache = Cache(
      artifacts: <ArtifactSet>[artifactSet],
      isLocalEngineBuilder: () => false,
      logger: logger,
      fileSystem: fileSystem,
      platform: FakePlatform(),
      osUtils: FakeOperatingSystemUtils(),
      rootOverride: fileSystem.currentDirectory,
    );
    final File toolStampFile = fileSystem.file('bin/cache/flutter_tools.stamp');
    final File stampFile = cache.getStampFileFor(artifactSet.stampName);
    stampFile.createSync(recursive: true);
    toolStampFile.createSync(recursive: true);

    cache.clearStampFiles();

    expect(logger.errorText, isEmpty);
    expect(stampFile, isNot(exists));
    expect(toolStampFile, isNot(exists));
  });

  test('Cache does not attempt to delete already missing stamp files', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifactSet = FakeIosUsbArtifacts();
    final logger = BufferLogger.test();

    artifactSet.stampName = 'STAMP';
    final cache = Cache(
      artifacts: <ArtifactSet>[artifactSet],
      isLocalEngineBuilder: () => false,
      logger: logger,
      fileSystem: fileSystem,
      platform: FakePlatform(),
      osUtils: FakeOperatingSystemUtils(),
      rootOverride: fileSystem.currentDirectory,
    );
    final File toolStampFile = fileSystem.file('bin/cache/flutter_tools.stamp');
    final File stampFile = cache.getStampFileFor(artifactSet.stampName);
    toolStampFile.createSync(recursive: true);

    cache.clearStampFiles();

    expect(logger.errorText, isEmpty);
    expect(stampFile, isNot(exists));
    expect(toolStampFile, isNot(exists));
  });

  test('Cache catches file system exception from missing tool stamp file', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifactSet = FakeIosUsbArtifacts();
    final logger = BufferLogger.test();

    artifactSet.stampName = 'STAMP';
    final cache = Cache(
      artifacts: <ArtifactSet>[artifactSet],
      isLocalEngineBuilder: () => false,
      logger: logger,
      fileSystem: fileSystem,
      platform: FakePlatform(),
      osUtils: FakeOperatingSystemUtils(),
      rootOverride: fileSystem.currentDirectory,
    );

    cache.clearStampFiles();

    expect(logger.warningText, contains('Failed to delete some stamp files'));
  });

  test('FlutterWebSdk fetches web artifacts and deletes previous directory contents', () async {
    final fileSystem = MemoryFileSystem.test();
    final Directory internalDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('internal');
    final File canvasKitVersionFile = internalDir.childFile('canvaskit.version');
    canvasKitVersionFile.createSync(recursive: true);
    canvasKitVersionFile.writeAsStringSync('abcdefg');

    final Directory cacheDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('cache');
    final File engineVersionFile = cacheDir.childFile('engine.stamp');
    engineVersionFile.createSync(recursive: true);
    engineVersionFile.writeAsStringSync('hijklmnop');

    final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);
    final Directory webCacheDirectory = cache.getWebSdkDirectory();
    final artifactUpdater = FakeArtifactUpdater();
    final webSdk = FlutterWebSdk(cache);

    final messages = <String>[];
    final downloads = <String>[];
    final locations = <String>[];
    artifactUpdater.onDownloadZipArchive = (String message, Uri uri, Directory location) {
      messages.add(message);
      downloads.add(uri.toString());
      locations.add(location.path);
      location.createSync(recursive: true);
      location.childFile('foo').createSync();
    };
    webCacheDirectory.childFile('bar').createSync(recursive: true);

    await webSdk.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(messages, <String>['Web SDK']);

    expect(downloads, <String>[
      'https://storage.googleapis.com/flutter_infra_release/flutter/hijklmnop/flutter-web-sdk.zip',
    ]);

    expect(locations, <String>['/bin/cache/flutter_web_sdk']);

    expect(webCacheDirectory.childFile('foo'), exists);
    expect(webCacheDirectory.childFile('bar'), isNot(exists));
  });

  test('FlutterWebSdk CanvasKit URL can be overridden via FLUTTER_STORAGE_BASE_URL', () async {
    final fileSystem = MemoryFileSystem.test();
    final Directory internalDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('internal');
    final File canvasKitVersionFile = internalDir.childFile('canvaskit.version');
    canvasKitVersionFile.createSync(recursive: true);
    canvasKitVersionFile.writeAsStringSync('abcdefg');

    final Directory cacheDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('cache');
    final File engineVersionFile = cacheDir.childFile('engine.stamp');
    engineVersionFile.createSync(recursive: true);
    engineVersionFile.writeAsStringSync('hijklmnop');

    final cache = Cache.test(
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      platform: FakePlatform(
        environment: <String, String>{
          'FLUTTER_STORAGE_BASE_URL': 'https://flutter.storage.com/override',
        },
      ),
    );
    final Directory webCacheDirectory = cache.getWebSdkDirectory();
    final artifactUpdater = FakeArtifactUpdater();
    final webSdk = FlutterWebSdk(cache);

    final downloads = <String>[];
    final locations = <String>[];
    artifactUpdater.onDownloadZipArchive = (String message, Uri uri, Directory location) {
      downloads.add(uri.toString());
      locations.add(location.path);
      location.createSync(recursive: true);
      location.childFile('foo').createSync();
    };
    webCacheDirectory.childFile('bar').createSync(recursive: true);

    await webSdk.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(downloads, <String>[
      'https://flutter.storage.com/override/flutter_infra_release/flutter/hijklmnop/flutter-web-sdk.zip',
    ]);
  });

  test('FlutterWebSdk uses tryToDelete to handle directory edge cases', () async {
    final handler = FileExceptionHandler();
    final fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);
    final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);
    final Directory webCacheDirectory = cache.getWebSdkDirectory();
    final artifactUpdater = FakeArtifactUpdater();
    final webSdk = FlutterWebSdk(cache);

    final Directory cacheDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('cache');
    final File engineVersionFile = cacheDir.childFile('engine.stamp');
    engineVersionFile.createSync(recursive: true);
    engineVersionFile.writeAsStringSync('hijklmnop');

    artifactUpdater.onDownloadZipArchive = (String message, Uri uri, Directory location) {
      location.createSync(recursive: true);
      location.childFile('foo').createSync();
    };
    webCacheDirectory.childFile('bar').createSync(recursive: true);
    handler.addError(
      webCacheDirectory,
      FileSystemOp.delete,
      const FileSystemException('', '', OSError('', 2)),
    );

    await expectLater(
      () => webSdk.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils()),
      throwsToolExit(
        message: RegExp('Unable to delete file or directory at "/bin/cache/flutter_web_sdk"'),
      ),
    );
  });

  test('FlutterEngineStamp fetches engine_stamp.json', () async {
    final fileSystem = MemoryFileSystem.test();
    final Directory cacheDir = fileSystem.currentDirectory
        .childDirectory('bin')
        .childDirectory('cache');
    final File engineVersionFile = cacheDir.childFile('engine.stamp');
    engineVersionFile.createSync(recursive: true);
    engineVersionFile.writeAsStringSync('hijklmnop');

    final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);
    final artifactUpdater = FakeArtifactUpdater();
    final engineStamp = FlutterEngineStamp(cache, BufferLogger.test());

    final messages = <String>[];
    final downloads = <String>[];
    final locations = <String>[];
    artifactUpdater.onDownloadFile = (String message, Uri uri, Directory location) {
      messages.add(message);
      downloads.add(uri.toString());
      locations.add(location.path);
      location.createSync(recursive: true);
    };

    await engineStamp.updateInner(artifactUpdater, fileSystem, FakeOperatingSystemUtils());

    expect(messages, <String>['Engine Information']);

    expect(downloads, <String>[
      'https://storage.googleapis.com/flutter_infra_release/flutter/hijklmnop/engine_stamp.json',
    ]);
    expect(locations, <String>['/bin/cache']);
    // file copy is done by the real uploader; not the fake.
  });

  test('LegacyCanvasKitRemover removes old canvaskit artifacts if they exist', () async {
    final handler = FileExceptionHandler();
    final fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);
    final cache = Cache.test(processManager: FakeProcessManager.any(), fileSystem: fileSystem);
    final File canvasKitWasm = fileSystem.file(
      fileSystem.path.join(cache.getRoot().path, 'canvaskit', 'canvaskit.wasm'),
    );
    canvasKitWasm.createSync(recursive: true);
    canvasKitWasm.writeAsStringSync('hello world');

    final remover = LegacyCanvasKitRemover(cache);
    expect(await remover.isUpToDate(fileSystem), false);
    await remover.update(
      FakeArtifactUpdater(),
      BufferLogger.test(),
      fileSystem,
      FakeOperatingSystemUtils(),
    );
    expect(await remover.isUpToDate(fileSystem), true);

    expect(canvasKitWasm.existsSync(), isFalse);
  });

  test('Cache handles exception thrown if stamp file cannot be parsed', () {
    final exceptionHandler = FileExceptionHandler();
    final FileSystem fileSystem = MemoryFileSystem.test(opHandle: exceptionHandler.opHandle);
    final Logger logger = BufferLogger.test();
    final cache = FakeCache(
      fileSystem: fileSystem,
      logger: logger,
      platform: FakePlatform(),
      osUtils: FakeOperatingSystemUtils(),
    );
    final File file = fileSystem.file('stamp');
    cache.stampFile = file;

    expect(cache.getStampFor('foo'), null);

    file.createSync();
    exceptionHandler.addError(file, FileSystemOp.read, const FileSystemException());

    expect(cache.getStampFor('foo'), null);
  });

  test('Cache parses stamp file', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final Logger logger = BufferLogger.test();
    final cache = FakeCache(
      fileSystem: fileSystem,
      logger: logger,
      platform: FakePlatform(),
      osUtils: FakeOperatingSystemUtils(),
    );

    final File file = fileSystem.file('stamp')..writeAsStringSync('ABC ');
    cache.stampFile = file;

    expect(cache.getStampFor('foo'), 'ABC');
  });

  test('PubDependencies needs to be updated if the package config'
      ' file or the source directories are missing', () async {
    final logger = BufferLogger.test();
    final fileSystem = MemoryFileSystem.test();
    final pubDependencies = PubDependencies(
      flutterRoot: () => '',
      logger: logger,
      pub: () => FakePub(),
      projectFactory: FakeFlutterProjectFactory(),
    );

    expect(await pubDependencies.isUpToDate(fileSystem), false); // no package config

    fileSystem.file('packages/flutter_tools/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
{
  "configVersion": 2,
  "packages": [
    {
      "name": "example",
      "rootUri": "file:///.pub-cache/hosted/pub.dartlang.org/example-7.0.0",
      "packageUri": "lib/",
      "languageVersion": "2.7"
    }
  ],
  "generated": "2020-09-15T20:29:20.691147Z",
  "generator": "pub",
  "generatorVersion": "2.10.0-121.0.dev"
}
''');

    expect(await pubDependencies.isUpToDate(fileSystem), false); // dependencies are missing.

    fileSystem
        .file('.pub-cache/hosted/pub.dartlang.org/example-7.0.0/pubspec.yaml')
        .createSync(recursive: true);

    expect(await pubDependencies.isUpToDate(fileSystem), true);
  });

  test('PubDependencies updates via pub get', () async {
    final logger = BufferLogger.test();
    final fileSystem = MemoryFileSystem.test();
    final pub = FakePub();
    final pubDependencies = PubDependencies(
      flutterRoot: () => '',
      logger: logger,
      pub: () => pub,
      projectFactory: FakeFlutterProjectFactory(),
    );

    await pubDependencies.update(
      FakeArtifactUpdater(),
      logger,
      fileSystem,
      FakeOperatingSystemUtils(),
    );

    expect(pub.calledGet, 1);
    expect(
      pub.invocations.first,
      predicate<FakePubInvocation>(
        (FakePubInvocation invocation) => invocation.outputMode == PubOutputMode.failuresOnly,
        'Pub invoked with PubOutputMode.none',
      ),
    );
  });

  test('Check current DevTools version', () {
    final fileSystem = LocalFileSystem.test(signals: FakeSignals());
    addTearDown(fileSystem.dispose);
    final cache = Cache.test(
      rootOverride: fileSystem.directory(getFlutterRoot()),
      processManager: FakeProcessManager.any(),
    );
    final String currentDevToolsVersion = cache.devToolsVersion;
    final devToolsVersionFormat = RegExp(r'\d+\.\d+\.\d+(?:-\S+)?');
    expect(devToolsVersionFormat.allMatches(currentDevToolsVersion).length, 1);
  });

  // Check that the build number matches the format documented here:
  // https://dart.dev/get-dart#release-channels
  test('Check current Dart SDK build number', () {
    final cache = Cache.test(
      platform: const LocalPlatform(),
      processManager: FakeProcessManager.any(),
    );
    final String currentDartSdkVersion = cache.dartSdkBuild;
    final dartSdkVersionFormat = RegExp(r'\d+\.\d+\.\d+(?:-\S+)?');

    expect(dartSdkVersionFormat.allMatches(currentDartSdkVersion).length, 1);
  });

  // Regression test for https://github.com/flutter/flutter/issues/188450.
  group('Dart SDK cache integrity', () {
    late FileSystem fileSystem;
    late Cache cache;
    late File versionFile;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      cache = Cache.test(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        processManager: FakeProcessManager.empty(),
      );
      versionFile = (cache.getCacheDir(
        'dart-sdk/bin/resources/devtools',
        shouldCreate: false,
      )..createSync(recursive: true)).childFile('version.json');
    });

    test('returns devToolsVersion when version.json is valid', () {
      versionFile.writeAsStringSync('{"version": "2.3.4"}');

      expect(cache.devToolsVersion, '2.3.4');
    });

    test('throws ToolExit when version.json is missing', () {
      expect(
        () => cache.devToolsVersion,
        throwsToolExit(
          message:
              'Could not read the DevTools version from ${versionFile.path}.\n'
              'The Dart SDK cache appears to be incomplete or corrupted (often caused '
              'by antivirus software quarantining files).\n'
              'Please delete ${cache.getRoot().path} and re-run your command to re-download the Dart SDK. '
              'If this issue persists, add your Flutter SDK directory to your antivirus exclusions.',
        ),
      );
    });

    for (final content in const <String>[
      '{invalid json}',
      '[]',
      '{"not-version": "1.0.0"}',
      '{"version": 123}',
    ]) {
      test('throws ToolExit when version.json contains $content', () {
        versionFile.writeAsStringSync(content);

        expect(
          () => cache.devToolsVersion,
          throwsToolExit(message: 'Could not read the DevTools version from ${versionFile.path}.'),
        );
      });
    }
  });

  group('AndroidMavenArtifacts', () {
    MemoryFileSystem? memoryFileSystem;
    Cache? cache;
    FakeAndroidSdk? fakeAndroidSdk;

    setUp(() {
      memoryFileSystem = MemoryFileSystem.test();
      cache = Cache.test(
        fileSystem: memoryFileSystem,
        flutterRoot: '',
        processManager: FakeProcessManager.any(),
      );
      fakeAndroidSdk = FakeAndroidSdk();
    });

    test('AndroidMavenArtifacts has a specified development artifact', () async {
      final mavenArtifacts = AndroidMavenArtifacts(
        cache!,
        java: FakeJava(),
        platform: FakePlatform(),
        processUtils: ProcessUtils(
          logger: BufferLogger.test(),
          processManager: FakeProcessManager.empty(),
        ),
      );
      expect(mavenArtifacts.developmentArtifact, DevelopmentArtifact.androidMaven);
    });

    test(
      'AndroidMavenArtifacts can invoke Gradle resolve dependencies if Android SDK is present',
      () async {
        final processManager = FakeProcessManager.list(<FakeCommand>[
          const FakeCommand(
            command: <String>[
              '/bin/cache/flutter_gradle_wrapper.rand0/gradlew',
              '-b',
              'packages/flutter_tools/gradle/resolve_dependencies.gradle.kts',
              '--project-cache-dir',
              '/bin/cache/flutter_gradle_wrapper.rand0',
              'resolveDependencies',
            ],
          ),
        ]);
        final processUtils = ProcessUtils(
          logger: BufferLogger.test(),
          processManager: processManager,
        );
        final mavenArtifacts = AndroidMavenArtifacts(
          cache!,
          java: FakeJava(),
          platform: FakePlatform(),
          androidSdk: fakeAndroidSdk,
          processUtils: processUtils,
        );
        expect(await mavenArtifacts.isUpToDate(memoryFileSystem!), isFalse);

        final Directory gradleWrapperDir = cache!.getArtifactDirectory('gradle_wrapper')
          ..createSync(recursive: true);
        gradleWrapperDir.childFile('gradlew').writeAsStringSync('irrelevant');
        gradleWrapperDir.childFile('gradlew.bat').writeAsStringSync('irrelevant');

        await mavenArtifacts.update(
          FakeArtifactUpdater(),
          BufferLogger.test(),
          memoryFileSystem!,
          FakeOperatingSystemUtils(),
        );

        expect(await mavenArtifacts.isUpToDate(memoryFileSystem!), isFalse);
        expect(fakeAndroidSdk!.reinitialized, true);
      },
    );

    test('AndroidMavenArtifacts is a no-op if the Android SDK is absent', () async {
      final mavenArtifacts = AndroidMavenArtifacts(
        cache!,
        java: FakeJava(),
        platform: FakePlatform(),
        processUtils: ProcessUtils(
          logger: BufferLogger.test(),
          processManager: FakeProcessManager.empty(),
        ),
      );
      expect(await mavenArtifacts.isUpToDate(memoryFileSystem!), isFalse);

      await mavenArtifacts.update(
        FakeArtifactUpdater(),
        BufferLogger.test(),
        memoryFileSystem!,
        FakeOperatingSystemUtils(),
      );

      expect(await mavenArtifacts.isUpToDate(memoryFileSystem!), isFalse);
    });
  });

  test('read-only cache lookups and isUpToDateInner do not create cache directories', () {
    final fs = MemoryFileSystem.test();
    final platform = FakePlatform();
    final testCache = Cache.test(
      fileSystem: fs,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );

    testCache.getCacheArtifacts();
    testCache.getArtifactDirectory('engine');
    expect(FlutterSdk(testCache, platform: platform).isUpToDateInner(fs), isFalse);
    expect(GradleWrapper(testCache).isUpToDateInner(fs), isFalse);
    expect(fs.directory('/bin/cache/artifacts').existsSync(), isFalse);
    expect(fs.directory('/bin/cache/pkg').existsSync(), isFalse);
  });

  test('CachedArtifact.update creates bin/cache/artifacts with 755 permissions only for artifacts under it', () async {
    final fs = MemoryFileSystem.test();
    final processManager = FakeProcessManager.list(<FakeCommand>[
      const FakeCommand(command: <String>['chmod', '755', '/bin/cache/artifacts']),
    ]);
    final testCache = Cache.test(fileSystem: fs, processManager: processManager);
    await FakeSimpleArtifact(testCache)
        .update(FakeArtifactUpdater(), BufferLogger.test(), fs, FakeOperatingSystemUtils());
    expect(processManager.hasRemainingExpectations, isFalse);

    final webFs = MemoryFileSystem.test();
    webFs.file('/bin/cache/engine.stamp')
      ..createSync(recursive: true)
      ..writeAsStringSync('1234');
    final webProcessManager = FakeProcessManager.empty();
    final webCache = Cache.test(fileSystem: webFs, processManager: webProcessManager);
    await FlutterWebSdk(webCache)
        .update(FakeArtifactUpdater(), BufferLogger.test(), webFs, FakeOperatingSystemUtils());
    expect(webFs.directory('/bin/cache/artifacts').existsSync(), isFalse);
    expect(webProcessManager.hasRemainingExpectations, isFalse);
  });

  test('Cache.flutterRoot precedence prefers explicit flutterRoot, then rootOverride, then defaultFlutterRoot', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final osUtils = FakeOperatingSystemUtils();
    final platform = FakePlatform(
      environment: const <String, String>{'FLUTTER_ROOT': '/env/flutter'},
    );
    final Directory rootOverride = fileSystem.directory('/override/flutter');

    final explicitCache = Cache(
      fileSystem: fileSystem,
      flutterRoot: '/explicit/flutter',
      isLocalEngineBuilder: () => false,
      logger: logger,
      osUtils: osUtils,
      platform: platform,
      rootOverride: rootOverride,
    );
    expect(explicitCache.flutterRoot, '/explicit/flutter');

    final overrideCache = Cache(
      fileSystem: fileSystem,
      isLocalEngineBuilder: () => false,
      logger: logger,
      osUtils: osUtils,
      platform: platform,
      rootOverride: rootOverride,
    );
    expect(overrideCache.flutterRoot, '/override/flutter');

    final mutableEnv = <String, String>{'FLUTTER_ROOT': '/env/flutter'};
    final defaultCache = Cache(
      fileSystem: fileSystem,
      isLocalEngineBuilder: () => false,
      logger: logger,
      osUtils: osUtils,
      platform: FakePlatform(environment: mutableEnv),
    );
    expect(defaultCache.flutterRoot, '/env/flutter');
    // Subsequent accesses should return the memoized value.
    mutableEnv['FLUTTER_ROOT'] = '/mutated/flutter';
    expect(defaultCache.flutterRoot, '/env/flutter');
  });
}

class FakeCachedArtifact extends EngineCachedArtifact {
  FakeCachedArtifact({
    String stampName = 'STAMP',
    required Cache cache,
    required DevelopmentArtifact requiredArtifacts,
    this.binaryDirs = const <List<String>>[],
    this.licenseDirs = const <String>[],
    this.packageDirs = const <String>[],
  }) : super(stampName, cache, requiredArtifacts);

  final List<List<String>> binaryDirs;
  final List<String> licenseDirs;
  final List<String> packageDirs;

  @override
  List<List<String>> getBinaryDirs() => binaryDirs;

  @override
  List<String> getLicenseDirs() => licenseDirs;

  @override
  List<String> getPackageDirs() => packageDirs;
}

class FakeSimpleArtifact extends CachedArtifact {
  FakeSimpleArtifact(Cache cache) : super('fake', cache, DevelopmentArtifact.universal);

  @override
  Future<void> updateInner(
    ArtifactUpdater artifactUpdater,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils,
  ) async {}
}

class FakeSecondaryCachedArtifact extends Fake implements CachedArtifact {
  bool upToDate = false;
  bool didUpdate = false;
  Exception? updateException;
  String artifactName = 'fake';
  int downloads = 1;

  @override
  String get name => artifactName;

  @override
  Future<bool> isUpToDate(FileSystem fileSystem) async => upToDate;

  @override
  Future<void> update(
    ArtifactUpdater artifactUpdater,
    Logger logger,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils, {
    bool offline = false,
  }) async {
    if (updateException != null) {
      throw updateException!;
    }
    didUpdate = true;
  }

  @override
  DevelopmentArtifact developmentArtifact = DevelopmentArtifact.universal;

  @override
  String get displayName => artifactName;

  @override
  int get downloadCount => downloads;
}

class FakeIosUsbArtifacts extends Fake implements IosUsbArtifacts {
  @override
  Map<String, String> environment = <String, String>{};

  @override
  String stampName = 'ios-usb';
}

class FakeEngineCachedArtifact extends EngineCachedArtifact {
  FakeEngineCachedArtifact(Cache cache)
    : super('fake_engine', cache, DevelopmentArtifact.universal);

  bool didUpdate = false;
  bool upToDate = false;

  @override
  Future<bool> isUpToDate(FileSystem fileSystem) async => upToDate;

  @override
  Future<void> update(
    ArtifactUpdater artifactUpdater,
    Logger logger,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils, {
    bool offline = false,
  }) async {
    didUpdate = true;
  }

  @override
  List<List<String>> getBinaryDirs() => <List<String>>[];

  @override
  List<String> getLicenseDirs() => <String>[];

  @override
  List<String> getPackageDirs() => <String>[];
}

class FakeEngineStampArtifact extends Fake implements CachedArtifact {
  bool upToDate = false;
  bool didUpdate = false;

  @override
  String get name => 'engine_stamp';

  @override
  DevelopmentArtifact get developmentArtifact => DevelopmentArtifact.universal;

  @override
  Future<bool> isUpToDate(FileSystem fileSystem) async => upToDate;

  @override
  Future<void> update(
    ArtifactUpdater artifactUpdater,
    Logger logger,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils, {
    bool offline = false,
  }) async {
    didUpdate = true;
  }
}

class FakeSecondaryCache extends Fake implements Cache {
  Directory? downloadDir;
  late Directory artifactDirectory;
  String? version;
  late void Function(String artifactName, String version) onSetStamp;

  @override
  bool includeAllPlatforms = false;

  @override
  Set<String>? platformOverrideArtifacts;

  @override
  String get storageBaseUrl => 'https://storage.googleapis.com';

  @override
  String get engineRevision => version ?? 'abc123';

  @override
  Directory getDownloadDir() => artifactDirectory;

  @override
  Directory getArtifactDirectory(String name) => artifactDirectory;

  @override
  Directory getCacheDir(String name, {bool shouldCreate = true}) {
    return artifactDirectory.childDirectory(name);
  }

  @override
  File getLicenseFile() {
    return artifactDirectory.childFile('LICENSE');
  }

  @override
  String? getVersionFor(String artifactName) => version;

  @override
  void setStampFor(String artifactName, String version) {
    onSetStamp(artifactName, version);
  }
}

class FakeVersionedPackageResolver extends Fake implements VersionedPackageResolver {
  final resolved = <List<String>>[];

  @override
  String resolveUrl(String packageName, String version) {
    resolved.add(<String>[packageName, version]);
    return '';
  }
}

class FakePubInvocation {
  FakePubInvocation({required this.outputMode});

  final PubOutputMode outputMode;
}

class FakePub extends Fake implements Pub {
  final invocations = <FakePubInvocation>[];
  int get calledGet => invocations.length;

  @override
  Future<void> get({
    PubContext? context,
    required FlutterProject project,
    bool upgrade = false,
    bool offline = false,
    String? flutterRootOverride,
    bool checkUpToDate = false,
    bool shouldSkipThirdPartyGenerator = true,
    bool printProgress = true,
    bool enforceLockfile = false,
    PubOutputMode outputMode = PubOutputMode.all,
  }) async {
    invocations.add(FakePubInvocation(outputMode: outputMode));
  }
}

class FakeCache extends Cache {
  FakeCache({
    required super.logger,
    required super.fileSystem,
    required super.platform,
    required super.osUtils,
  }) : super(artifacts: <ArtifactSet>[], isLocalEngineBuilder: () => false);

  late File stampFile;

  @override
  File getStampFileFor(String artifactName) {
    return stampFile;
  }
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  bool reinitialized = false;

  @override
  void reinitialize() {
    reinitialized = true;
  }
}

class FakeArtifactUpdater extends Fake implements ArtifactUpdater {
  FakeArtifactUpdater({this.downloadedArchive});

  /// When non-null, passed to the `onExtracted` callback in [downloadZipArchive].
  final File? downloadedArchive;

  void Function(String, Uri, Directory)? onDownloadZipArchive;
  void Function(String, Uri, Directory)? onDownloadZipTarball;
  void Function(String, Uri, Directory)? onDownloadFile;

  /// The download URLs for which `onExtracted` was invoked in [downloadZipArchive].
  final extractedUrls = <Uri>[];

  @override
  Future<void> downloadZippedTarball(String artifactName, Uri url, Directory location) async {
    onDownloadZipTarball?.call(artifactName, url, location);
  }

  @override
  Future<void> downloadZipArchive(
    String artifactName,
    Uri url,
    Directory location, {
    ArchiveExtractedCallback? onExtracted,
  }) async {
    onDownloadZipArchive?.call(artifactName, url, location);
    if (onExtracted != null && downloadedArchive != null) {
      extractedUrls.add(url);
      await onExtracted(url: url, archive: downloadedArchive!, location: location);
    }
  }

  @override
  Future<void> downloadFile(String artifactName, Uri url, Directory location) async {
    onDownloadFile?.call(artifactName, url, location);
  }

  @override
  void removeDownloadedFiles() {}

  @override
  void setProgressContext({
    required int artifactIndex,
    required int artifactTotal,
    required int downloadTotal,
    int downloadIndex = 0,
  }) {}

  @override
  void resetProgressContext() {}
}

class FakeArtifactUpdaterDownload extends ArtifactUpdater {
  FakeArtifactUpdaterDownload({
    required super.operatingSystemUtils,
    required super.logger,
    required super.fileSystem,
    required super.tempStorage,
    required super.httpClient,
    required super.platform,
    required super.allowedBaseUrls,
  });

  void addFiles(List<File> files) {
    downloadedFiles.addAll(files);
  }
}

class _FakeArtifactSet extends ArtifactSet {
  _FakeArtifactSet({this.name = 'fake_set'}) : super(DevelopmentArtifact.universal);

  @override
  final String name;

  bool didUpdate = false;
  bool upToDate = false;

  @override
  Future<bool> isUpToDate(FileSystem fileSystem) async => upToDate;

  @override
  Future<void> update(
    ArtifactUpdater artifactUpdater,
    Logger logger,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils, {
    bool offline = false,
  }) async {
    didUpdate = true;
  }
}

typedef ProgressContext = ({
  int artifactIndex,
  int artifactTotal,
  int downloadTotal,
  int downloadIndex,
});

class _FakeProgressRecordingArtifactUpdater extends Fake implements ArtifactUpdater {
  final progressContexts = <ProgressContext>[];

  @override
  void setProgressContext({
    required int artifactIndex,
    required int artifactTotal,
    required int downloadTotal,
    int downloadIndex = 0,
  }) {
    progressContexts.add((
      artifactIndex: artifactIndex,
      artifactTotal: artifactTotal,
      downloadTotal: downloadTotal,
      downloadIndex: downloadIndex,
    ));
  }

  @override
  void resetProgressContext() {}
}
