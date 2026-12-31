// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension_linux_prototype/flutter_tools_extension_linux_prototype.dart';
import 'package:flutter_tools_extension_linux_prototype/src/artifact.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:stream_channel/isolate_channel.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

final class _FakeArtifactService extends ArtifactService {
  _FakeArtifactService(
    this.artifacts, {
    this.targetPlatformsObserver,
    this.buildModesObserver,
    this.engineVersionsObserver,
  });

  final List<ArtifactDependency> artifacts;
  final SendPort? targetPlatformsObserver;
  final SendPort? buildModesObserver;
  final SendPort? engineVersionsObserver;

  @override
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
    Set<BuildMode>? buildModes,
    String? engineGitRevision,
  }) async {
    targetPlatformsObserver?.send(targetPlatforms?.toList());
    buildModesObserver?.send(buildModes?.map((BuildMode m) => m.cliName).toList());
    engineVersionsObserver?.send(<String, String?>{
      'engineVersion': engineVersion,
      'engineGitRevision': engineGitRevision,
    });
    return <ArtifactDependency>[
      for (final ArtifactDependency artifact in artifacts)
        if (artifact.matchesPlatforms(
          currentHostPlatform: hostPlatform,
          targetPlatforms: targetPlatforms,
          buildModes: buildModes,
        ))
          artifact,
    ];
  }
}

final class _ThrowingArtifactService extends ArtifactService {
  _ThrowingArtifactService(this.errorMessage);

  final String errorMessage;

  @override
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
    Set<BuildMode>? buildModes,
    String? engineGitRevision,
  }) async {
    throw ToolExtensionException(errorMessage);
  }
}

ExtensionEntryPoint _createArtifactEntryPoint({
  List<ArtifactDependency> artifacts = const <ArtifactDependency>[],
  SendPort? buildModesObserver,
  SendPort? engineVersionsObserver,
  String extensionName = 'custom_ext',
  List<ToolExtensionService>? services,
  Set<String>? supportedPlatforms = const <String>{'linux'},
  SendPort? targetPlatformsObserver,
}) {
  return (SendPort sendPort) {
    ToolExtensionEntryPoint.run(
      sendPort,
      services ??
          <ToolExtensionService>[
            _FakeArtifactService(
              artifacts,
              buildModesObserver: buildModesObserver,
              engineVersionsObserver: engineVersionsObserver,
              targetPlatformsObserver: targetPlatformsObserver,
            ),
          ],
      extensionName: extensionName,
      supportedPlatforms: supportedPlatforms,
    );
  };
}

ArtifactDependency _remoteArtifact(
  String name,
  String sha256, {
  ArchiveFormat? archiveFormat,
  BuildMode? buildMode,
  Set<String> executables = const <String>{},
  HostPlatform? hostPlatform = HostPlatform.linux_x64,
  bool isExecutable = false,
  String? targetPlatform,
  String? url,
}) => ArtifactDependency.remote(
  archiveFormat: archiveFormat,
  buildMode: buildMode,
  executables: executables,
  hostPlatform: hostPlatform,
  isExecutable: isExecutable,
  name: name,
  sha256: sha256,
  targetPlatform: targetPlatform,
  url: Uri.parse(url ?? 'https://example.com/$name'),
);

void main() {
  group('ExtensionArtifactManager', () {
    late MemoryFileSystem fs;
    late BufferLogger logger;
    late FakeOperatingSystemUtils osUtils;

    setUp(() {
      fs = MemoryFileSystem.test();
      logger = BufferLogger.test();
      osUtils = FakeOperatingSystemUtils();
    });

    ({ExtensionArtifactManager artifactManager, ExtensionManager manager}) createHarness({
      List<ArtifactDependency>? artifacts,
      SendPort? buildModesObserver,
      Cache? cache,
      Directory? cacheDir,
      SendPort? engineVersionsObserver,
      List<ExtensionEntryPoint>? entryPoints,
      String extensionName = 'custom_ext',
      FeatureFlags? featureFlags,
      FileSystem? fileSystem,
      FlutterVersion? flutterVersion,
      HttpClient? httpClient,
      FeatureFlags? managerFeatureFlags,
      OperatingSystemUtils? os,
      Platform? platform,
      List<ToolExtensionService>? services,
      SendPort? targetPlatformsObserver,
    }) {
      final FeatureFlags resolvedFlags =
          featureFlags ?? TestFeatureFlags(isToolExtensionsEnabled: true);
      final List<ExtensionEntryPoint> resolvedEntryPoints =
          entryPoints ??
          <ExtensionEntryPoint>[
            _createArtifactEntryPoint(
              artifacts: artifacts ?? const <ArtifactDependency>[],
              buildModesObserver: buildModesObserver,
              engineVersionsObserver: engineVersionsObserver,
              extensionName: extensionName,
              services: services,
              targetPlatformsObserver: targetPlatformsObserver,
            ),
          ];
      final toolContext = FakeToolContext(
        cache: cache,
        flutterVersion: flutterVersion,
        fs: fileSystem ?? fs,
        logger: logger,
        os: os ?? osUtils,
        platform: platform ?? FakePlatform(),
      );
      final manager = ExtensionManager(
        entryPoints: resolvedEntryPoints,
        featureFlags: managerFeatureFlags ?? resolvedFlags,
        toolContext: toolContext,
      );
      addTearDown(manager.dispose);
      final artifactManager = ExtensionArtifactManager(
        cacheDir: cacheDir,
        extensionManager: manager,
        featureFlags: resolvedFlags,
        httpClientFactory: httpClient != null ? () => httpClient : null,
        toolContext: toolContext,
      );
      return (artifactManager: artifactManager, manager: manager);
    }

    test('resolves shared cache directory from cacheDir override, DART_DATA_HOME, HOME, and LOCALAPPDATA, and throws ToolExit when unset', () {
      final manager = ExtensionManager(
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(logger: logger),
      );
      expect(manager.hostPlatformName, 'linux');
      expect(
        ExtensionManager(
          featureFlags: TestFeatureFlags(),
          toolContext: FakeToolContext(
            logger: logger,
            os: FakeOperatingSystemUtils(hostPlatform: HostPlatform('freebsd', .x64)),
          ),
        ).hostPlatformName,
        'freebsd',
      );

      ExtensionArtifactManager managerForEnv({
        Directory? cacheDir,
        Map<String, String> environment = const <String, String>{},
        FileSystem? fileSystem,
        String operatingSystem = 'linux',
      }) {
        return ExtensionArtifactManager(
          cacheDir: cacheDir,
          extensionManager: manager,
          featureFlags: TestFeatureFlags(),
          toolContext: FakeToolContext(
            fs: fileSystem ?? fs,
            logger: logger,
            os: osUtils,
            platform: FakePlatform(operatingSystem: operatingSystem, environment: environment),
          ),
        );
      }

      expect(
        managerForEnv(
          cacheDir: fs.directory('/explicit/cache'),
          environment: const <String, String>{'DART_DATA_HOME': '/dart_data'},
        ).artifactsCacheDirectory.path,
        '/explicit/cache',
      );
      expect(
        managerForEnv(
          environment: const <String, String>{'DART_DATA_HOME': '/dart_data', 'HOME': '/home/user'},
        ).artifactsCacheDirectory.path,
        '/dart_data/flutter_tool_extensions/artifacts',
      );
      expect(
        managerForEnv(environment: const <String, String>{'HOME': '/home/user'})
            .artifactsCacheDirectory
            .path,
        '/home/user/.flutter_tool_extensions/artifacts',
      );

      final windowsFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      expect(
        managerForEnv(
          environment: const <String, String>{'LOCALAPPDATA': r'C:\Users\user\AppData\Local'},
          fileSystem: windowsFs,
          operatingSystem: 'windows',
        ).artifactsCacheDirectory.path,
        r'C:\Users\user\AppData\Local\flutter_tool_extensions\artifacts',
      );
      expect(
        managerForEnv(
          environment: const <String, String>{'USERPROFILE': r'C:\Users\user'},
          fileSystem: windowsFs,
          operatingSystem: 'windows',
        ).artifactsCacheDirectory.path,
        r'C:\Users\user\.flutter_tool_extensions\artifacts',
      );
      expect(
        () => managerForEnv().artifactsCacheDirectory,
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Unable to determine shared cache directory for tool extension artifacts'),
          ),
        ),
      );
    });

    test('does nothing when tool extensions feature flag is disabled', () async {
      final (:ExtensionArtifactManager artifactManager, :ExtensionManager manager) = createHarness(
        entryPoints: <ExtensionEntryPoint>[linuxExtensionEntryPoint],
        featureFlags: TestFeatureFlags(),
        managerFeatureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        platform: FakePlatform(environment: const <String, String>{'DART_DATA_HOME': '/dart_data'}),
      );

      await artifactManager.ensureArtifactsDownloaded();
      expect(manager.isInitialized, isFalse);
      expect(fs.directory('/dart_data').existsSync(), isFalse);
    });

    test('forwards ArtifactService namespace and workspace scope to ensureInitialized', () async {
      final manager = _RecordingExtensionManager();
      final artifactManager = ExtensionArtifactManager(
        extensionManager: manager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        toolContext: FakeToolContext(fs: fs, logger: logger, os: osUtils),
      );

      expect(await artifactManager.ensureArtifactsDownloaded(), isEmpty);
      expect(manager.lastIncludeWorkspaceMembers, isTrue);
      expect(manager.lastRequiredServices, const <String>{ArtifactService.serviceNamespace});

      expect(await artifactManager.ensureArtifactsDownloaded(extensionName: 'my_ext'), isEmpty);
      expect(manager.lastIncludeWorkspaceMembers, isFalse);
      expect(manager.lastRequiredServices, const <String>{ArtifactService.serviceNamespace});
    });

    test('propagates ensureInitialized failures when failOnError is true, targeted, or error is ToolExit/ToolExtensionException', () async {
      ExtensionArtifactManager managerWithInitError(void Function() onInit) {
        return ExtensionArtifactManager(
          extensionManager: _ThrowingInitExtensionManager(onInit),
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          toolContext: FakeToolContext(fs: fs, logger: logger, os: osUtils),
        );
      }

      // Unexpected initialization error degrades gracefully on default aggregate precache,
      // but fails with ToolExit when failOnError is true or when targeted.
      final ExtensionArtifactManager unexpectedErrManager = managerWithInitError(
        () => throw StateError('broken package config'),
      );
      expect(await unexpectedErrManager.ensureArtifactsDownloaded(), isEmpty);
      await expectLater(
        unexpectedErrManager.ensureArtifactsDownloaded(failOnError: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Failed to initialize tool extensions for artifacts: '
              'Bad state: broken package config',
            ),
          ),
        ),
      );
      await expectLater(
        unexpectedErrManager.ensureArtifactsDownloaded(extensionName: 'my_ext'),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Failed to initialize tool extensions for artifacts: '
              'Bad state: broken package config',
            ),
          ),
        ),
      );

      // ToolExtensionException and ToolExit always propagate even when failOnError is false.
      final ExtensionArtifactManager domainErrManager = managerWithInitError(
        () => throw const ToolExtensionException('extension startup failed'),
      );
      await expectLater(
        domainErrManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            'Failed to initialize tool extensions for artifacts: extension startup failed',
          ),
        ),
      );

      final ExtensionArtifactManager toolExitManager = managerWithInitError(
        () => throwToolExit('fatal extension init failure', exitCode: 2),
      );
      await expectLater(
        toolExitManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>()
              .having((ToolExit e) => e.message, 'message', 'fatal extension init failure')
              .having((ToolExit e) => e.exitCode, 'exitCode', 2),
        ),
      );
    });

    test('passes both Cache.engineRevision as engineVersion and FlutterVersion.engineRevision as engineGitRevision', () async {
      const contentHash = 'acceb75c6721eb600961771666b0c830499b127e';
      const gitCommitSha = '27a5b50c6cc7e0150c5ee63e62bf2bf8c7e80a97';
      final versionsPort = ReceivePort();
      addTearDown(versionsPort.close);

      final ExtensionArtifactManager artifactManager = createHarness(
        cache: FakeCache(engineRevision: contentHash, fileSystem: fs),
        engineVersionsObserver: versionsPort.sendPort,
        flutterVersion: FakeFlutterVersion(
          engineContentHash: contentHash,
          engineRevision: gitCommitSha,
        ),
      ).artifactManager;

      await artifactManager.ensureArtifactsDownloaded();
      expect(await versionsPort.first, <String, String?>{
        'engineVersion': contentHash,
        'engineGitRevision': gitCommitSha,
      });

      // Empty revisions fall back to 'unknown' for engineVersion and omit engineGitRevision.
      final emptyVersionsPort = ReceivePort();
      addTearDown(emptyVersionsPort.close);
      final ExtensionArtifactManager emptyVersionManager = createHarness(
        cache: FakeCache(engineRevision: '   ', fileSystem: fs),
        engineVersionsObserver: emptyVersionsPort.sendPort,
        flutterVersion: FakeFlutterVersion(engineRevision: '   '),
      ).artifactManager;

      await emptyVersionManager.ensureArtifactsDownloaded();
      expect(await emptyVersionsPort.first, <String, String?>{
        'engineVersion': 'unknown',
        'engineGitRevision': null,
      });
    });

    test('downloads and verifies artifact by SHA-256 into content-addressed cache and skips on cache hit', () async {
      final List<int> content = utf8.encode('custom binary payload');
      final contentSha256 = sha256.convert(content).toString();
      var downloadCount = 0;

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('my_custom_bin', contentSha256, targetPlatform: 'linux-x64'),
        ],
        httpClient: _FakeHttpClient((Uri url) async {
          downloadCount++;
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
        platform: FakePlatform(environment: const <String, String>{'DART_DATA_HOME': '/dart_data'}),
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'linux-x64'});

      expect(downloadCount, 1);
      final File artifactFile = fs.file(
        '/dart_data/flutter_tool_extensions/artifacts/custom_ext/$contentSha256/my_custom_bin',
      );
      expect(resolved, <String, ResolvedExtensionArtifact>{
        'my_custom_bin': ResolvedExtensionArtifact(path: artifactFile.path, downloaded: true),
      });
      expect(artifactFile.existsSync(), isTrue);
      expect(artifactFile.readAsBytesSync(), equals(content));
      expect(
        fs
            .file(
              '/dart_data/flutter_tool_extensions/artifacts/custom_ext/$contentSha256/.my_custom_bin.sha256',
            )
            .existsSync(),
        isFalse,
      );

      // Second call hits cache and skips downloading.
      final Map<String, ResolvedExtensionArtifact> cached = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'linux-x64'});
      expect(downloadCount, 1);
      expect(cached, <String, ResolvedExtensionArtifact>{
        'my_custom_bin': ResolvedExtensionArtifact(path: artifactFile.path),
      });

      // Passing force: true re-downloads even when cached.
      final Map<String, ResolvedExtensionArtifact> forced = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'linux-x64'}, force: true);
      expect(downloadCount, 2);
      expect(forced, <String, ResolvedExtensionArtifact>{
        'my_custom_bin': ResolvedExtensionArtifact(path: artifactFile.path, downloaded: true),
      });
      expect(artifactFile.readAsBytesSync(), equals(content));
    });

    test('unzips .zip artifacts into sha256-keyed directory and writes stamp file', () async {
      final List<int> zipContent = utf8.encode('fake zip archive bytes');
      final zipSha256 = sha256.convert(zipContent).toString();
      var downloadCount = 0;
      final unzipOsUtils = _UnzipTrackingOsUtils();
      final Directory customCacheDir = fs.directory('/custom/cache');

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'engine_bundle',
            zipSha256,
            url: 'https://example.com/engine_bundle.zip',
            targetPlatform: 'custom-embedder-arm64',
          ),
        ],
        cache: FakeCache(engineRevision: 'engine_rev_123', fileSystem: fs),
        cacheDir: customCacheDir,
        extensionName: 'embedder_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadCount++;
          return _FakeHttpClientResponse(HttpStatus.ok, zipContent);
        }),
        os: unzipOsUtils,
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'custom-embedder-arm64'});

      expect(downloadCount, 1);
      expect(unzipOsUtils.unzipCount, 1);
      final Directory destDir = customCacheDir
          .childDirectory('embedder_ext')
          .childDirectory(zipSha256);
      final Directory extractedDir = destDir.childDirectory('engine_bundle');
      final File stampFile = destDir.childFile('.engine_bundle.sha256');
      expect(resolved, <String, ResolvedExtensionArtifact>{
        'engine_bundle': ResolvedExtensionArtifact(
          path: extractedDir.path,
          downloaded: true,
          stampFile: stampFile,
        ),
      });
      expect(extractedDir.existsSync(), isTrue);
      expect(extractedDir.childFile('extracted.txt').existsSync(), isTrue);
      expect(stampFile.existsSync(), isTrue);
      expect(stampFile.readAsStringSync(), zipSha256);

      // Subsequent call hits verified stamp and does not re-download.
      await artifactManager.ensureArtifactsDownloaded(
        targetPlatforms: const <String>{'custom-embedder-arm64'},
      );
      expect(downloadCount, 1);
      expect(unzipOsUtils.unzipCount, 1);

      // Missing completion stamp (interrupted extraction) triggers re-extraction.
      stampFile.deleteSync();
      await artifactManager.ensureArtifactsDownloaded(
        targetPlatforms: const <String>{'custom-embedder-arm64'},
      );
      expect(downloadCount, 2);
      expect(unzipOsUtils.unzipCount, 2);
      expect(stampFile.existsSync(), isTrue);
    });

    test(
      'concurrent ensureArtifactsDownloaded calls for same artifact are safe and deduplicated',
      () async {
        final List<int> content = utf8.encode('concurrent payload');
        final contentSha256 = sha256.convert(content).toString();
        var downloadCount = 0;
        final downloadStarted = Completer<void>();
        final releaseDownload = Completer<void>();
        final Directory cacheDir = fs.directory('/concurrent_cache');

        final (
          :ExtensionArtifactManager artifactManager,
          :ExtensionManager manager,
        ) = createHarness(
          artifacts: <ArtifactDependency>[_remoteArtifact('concurrent_bin', contentSha256)],
          cacheDir: cacheDir,
          extensionName: 'concurrent_ext',
          httpClient: _FakeHttpClient((Uri url) async {
            downloadCount++;
            if (!downloadStarted.isCompleted) {
              downloadStarted.complete();
            }
            await releaseDownload.future;
            return _FakeHttpClientResponse(HttpStatus.ok, content);
          }),
        );
        await manager.ensureInitialized();

        final Future<Map<String, ResolvedExtensionArtifact>> call1 = artifactManager
            .ensureArtifactsDownloaded();
        await downloadStarted.future;
        final Future<Map<String, ResolvedExtensionArtifact>> call2 = artifactManager
            .ensureArtifactsDownloaded();
        final Future<Map<String, ResolvedExtensionArtifact>> call3 = artifactManager
            .ensureArtifactsDownloaded();
        await pumpEventQueue();
        releaseDownload.complete();

        await Future.wait(<Future<Map<String, ResolvedExtensionArtifact>>>[call1, call2, call3]);

        expect(downloadCount, 1);
        final File cachedFile = cacheDir
            .childDirectory('concurrent_ext')
            .childDirectory(contentSha256)
            .childFile('concurrent_bin');
        expect(cachedFile.existsSync(), isTrue);
        expect(cachedFile.readAsBytesSync(), equals(content));

        // Same-microtask force: false (cache hit) + force: true still performs forced download.
        await Future.wait(<Future<Map<String, ResolvedExtensionArtifact>>>[
          artifactManager.ensureArtifactsDownloaded(),
          artifactManager.ensureArtifactsDownloaded(force: true),
        ]);
        expect(downloadCount, 2);
      },
    );

    test('throws ToolExit when SHA-256 checksum mismatches or network fails', () async {
      final List<int> content = utf8.encode('corrupted payload');
      final (:ExtensionArtifactManager artifactManager, :ExtensionManager manager) = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'bad_bin',
            '0000000000000000000000000000000000000000000000000000000000000000',
          ),
        ],
        cacheDir: fs.directory('/bad_cache'),
        extensionName: 'bad_ext',
        httpClient: _FakeHttpClient(
          (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, content),
        ),
      );

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('SHA-256 checksum mismatch for artifact "bad_bin"'),
          ),
        ),
      );

      final networkErrorManager = ExtensionArtifactManager(
        cacheDir: fs.directory('/bad_network_cache'),
        extensionManager: manager,
        featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
        httpClientFactory: () =>
            _FakeHttpClient((Uri url) async => throw const SocketException('Connection refused')),
        toolContext: FakeToolContext(fs: fs, logger: logger, os: osUtils, platform: FakePlatform()),
      );

      await expectLater(
        networkErrorManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Failed to download artifact "bad_bin"'),
          ),
        ),
      );
    });

    test('rethrows ToolExit from os.unzip verbatim', () async {
      final List<int> payload = utf8.encode('archive bytes');
      final payloadSha = sha256.convert(payload).toString();
      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'tool_exit_zip',
            payloadSha,
            url: 'https://example.com/tool_exit_zip.zip',
          ),
        ],
        cacheDir: fs.directory('/atomic_cache'),
        extensionName: 'unzip_exit_ext',
        httpClient: _FakeHttpClient(
          (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, payload),
        ),
        os: _UnzipTrackingOsUtils(
          customUnzip: (_) => throwToolExit('Missing "unzip" tool.', exitCode: 2),
        ),
      ).artifactManager;

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>()
              .having((ToolExit e) => e.message, 'message', 'Missing "unzip" tool.')
              .having((ToolExit e) => e.exitCode, 'exitCode', 2),
        ),
      );
    });

    test('preserves existing cache and stamp when forced unzip fails', () async {
      final List<int> payload = utf8.encode('archive bytes');
      final payloadSha = sha256.convert(payload).toString();
      final Directory cacheDir = fs.directory('/atomic_cache');
      var failUnzip = false;
      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('bundle', payloadSha, url: 'https://example.com/bundle.zip'),
        ],
        cacheDir: cacheDir,
        extensionName: 'force_fail_ext',
        httpClient: _FakeHttpClient(
          (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, payload),
        ),
        os: _UnzipTrackingOsUtils(
          customUnzip: (Directory targetDir) {
            if (failUnzip) {
              throw Exception('corrupt zip stream');
            }
            targetDir.childFile('extracted.txt')
              ..createSync(recursive: true)
              ..writeAsStringSync('original');
          },
        ),
      ).artifactManager;

      await artifactManager.ensureArtifactsDownloaded();
      final Directory destDir = cacheDir
          .childDirectory('force_fail_ext')
          .childDirectory(payloadSha);
      final File stampFile = destDir.childFile('.bundle.sha256');
      expect(stampFile.readAsStringSync(), payloadSha);

      failUnzip = true;
      await expectLater(
        artifactManager.ensureArtifactsDownloaded(force: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Failed to extract artifact "bundle"'),
          ),
        ),
      );
      expect(
        destDir.childDirectory('bundle').childFile('extracted.txt').readAsStringSync(),
        'original',
      );
      expect(stampFile.readAsStringSync(), payloadSha);
    });

    test('handles switching archiveFormat between none and zip for the same digest', () async {
      final List<int> payload = utf8.encode('archive or binary bytes');
      final payloadSha = sha256.convert(payload).toString();
      final Directory cacheDir = fs.directory('/atomic_cache');
      final httpClient = _FakeHttpClient(
        (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, payload),
      );

      ExtensionArtifactManager managerForFormat(ArchiveFormat format) => createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('switchable', payloadSha, archiveFormat: format),
        ],
        cacheDir: cacheDir,
        extensionName: 'switch_ext',
        httpClient: httpClient,
        os: _UnzipTrackingOsUtils(),
      ).artifactManager;

      final ExtensionArtifactManager asFileManager = managerForFormat(.none);
      final ExtensionArtifactManager asZipManager = managerForFormat(.zip);
      final Directory switchDest = cacheDir.childDirectory('switch_ext').childDirectory(payloadSha);

      await asFileManager.ensureArtifactsDownloaded();
      expect(fs.isFileSync(switchDest.childFile('switchable').path), isTrue);

      await asZipManager.ensureArtifactsDownloaded();
      expect(fs.isDirectorySync(switchDest.childDirectory('switchable').path), isTrue);
      expect(switchDest.childFile('.switchable.sha256').existsSync(), isTrue);

      await asFileManager.ensureArtifactsDownloaded();
      expect(fs.isFileSync(switchDest.childFile('switchable').path), isTrue);
      expect(switchDest.childFile('.switchable.sha256').existsSync(), isFalse);
    });

    test('works with LinuxArtifactService prototype extension', () async {
      const content = <int>[]; // Empty bytes match e3b0c44298fc...
      const expectedSha = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      final Directory cacheDir = fs.directory('/shared_cache');
      cacheDir
          .childDirectory('flutter_tools_extension_linux_prototype')
          .childDirectory(expectedSha)
          .childFile('linux-x64-custom-artifact')
        ..createSync(recursive: true)
        ..writeAsBytesSync(content);

      var downloadTriggered = false;
      final ExtensionArtifactManager artifactManager = createHarness(
        cacheDir: cacheDir,
        extensionName: 'flutter_tools_extension_linux_prototype',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadTriggered = true;
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
        services: <ToolExtensionService>[
          LinuxArtifactService(
            artifacts: <ArtifactDependency>[
              _remoteArtifact(
                'linux-x64-custom-artifact',
                expectedSha,
                targetPlatform: 'linux-x64',
                url: 'https://example.com/linux-x64/artifacts',
              ),
            ],
          ),
        ],
      ).artifactManager;

      await artifactManager.ensureArtifactsDownloaded(targetPlatforms: const <String>{'linux'});
      expect(downloadTriggered, isFalse);
    });

    test(
      'forwards multiple targetPlatforms to ArtifactService and filters matching artifacts',
      () async {
        final List<int> content = utf8.encode('multi-target payload');
        final contentSha256 = sha256.convert(content).toString();
        final targetPlatformsPort = ReceivePort();
        addTearDown(targetPlatformsPort.close);
        final downloadedUrls = <Uri>[];

        final ExtensionArtifactManager artifactManager = createHarness(
          artifacts: <ArtifactDependency>[
            _remoteArtifact('linux_bin', contentSha256, targetPlatform: 'linux-x64'),
            _remoteArtifact('embedder_bin', contentSha256, targetPlatform: 'custom-embedder-arm64'),
            _remoteArtifact('unselected_bin', contentSha256, targetPlatform: 'other-platform'),
          ],
          cacheDir: fs.directory('/multi_cache'),
          extensionName: 'multi_ext',
          httpClient: _FakeHttpClient((Uri url) async {
            downloadedUrls.add(url);
            return _FakeHttpClientResponse(HttpStatus.ok, content);
          }),
          targetPlatformsObserver: targetPlatformsPort.sendPort,
        ).artifactManager;

        await artifactManager.ensureArtifactsDownloaded(
          targetPlatforms: const <String>{'linux', 'custom-embedder-arm64'},
        );

        expect(
          await targetPlatformsPort.first,
          unorderedEquals(<String>['linux', 'custom-embedder-arm64']),
        );
        expect(downloadedUrls, <Uri>[
          Uri.parse('https://example.com/linux_bin'),
          Uri.parse('https://example.com/embedder_bin'),
        ]);
      },
    );

    test(
      'isolates same-named artifacts across extensions and scopes resolution by extensionName',
      () async {
        final List<int> ext1Content = utf8.encode('ext1 artifact payload');
        final ext1Sha256 = sha256.convert(ext1Content).toString();
        final List<int> ext2Content = utf8.encode('ext2 artifact payload');
        final ext2Sha256 = sha256.convert(ext2Content).toString();
        final downloadedUrls = <Uri>[];

        final ExtensionArtifactManager artifactManager = createHarness(
          cacheDir: fs.directory('/collision_cache'),
          entryPoints: <ExtensionEntryPoint>[
            _createArtifactEntryPoint(
              artifacts: <ArtifactDependency>[
                _remoteArtifact(
                  'shared_bin',
                  ext1Sha256,
                  url: 'https://example.com/ext1/shared_bin',
                ),
              ],
              extensionName: 'first_ext',
            ),
            _createArtifactEntryPoint(
              artifacts: <ArtifactDependency>[
                _remoteArtifact(
                  'shared_bin',
                  ext2Sha256,
                  url: 'https://example.com/ext2/shared_bin',
                ),
              ],
              extensionName: 'second_ext',
            ),
          ],
          httpClient: _FakeHttpClient((Uri url) async {
            downloadedUrls.add(url);
            final payload = url.path.contains('/ext2/') ? ext2Content : ext1Content;
            return _FakeHttpClientResponse(HttpStatus.ok, payload);
          }),
        ).artifactManager;

        await artifactManager.ensureArtifactsDownloaded();
        expect(downloadedUrls, <Uri>[
          Uri.parse('https://example.com/ext1/shared_bin'),
          Uri.parse('https://example.com/ext2/shared_bin'),
        ]);
        expect(
          fs.file('/collision_cache/first_ext/$ext1Sha256/shared_bin').readAsBytesSync(),
          equals(ext1Content),
        );
        expect(
          fs.file('/collision_cache/second_ext/$ext2Sha256/shared_bin').readAsBytesSync(),
          equals(ext2Content),
        );

        expect(
          await artifactManager.ensureArtifactsDownloaded(extensionName: 'first_ext'),
          <String, ResolvedExtensionArtifact>{
            'shared_bin': ResolvedExtensionArtifact(
              path: '/collision_cache/first_ext/$ext1Sha256/shared_bin',
            ),
          },
        );
        expect(
          await artifactManager.ensureArtifactsDownloaded(extensionName: 'second_ext'),
          <String, ResolvedExtensionArtifact>{
            'shared_bin': ResolvedExtensionArtifact(
              path: '/collision_cache/second_ext/$ext2Sha256/shared_bin',
            ),
          },
        );
        expect(downloadedUrls, hasLength(2));
      },
    );

    test('warns and keeps first declaration on intra-extension duplicate artifact names', () async {
      final List<int> content = utf8.encode('first declaration payload');
      final contentSha256 = sha256.convert(content).toString();
      final downloadedUrls = <Uri>[];

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('shared_bin', contentSha256, url: 'https://example.com/first'),
          _remoteArtifact('shared_bin', contentSha256, url: 'https://example.com/duplicate'),
        ],
        cacheDir: fs.directory('/dup_cache'),
        extensionName: 'first_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadedUrls.add(url);
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
      ).artifactManager;

      await artifactManager.ensureArtifactsDownloaded();
      expect(downloadedUrls, <Uri>[Uri.parse('https://example.com/first')]);
      expect(
        logger.warningText,
        contains(
          'Extension "first_ext" declared duplicate artifact "shared_bin"; '
          'keeping the first declaration.',
        ),
      );
    });

    test('deduplicates by (name, targetPlatform, buildMode) so same name downloads across architectures and modes without warning', () async {
      final List<int> x64Debug = utf8.encode('x64 debug payload');
      final x64DebugSha = sha256.convert(x64Debug).toString();
      final List<int> arm64Debug = utf8.encode('arm64 debug payload');
      final arm64DebugSha = sha256.convert(arm64Debug).toString();
      final List<int> arm64Release = utf8.encode('arm64 release payload');
      final arm64ReleaseSha = sha256.convert(arm64Release).toString();
      final downloadedUrls = <Uri>[];
      final buildModesPort = ReceivePort();
      addTearDown(buildModesPort.close);

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'engine',
            x64DebugSha,
            buildMode: BuildMode.debug,
            targetPlatform: 'linux-x64',
            url: 'https://example.com/linux-x64-debug',
          ),
          _remoteArtifact(
            'engine',
            arm64DebugSha,
            buildMode: BuildMode.debug,
            targetPlatform: 'linux-arm64',
            url: 'https://example.com/linux-arm64-debug',
          ),
          _remoteArtifact(
            'engine',
            arm64ReleaseSha,
            buildMode: BuildMode.release,
            targetPlatform: 'linux-arm64',
            url: 'https://example.com/linux-arm64-release',
          ),
        ],
        buildModesObserver: buildModesPort.sendPort,
        cacheDir: fs.directory('/variant_multi_cache'),
        extensionName: 'variant_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadedUrls.add(url);
          if (url.path.contains('linux-x64-debug')) {
            return _FakeHttpClientResponse(HttpStatus.ok, x64Debug);
          }
          if (url.path.contains('linux-arm64-debug')) {
            return _FakeHttpClientResponse(HttpStatus.ok, arm64Debug);
          }
          return _FakeHttpClientResponse(HttpStatus.ok, arm64Release);
        }),
      ).artifactManager;

      // Targeted build downloads only the requested architecture and build mode.
      final Map<String, ResolvedExtensionArtifact> targeted = await artifactManager
          .ensureArtifactsDownloaded(
            buildModes: const <BuildMode>{BuildMode.debug},
            extensionName: 'variant_ext',
            targetPlatforms: const <String>{'linux-x64'},
          );
      expect(downloadedUrls, <Uri>[Uri.parse('https://example.com/linux-x64-debug')]);
      expect(
        targeted['engine'],
        ResolvedExtensionArtifact(
          path: '/variant_multi_cache/variant_ext/$x64DebugSha/engine',
          downloaded: true,
        ),
      );
      expect(logger.warningText, isEmpty);

      // Precache (`targetPlatforms: null`, `buildModes: null`) downloads remaining variants
      // without dropping architectures or modes, and reports downloaded: true even though the
      // first declaration was already cached.
      final Map<String, ResolvedExtensionArtifact> precached = await artifactManager
          .ensureArtifactsDownloaded();
      expect(downloadedUrls, <Uri>[
        Uri.parse('https://example.com/linux-x64-debug'),
        Uri.parse('https://example.com/linux-arm64-debug'),
        Uri.parse('https://example.com/linux-arm64-release'),
      ]);
      expect(precached['engine']?.downloaded, isTrue);
      expect(logger.warningText, isEmpty);

      // Targeted release build for arm64 resolves the release variant without downloading again.
      final Map<String, ResolvedExtensionArtifact> releaseResolved = await artifactManager
          .ensureArtifactsDownloaded(
            buildModes: const <BuildMode>{BuildMode.release},
            extensionName: 'variant_ext',
            targetPlatforms: const <String>{'linux-arm64'},
          );
      expect(downloadedUrls, hasLength(3));
      expect(
        releaseResolved['engine'],
        ResolvedExtensionArtifact(path: '/variant_multi_cache/variant_ext/$arm64ReleaseSha/engine'),
      );
    });

    test('warns on duplicate (name, normalizedTargetPlatform, buildMode) tuple including macos/darwin alias', () async {
      final List<int> content = utf8.encode('dup payload');
      final contentSha256 = sha256.convert(content).toString();
      final downloadedUrls = <Uri>[];

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'engine',
            contentSha256,
            buildMode: BuildMode.release,
            targetPlatform: 'macos-arm64',
            url: 'https://example.com/first',
          ),
          _remoteArtifact(
            'engine',
            contentSha256,
            buildMode: BuildMode.release,
            targetPlatform: 'darwin-arm64',
            url: 'https://example.com/duplicate',
          ),
        ],
        cacheDir: fs.directory('/alias_dup_cache'),
        extensionName: 'alias_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadedUrls.add(url);
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
      ).artifactManager;

      await artifactManager.ensureArtifactsDownloaded();
      expect(downloadedUrls, <Uri>[Uri.parse('https://example.com/first')]);
      expect(
        logger.warningText,
        contains(
          'Extension "alias_ext" declared duplicate artifact "engine" '
          'for target platform "darwin-arm64" for build mode "release"; '
          'keeping the first declaration.',
        ),
      );
    });

    test(
      'prefers more specific (targetPlatform, buildMode) match when resolving by name',
      () async {
        final List<int> genericPayload = utf8.encode('generic');
        final genericSha = sha256.convert(genericPayload).toString();
        final List<int> exactPayload = utf8.encode('exact');
        final exactSha = sha256.convert(exactPayload).toString();

        final ExtensionArtifactManager artifactManager = createHarness(
          artifacts: <ArtifactDependency>[
            _remoteArtifact('engine', genericSha, url: 'https://example.com/generic'),
            _remoteArtifact(
              'engine',
              exactSha,
              buildMode: BuildMode.release,
              targetPlatform: 'linux-x64',
              url: 'https://example.com/exact',
            ),
          ],
          cacheDir: fs.directory('/spec_cache'),
          extensionName: 'spec_ext',
          httpClient: _FakeHttpClient((Uri url) async {
            return _FakeHttpClientResponse(
              HttpStatus.ok,
              url.path.contains('exact') ? exactPayload : genericPayload,
            );
          }),
        ).artifactManager;

        final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
            .ensureArtifactsDownloaded(
              buildModes: const <BuildMode>{BuildMode.release},
              extensionName: 'spec_ext',
              targetPlatforms: const <String>{'linux-x64'},
            );
        expect(resolved['engine']?.path, '/spec_cache/spec_ext/$exactSha/engine');
      },
    );

    test('filters downloads to requested artifactNames and short-circuits when empty', () async {
      final List<int> content = utf8.encode('filtered payload');
      final contentSha256 = sha256.convert(content).toString();
      final downloadedUrls = <Uri>[];

      final (:ExtensionArtifactManager artifactManager, :ExtensionManager manager) = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('requested_bin', contentSha256),
          _remoteArtifact('unrequested_bin', contentSha256),
        ],
        cacheDir: fs.directory('/filter_cache'),
        extensionName: 'filter_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadedUrls.add(url);
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
      );

      expect(
        await artifactManager.ensureArtifactsDownloaded(artifactNames: const <String>{}),
        isEmpty,
      );
      expect(manager.isInitialized, isFalse);

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(
            artifactNames: const <String>{'requested_bin'},
            extensionName: 'filter_ext',
          );
      expect(downloadedUrls, <Uri>[Uri.parse('https://example.com/requested_bin')]);
      expect(resolved.keys, equals(const <String>{'requested_bin'}));
    });

    test('applies chmod a+x for isExecutable files and zip executables and refreshes on stamp mismatch', () async {
      final List<int> binContent = utf8.encode('#!/bin/sh\necho hi\n');
      final binSha256 = sha256.convert(binContent).toString();
      final List<int> zipContent = utf8.encode('fake toolchain zip');
      final zipSha256 = sha256.convert(zipContent).toString();
      final execOsUtils = _UnzipTrackingOsUtils(
        extractedFiles: const <String>['gen_snapshot', 'bin/ld.lld', 'include/header.h'],
      );
      final Directory cacheDir = fs.directory('/exec_cache');

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact('standalone_tool', binSha256, isExecutable: true),
          _remoteArtifact('data_blob', binSha256),
          _remoteArtifact(
            'toolchain_bundle',
            zipSha256,
            executables: const <String>{'gen_snapshot', 'bin/ld.lld'},
            url: 'https://example.com/toolchain_bundle.zip',
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'exec_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          final payload = url.path.endsWith('.zip') ? zipContent : binContent;
          return _FakeHttpClientResponse(HttpStatus.ok, payload);
        }),
        os: execOsUtils,
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(extensionName: 'exec_ext');
      expect(resolved['standalone_tool']?.path, '/exec_cache/exec_ext/$binSha256/standalone_tool');
      expect(
        resolved['toolchain_bundle']?.path,
        '/exec_cache/exec_ext/$zipSha256/toolchain_bundle',
      );
      expect(execOsUtils.chmods, hasLength(3));
      expect(
        execOsUtils.chmods.map((List<String> c) => c[1]).toSet(),
        equals(const <String>{'a+x'}),
      );
      expect(
        execOsUtils.chmods.map((List<String> c) => fs.path.basename(c[0])),
        unorderedEquals(<String>['standalone_tool', 'gen_snapshot', 'ld.lld']),
      );

      final File bundleStamp = cacheDir
          .childDirectory('exec_ext')
          .childDirectory(zipSha256)
          .childFile('.toolchain_bundle.sha256');
      expect(bundleStamp.readAsStringSync(), '$zipSha256\nbin/ld.lld\ngen_snapshot');
      bundleStamp.writeAsStringSync(zipSha256);
      await artifactManager.ensureArtifactsDownloaded(
        artifactNames: const <String>{'toolchain_bundle'},
        extensionName: 'exec_ext',
      );
      expect(execOsUtils.unzipCount, 2);
      expect(bundleStamp.readAsStringSync(), '$zipSha256\nbin/ld.lld\ngen_snapshot');
    });

    test('throws ToolExit when declared zip executable is missing', () async {
      final List<int> zipContent = utf8.encode('fake toolchain zip');
      final zipSha256 = sha256.convert(zipContent).toString();
      final Directory cacheDir = fs.directory('/exec_cache');

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            'broken_bundle',
            zipSha256,
            executables: const <String>{'missing_gen_snapshot'},
            url: 'https://example.com/broken_bundle.zip',
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'missing_exec_ext',
        httpClient: _FakeHttpClient(
          (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, zipContent),
        ),
        os: _UnzipTrackingOsUtils(),
      ).artifactManager;

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Executable "missing_gen_snapshot" declared by artifact "broken_bundle"'),
          ),
        ),
      );
      final Directory brokenDest = cacheDir
          .childDirectory('missing_exec_ext')
          .childDirectory(zipSha256);
      expect(brokenDest.childDirectory('broken_bundle').existsSync(), isFalse);
      expect(brokenDest.childFile('.broken_bundle.sha256').existsSync(), isFalse);
    });

    test('throws ToolExit when declared zip executable or parent directory is a symlink', () async {
      final List<int> zipContent = utf8.encode('fake toolchain zip');
      final zipSha256 = sha256.convert(zipContent).toString();
      final Directory cacheDir = fs.directory('/exec_cache');
      final httpClient = _FakeHttpClient(
        (Uri url) async => _FakeHttpClientResponse(HttpStatus.ok, zipContent),
      );

      for (final symlinkCase in <({bool linkParentDir, String expectedMessage})>[
        (
          linkParentDir: false,
          expectedMessage: 'Executable "bin/gen_snapshot" in artifact "symlink_bundle" for extension "symlink_ext" must not be a symbolic link.',
        ),
        (
          linkParentDir: true,
          expectedMessage: 'Executable "bin/gen_snapshot" in artifact "symlink_bundle" for extension "symlink_ext" traverses a symbolic link.',
        ),
      ]) {
        final symlinkOsUtils = _UnzipTrackingOsUtils(
          customUnzip: (Directory targetDir) {
            fs.file('/outside/gen_snapshot')
              ..createSync(recursive: true)
              ..writeAsStringSync('outside');
            if (symlinkCase.linkParentDir) {
              targetDir.childLink('bin').createSync('/outside', recursive: true);
            } else {
              targetDir.childDirectory('bin').createSync(recursive: true);
              targetDir
                  .childDirectory('bin')
                  .childLink('gen_snapshot')
                  .createSync('/outside/gen_snapshot');
            }
          },
        );
        final ExtensionArtifactManager symlinkArtifactManager = createHarness(
          artifacts: <ArtifactDependency>[
            _remoteArtifact(
              'symlink_bundle',
              zipSha256,
              executables: const <String>{'bin/gen_snapshot'},
              url: 'https://example.com/symlink_bundle.zip',
            ),
          ],
          cacheDir: cacheDir,
          extensionName: 'symlink_ext',
          httpClient: httpClient,
          os: symlinkOsUtils,
        ).artifactManager;
        await expectLater(
          symlinkArtifactManager.ensureArtifactsDownloaded(),
          throwsA(
            isA<ToolExit>().having(
              (ToolExit e) => e.message,
              'message',
              contains(symlinkCase.expectedMessage),
            ),
          ),
        );
        expect(symlinkOsUtils.chmods, isEmpty);
      }
    });

    test(
      'ensures execute permission on warm single-file cache hit when isExecutable becomes true on POSIX',
      () async {
        final localFs = LocalFileSystem.test(signals: Signals.test());
        final Directory tempCache = localFs.systemTempDirectory.createTempSync(
          'flutter_ext_exec_warm_',
        );
        addTearDown(() => tempCache.deleteSync(recursive: true));

        final List<int> content = utf8.encode('#!/bin/sh\necho cached\n');
        final contentSha = sha256.convert(content).toString();
        final File cachedFile =
            tempCache
                .childDirectory('warm_exec_ext')
                .childDirectory(contentSha)
                .childFile('tool_bin')
              ..createSync(recursive: true)
              ..writeAsBytesSync(content);

        var downloadCount = 0;
        final trackingOs = _UnzipTrackingOsUtils();
        final ExtensionArtifactManager artifactManager = createHarness(
          artifacts: <ArtifactDependency>[
            _remoteArtifact('tool_bin', contentSha, isExecutable: true),
          ],
          cacheDir: tempCache,
          extensionName: 'warm_exec_ext',
          fileSystem: localFs,
          httpClient: _FakeHttpClient((Uri url) async {
            downloadCount++;
            return _FakeHttpClientResponse(HttpStatus.ok, content);
          }),
          os: trackingOs,
        ).artifactManager;

        await artifactManager.ensureArtifactsDownloaded();
        expect(downloadCount, 0);
        expect(trackingOs.chmods, <List<String>>[
          <String>[cachedFile.path, 'a+x'],
        ]);
      },
      skip: const LocalPlatform().isWindows, // [intended] POSIX file mode bits.
    );

    test('resolves LocalArtifactDependency directly on disk without downloading', () async {
      final File localEngineBin = fs.file('/local/engine/out/host_debug_unopt/gen_snapshot')
        ..createSync(recursive: true)
        ..writeAsStringSync('local gen_snapshot binary');
      final Directory localEngineDir = fs.directory('/local/engine/out/host_debug_unopt')
        ..createSync(recursive: true);
      final File localEngineStamp = localEngineDir.childFile('.stamp')
        ..createSync(recursive: true)
        ..writeAsStringSync('stamp_v1');

      var downloadCount = 0;
      final Directory cacheDir = fs.directory('/unused_cache');
      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'local_gen_snapshot',
            localUri: localEngineBin.uri,
            hostPlatform: HostPlatform.linux_x64,
            targetPlatform: 'custom-embedder-arm64',
          ),
          ArtifactDependency.local(
            name: 'local_engine_dir',
            localUri: localEngineDir.uri,
            stampUri: localEngineStamp.uri,
            hostPlatform: HostPlatform.linux_x64,
            targetPlatform: 'custom-embedder-arm64',
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'local_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadCount++;
          return _FakeHttpClientResponse(HttpStatus.ok, const <int>[]);
        }),
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'custom-embedder-arm64'});
      expect(downloadCount, 0);
      expect(cacheDir.existsSync(), isFalse);
      expect(resolved, <String, ResolvedExtensionArtifact>{
        'local_gen_snapshot': const ResolvedExtensionArtifact(
          path: '/local/engine/out/host_debug_unopt/gen_snapshot',
        ),
        'local_engine_dir': ResolvedExtensionArtifact(
          path: '/local/engine/out/host_debug_unopt',
          stampFile: localEngineStamp,
        ),
      });
    });

    test('extracts LocalArtifactDependency zip archives into content-addressed cache with executable permissions and re-extracts on content change', () async {
      final List<int> zipV1Bytes = utf8.encode('local engine zip v1');
      final zipV1Sha = sha256.convert(zipV1Bytes).toString();
      final List<int> zipV2Bytes = utf8.encode('local engine zip v2');
      final zipV2Sha = sha256.convert(zipV2Bytes).toString();
      final File localZip = fs.file('/local/overrides/engine.zip')
        ..createSync(recursive: true)
        ..writeAsBytesSync(zipV1Bytes);
      final execOsUtils = _UnzipTrackingOsUtils(
        extractedFiles: const <String>['gen_snapshot', 'bin/ld.lld', 'lib/libflutter.so'],
      );
      final Directory cacheDir = fs.directory('/local_zip_cache');

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: localZip.uri,
            archiveFormat: ArchiveFormat.zip,
            executables: const <String>{'gen_snapshot', 'bin/ld.lld'},
            hostPlatform: HostPlatform.linux_x64,
            targetPlatform: 'custom-embedder-arm64',
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'local_zip_ext',
        os: execOsUtils,
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolvedV1 = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'custom-embedder-arm64'});
      final Directory destV1 = cacheDir.childDirectory('local_zip_ext').childDirectory(zipV1Sha);
      final Directory extractedV1 = destV1.childDirectory('engine');
      final File stampV1 = destV1.childFile('.engine.sha256');
      expect(resolvedV1, <String, ResolvedExtensionArtifact>{
        'engine': ResolvedExtensionArtifact(path: extractedV1.path, stampFile: stampV1),
      });
      expect(execOsUtils.unzipCount, 1);
      expect(extractedV1.childFile('gen_snapshot').existsSync(), isTrue);
      expect(stampV1.readAsStringSync(), '$zipV1Sha\nbin/ld.lld\ngen_snapshot');
      expect(
        execOsUtils.chmods.map((List<String> c) => fs.path.basename(c[0])),
        unorderedEquals(<String>['gen_snapshot', 'ld.lld']),
      );

      // Warm cache hit does not re-extract.
      await artifactManager.ensureArtifactsDownloaded(
        targetPlatforms: const <String>{'custom-embedder-arm64'},
      );
      expect(execOsUtils.unzipCount, 1);

      // Passing force: true re-extracts.
      await artifactManager.ensureArtifactsDownloaded(
        force: true,
        targetPlatforms: const <String>{'custom-embedder-arm64'},
      );
      expect(execOsUtils.unzipCount, 2);

      // Updating the local zip file changes its SHA-256 and extracts to a new cache entry.
      localZip.writeAsBytesSync(zipV2Bytes);
      final Map<String, ResolvedExtensionArtifact> resolvedV2 = await artifactManager
          .ensureArtifactsDownloaded(targetPlatforms: const <String>{'custom-embedder-arm64'});
      final Directory destV2 = cacheDir.childDirectory('local_zip_ext').childDirectory(zipV2Sha);
      expect(resolvedV2, <String, ResolvedExtensionArtifact>{
        'engine': ResolvedExtensionArtifact(
          path: destV2.childDirectory('engine').path,
          stampFile: destV2.childFile('.engine.sha256'),
        ),
      });
      expect(execOsUtils.unzipCount, 3);
    });

    test('detects concurrent local zip modification between SHA-256 check and staging without poisoning cache', () async {
      final List<int> v1Bytes = utf8.encode('local zip v1');
      final v1Sha = sha256.convert(v1Bytes).toString();
      final List<int> v2Bytes = utf8.encode('local zip v2 mutated');
      final v2Sha = sha256.convert(v2Bytes).toString();
      var mutated = false;
      late final MemoryFileSystem mutatingFs;
      mutatingFs = MemoryFileSystem.test(
        opHandle: (String context, FileSystemOp operation) {
          // Mutate the local zip right after initial hashing when the cache lock is
          // acquired, before the staging copy re-reads and verifies the archive.
          if (context.endsWith('.lock') && !mutated) {
            mutated = true;
            mutatingFs.file('/local/overrides/racing.zip').writeAsBytesSync(v2Bytes);
          }
        },
      );
      final File racingZip = mutatingFs.file('/local/overrides/racing.zip')
        ..createSync(recursive: true)
        ..writeAsBytesSync(v1Bytes);
      final Directory cacheDir = mutatingFs.directory('/toctou_cache');
      final trackingOs = _UnzipTrackingOsUtils();

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: racingZip.uri,
            archiveFormat: ArchiveFormat.zip,
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'toctou_ext',
        fileSystem: mutatingFs,
        os: trackingOs,
      ).artifactManager;

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            allOf(contains('changed during extraction'), contains(v1Sha), contains(v2Sha)),
          ),
        ),
      );
      // Unzip must never run and the cache entry for v1Sha must remain absent.
      expect(trackingOs.unzipCount, 0);
      final Directory v1Dest = cacheDir.childDirectory('toctou_ext').childDirectory(v1Sha);
      expect(v1Dest.childDirectory('engine').existsSync(), isFalse);
      expect(v1Dest.childFile('.engine.sha256').existsSync(), isFalse);
    });

    test('unzips local zip from private staged copy so concurrent overwrite during unzip cannot poison cache', () async {
      final List<int> v1Bytes = utf8.encode('local zip v1 stable');
      final v1Sha = sha256.convert(v1Bytes).toString();
      final List<int> v2Bytes = utf8.encode('local zip v2 overwritten during unzip');
      final File localZip = fs.file('/local/overrides/staged.zip')
        ..createSync(recursive: true)
        ..writeAsBytesSync(v1Bytes);
      final Directory cacheDir = fs.directory('/staged_zip_cache');
      String? unzippedSourcePath;
      List<int>? unzippedSourceBytes;

      final stagingCheckingOs = _UnzipTrackingOsUtils(
        customUnzipWithFile: (File zipFile, Directory targetDir) {
          // Overwrite the original localZip while unzip is running.
          localZip.writeAsBytesSync(v2Bytes);
          unzippedSourcePath = zipFile.path;
          unzippedSourceBytes = zipFile.readAsBytesSync();
          targetDir.childFile('extracted.txt')
            ..createSync(recursive: true)
            ..writeAsStringSync('from staged copy');
        },
      );

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: localZip.uri,
            archiveFormat: ArchiveFormat.zip,
          ),
        ],
        cacheDir: cacheDir,
        extensionName: 'staged_ext',
        os: stagingCheckingOs,
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded();
      expect(unzippedSourcePath, isNot(equals(localZip.path)));
      expect(unzippedSourceBytes, equals(v1Bytes));
      expect(
        resolved['engine']?.path,
        cacheDir.childDirectory('staged_ext').childDirectory(v1Sha).childDirectory('engine').path,
      );
    });

    test('rejects missing local zip, directory local zip, and missing or symlinked executables in local zip', () async {
      final Directory dirNamedZip = fs.directory('/local/overrides/not_a_file.zip')
        ..createSync(recursive: true);
      final File missingZip = fs.file('/local/overrides/missing.zip');
      final File validZip = fs.file('/local/overrides/valid.zip')
        ..createSync(recursive: true)
        ..writeAsBytesSync(utf8.encode('local zip bytes'));

      final ExtensionArtifactManager missingManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: missingZip.uri,
            archiveFormat: ArchiveFormat.zip,
          ),
        ],
        cacheDir: fs.directory('/local_zip_err_cache'),
        extensionName: 'local_err_ext',
      ).artifactManager;
      await expectLater(
        missingManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('Local artifact "engine" for extension "local_err_ext" was not found'),
          ),
        ),
      );

      final ExtensionArtifactManager dirManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: Uri.file(dirNamedZip.path, windows: false),
            archiveFormat: ArchiveFormat.zip,
          ),
        ],
        cacheDir: fs.directory('/local_zip_err_cache'),
        extensionName: 'local_err_ext',
      ).artifactManager;
      await expectLater(
        dirManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('must be a file, not a directory'),
          ),
        ),
      );

      final symlinkOs = _UnzipTrackingOsUtils(
        customUnzip: (Directory targetDir) {
          fs.file('/outside/gen_snapshot')
            ..createSync(recursive: true)
            ..writeAsStringSync('outside');
          targetDir.childLink('gen_snapshot').createSync('/outside/gen_snapshot');
        },
      );
      final ExtensionArtifactManager symlinkManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'engine',
            localUri: validZip.uri,
            archiveFormat: ArchiveFormat.zip,
            executables: const <String>{'gen_snapshot'},
          ),
        ],
        cacheDir: fs.directory('/local_zip_err_cache'),
        extensionName: 'local_err_ext',
        os: symlinkOs,
      ).artifactManager;
      await expectLater(
        symlinkManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('must not be a symbolic link'),
          ),
        ),
      );
      expect(symlinkOs.chmods, isEmpty);
    });

    test(
      'applies chmod a+x to single-file LocalArtifactDependency with isExecutable on POSIX',
      () async {
        final localFs = LocalFileSystem.test(signals: Signals.test());
        final Directory tempDir = localFs.systemTempDirectory.createTempSync(
          'flutter_ext_local_exec_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final File localTool = tempDir.childFile('gen_snapshot')
          ..writeAsStringSync('#!/bin/sh\necho local\n');
        final trackingOs = _UnzipTrackingOsUtils();

        final ExtensionArtifactManager artifactManager = createHarness(
          artifacts: <ArtifactDependency>[
            ArtifactDependency.local(
              name: 'local_tool',
              localUri: localTool.uri,
              isExecutable: true,
            ),
          ],
          cacheDir: tempDir.childDirectory('unused_cache'),
          extensionName: 'local_exec_ext',
          fileSystem: localFs,
          os: trackingOs,
        ).artifactManager;

        final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
            .ensureArtifactsDownloaded();
        expect(resolved['local_tool']?.path, localTool.path);
        expect(trackingOs.chmods, <List<String>>[
          <String>[localTool.path, 'a+x'],
        ]);
      },
      skip: const LocalPlatform().isWindows, // [intended] POSIX file mode bits.
    );

    test('throws ToolExit when local artifact or stampUri is missing on disk', () async {
      final File localEngineBin = fs.file('/local/engine/out/host_debug_unopt/gen_snapshot')
        ..createSync(recursive: true)
        ..writeAsStringSync('local gen_snapshot binary');
      final Directory localEngineDir = fs.directory('/local/engine/out/host_debug_unopt')
        ..createSync(recursive: true);
      final File localEngineStamp = localEngineDir.childFile('.stamp');

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'local_gen_snapshot',
            localUri: localEngineBin.uri,
            hostPlatform: HostPlatform.linux_x64,
            targetPlatform: 'custom-embedder-arm64',
          ),
          ArtifactDependency.local(
            name: 'local_engine_dir',
            localUri: localEngineDir.uri,
            stampUri: localEngineStamp.uri,
            hostPlatform: HostPlatform.linux_x64,
            targetPlatform: 'custom-embedder-arm64',
          ),
        ],
        cacheDir: fs.directory('/unused_cache'),
        extensionName: 'local_ext',
      ).artifactManager;

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(
          targetPlatforms: const <String>{'custom-embedder-arm64'},
        ),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Stamp file for local artifact "local_engine_dir" for extension "local_ext" was not found at "/local/engine/out/host_debug_unopt/.stamp".',
            ),
          ),
        ),
      );

      localEngineStamp.writeAsStringSync('stamp_v2');
      localEngineBin.deleteSync();
      await expectLater(
        artifactManager.ensureArtifactsDownloaded(
          targetPlatforms: const <String>{'custom-embedder-arm64'},
        ),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Local artifact "local_gen_snapshot" for extension "local_ext" was not found at "/local/engine/out/host_debug_unopt/gen_snapshot".',
            ),
          ),
        ),
      );
    });

    test('throws ToolExit when local artifact uses host-bearing UNC URI on POSIX', () async {
      final ExtensionArtifactManager uncManager = createHarness(
        artifacts: <ArtifactDependency>[
          ArtifactDependency.local(
            name: 'unc_engine',
            localUri: Uri.directory(r'\\server\share\out\engine', windows: true),
            hostPlatform: HostPlatform.linux_x64,
          ),
        ],
        cacheDir: fs.directory('/unused_cache'),
        extensionName: 'unc_ext',
      ).artifactManager;

      await expectLater(
        uncManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains('host-bearing file URIs are only supported on Windows'),
          ),
        ),
      );
    });

    test(
      'ToolDependencies.bootstrap wires httpClientFactory lazily into ExtensionArtifactManager',
      () async {
        final List<int> content = utf8.encode('factory payload');
        final contentSha256 = sha256.convert(content).toString();
        final ExtensionEntryPoint entryPoint = _createArtifactEntryPoint(
          artifacts: <ArtifactDependency>[
            _remoteArtifact('factory_bin', contentSha256, hostPlatform: null),
          ],
          extensionName: 'multi_ext',
          // Match any host platform.
          supportedPlatforms: null,
        );

        var factoryCallCount = 0;
        var downloadCount = 0;
        final createdClients = <_FakeHttpClient>[];
        final shutdownHooks = ShutdownHooks();
        final ToolDependencies deps = await ToolDependencies.bootstrap(
          analytics: const NoOpAnalytics(),
          botDetector: const FakeBotDetector(true),
          cache: FakeCache(engineRevision: 'engine_rev_123', fileSystem: fs),
          featureFlags: TestFeatureFlags(isToolExtensionsEnabled: true),
          flutterVersion: FakeFlutterVersion(),
          fs: fs,
          httpClientFactory: () {
            factoryCallCount++;
            final client = _FakeHttpClient((Uri url) async {
              downloadCount++;
              return _FakeHttpClientResponse(HttpStatus.ok, content);
            });
            createdClients.add(client);
            return client;
          },
          logger: logger,
          platform: FakePlatform(
            environment: const <String, String>{'DART_DATA_HOME': '/dart_data'},
          ),
          processManager: FakeProcessManager.any(),
          shutdownHooks: shutdownHooks,
          stdio: FakeStdio(),
          templateRenderer: FakeTemplateRenderer(),
        );
        var shutdownHooksRun = false;
        addTearDown(() async {
          if (!shutdownHooksRun) {
            await shutdownHooks.runShutdownHooks(logger);
          }
        });

        expect(factoryCallCount, 0);
        await deps.extensionManager.initialize(entryPoints: <ExtensionEntryPoint>[entryPoint]);

        final ExtensionArtifactManager artifactManager = deps.extensionArtifactManager!;
        // Disposing before any download does not instantiate an HttpClient.
        artifactManager.dispose();
        expect(factoryCallCount, 0);

        final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
            .ensureArtifactsDownloaded();
        expect(factoryCallCount, 1);
        expect(downloadCount, 1);
        expect(fs.file(resolved['factory_bin']!.path).readAsBytesSync(), equals(content));

        // Re-downloading reuses the lazily created HttpClient instance.
        await artifactManager.ensureArtifactsDownloaded(force: true);
        expect(factoryCallCount, 1);
        expect(downloadCount, 2);

        shutdownHooksRun = true;
        await shutdownHooks.runShutdownHooks(logger);
        expect(createdClients.single.closed, isTrue);
      },
    );

    test('surfaces ToolExtensionException (-32001) via ToolExit on targeted calls while warning and continuing on aggregate precache', () async {
      final List<int> content = utf8.encode('healthy payload');
      final contentSha256 = sha256.convert(content).toString();
      var downloadCount = 0;

      final ExtensionArtifactManager artifactManager = createHarness(
        cache: FakeCache(engineRevision: 'engine_rev_123', fileSystem: fs),
        cacheDir: fs.directory('/domain_error_cache'),
        entryPoints: <ExtensionEntryPoint>[
          _createArtifactEntryPoint(
            extensionName: 'failing_ext',
            services: <ToolExtensionService>[
              _ThrowingArtifactService(
                'No prebuilt binaries published for engine revision engine_rev_123.',
              ),
            ],
          ),
          _createArtifactEntryPoint(
            artifacts: <ArtifactDependency>[_remoteArtifact('healthy_bin', contentSha256)],
            extensionName: 'healthy_ext',
          ),
        ],
        httpClient: _FakeHttpClient((Uri url) async {
          downloadCount++;
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
      ).artifactManager;

      // Aggregate precache (`extensionName: null`) finishes healthy extensions and
      // surfaces ToolExtensionException via ToolExit instead of exiting 0 with a warning.
      await expectLater(
        artifactManager.ensureArtifactsDownloaded(),
        throwsA(
          isA<ToolExit>()
              .having(
                (ToolExit e) => e.message,
                'message',
                contains(
                  'Failed to query artifacts from extension (package:failing_ext): '
                  'No prebuilt binaries published for engine revision engine_rev_123.',
                ),
              )
              .having(
                (ToolExit e) => e.message,
                'no ToolExtensionException prefix',
                isNot(contains('ToolExtensionException')),
              )
              .having(
                (ToolExit e) => e.message,
                'no RpcException prefix',
                isNot(contains('RpcException')),
              )
              .having((ToolExit e) => e.message, 'no error code', isNot(contains('-32001'))),
        ),
      );
      expect(downloadCount, 1);
      expect(
        fs.file('/domain_error_cache/healthy_ext/$contentSha256/healthy_bin').existsSync(),
        isTrue,
      );
      expect(logger.warningText, isEmpty);

      // Targeted build/run (`extensionName: 'failing_ext'`) surfaces ToolExit.
      await expectLater(
        artifactManager.ensureArtifactsDownloaded(
          artifactNames: const <String>{'custom_bin'},
          extensionName: 'failing_ext',
        ),
        throwsA(
          isA<ToolExit>()
              .having(
                (ToolExit e) => e.message,
                'message',
                contains(
                  'Failed to query artifacts from extension (package:failing_ext): '
                  'No prebuilt binaries published for engine revision engine_rev_123.',
                ),
              )
              .having(
                (ToolExit e) => e.message,
                'no ToolExtensionException prefix',
                isNot(contains('ToolExtensionException')),
              )
              .having(
                (ToolExit e) => e.message,
                'no RpcException prefix',
                isNot(contains('RpcException')),
              ),
        ),
      );
    });

    test('fails fast on malformed listRequiredArtifacts payload for targeted calls and failOnError precache while warning on default aggregate precache', () async {
      void malformedEntryPoint(SendPort sendPort) {
        final channel = IsolateChannel<Object?>.connectSend(sendPort);
        final peer = json_rpc.Peer.withoutJson(channel)
          ..registerMethod(ToolExtensionEntryPoint.getCapabilitiesMethod, (json_rpc.Parameters _) {
            return const ToolExtensionCapabilities(
              extensionName: 'malformed_ext',
              services: <String>[ArtifactService.serviceNamespace],
              supportedPlatforms: <String>{'linux'},
            ).toMap();
          })
          ..registerMethod(ArtifactService.listRequiredArtifactsMethod, (json_rpc.Parameters _) {
            return 'not-a-list';
          });
        unawaited(peer.listen());
      }

      final ExtensionArtifactManager artifactManager = createHarness(
        cacheDir: fs.directory('/malformed_cache'),
        entryPoints: <ExtensionEntryPoint>[malformedEntryPoint],
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> precached = await artifactManager
          .ensureArtifactsDownloaded();
      expect(precached, isEmpty);
      expect(
        logger.warningText,
        contains(
          'Failed to query artifacts from extension (package:malformed_ext): '
          'FormatException: Invalid artifact dependency list',
        ),
      );

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(failOnError: true),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Failed to query artifacts from extension (package:malformed_ext): '
              'FormatException: Invalid artifact dependency list',
            ),
          ),
        ),
      );

      await expectLater(
        artifactManager.ensureArtifactsDownloaded(
          artifactNames: const <String>{'custom_bin'},
          extensionName: 'malformed_ext',
        ),
        throwsA(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            contains(
              'Failed to query artifacts from extension (package:malformed_ext): '
              'FormatException: Invalid artifact dependency list',
            ),
          ),
        ),
      );
    });

    test('warns naming (package:<extension_name>) and skips artifacts colliding with built-in artifacts', () async {
      final List<int> content = utf8.encode('custom sdk payload');
      final contentSha256 = sha256.convert(content).toString();
      final downloadedUrls = <Uri>[];

      final ExtensionArtifactManager artifactManager = createHarness(
        artifacts: <ArtifactDependency>[
          _remoteArtifact(
            BuiltInArtifacts.icuData.name,
            contentSha256,
            url: 'https://example.com/custom_icudtl.dat',
          ),
          _remoteArtifact(
            BuiltInHostArtifacts.impellerc.name,
            contentSha256,
            url: 'https://example.com/custom_impellerc',
          ),
          _remoteArtifact(
            'linuxHeaders',
            contentSha256,
            url: 'https://example.com/custom_linux_headers.zip',
          ),
          _remoteArtifact('custom_embedder_sdk', contentSha256),
        ],
        cacheDir: fs.directory('/builtin_collision_cache'),
        extensionName: 'colliding_ext',
        httpClient: _FakeHttpClient((Uri url) async {
          downloadedUrls.add(url);
          return _FakeHttpClientResponse(HttpStatus.ok, content);
        }),
      ).artifactManager;

      final Map<String, ResolvedExtensionArtifact> resolved = await artifactManager
          .ensureArtifactsDownloaded(
            artifactNames: const <String>{'custom_embedder_sdk'},
            extensionName: 'colliding_ext',
          );
      expect(downloadedUrls, <Uri>[Uri.parse('https://example.com/custom_embedder_sdk')]);
      expect(resolved.keys, equals(const <String>{'custom_embedder_sdk'}));
      for (final builtInName in <String>[
        BuiltInArtifacts.icuData.name,
        BuiltInHostArtifacts.impellerc.name,
        'linuxHeaders',
      ]) {
        expect(
          logger.warningText,
          contains(
            'Skipping custom artifact "$builtInName" from extension '
            '(package:colliding_ext) because it collides with a built-in artifact.',
          ),
        );
      }
    });
  });
}

class _UnzipTrackingOsUtils extends FakeOperatingSystemUtils {
  _UnzipTrackingOsUtils({
    this.customUnzip,
    this.customUnzipWithFile,
    this.extractedFiles = const <String>['extracted.txt'],
  });

  final void Function(Directory targetDirectory)? customUnzip;
  final void Function(File zipFile, Directory targetDirectory)? customUnzipWithFile;
  final List<String> extractedFiles;
  int unzipCount = 0;

  @override
  void makeExecutable(File file) => chmod(file, 'a+x');

  @override
  void unzip(File file, Directory targetDirectory) {
    unzipCount++;
    if (customUnzipWithFile case final void Function(File, Directory) callback) {
      callback(file, targetDirectory);
      return;
    }
    if (customUnzip case final void Function(Directory) callback) {
      callback(targetDirectory);
      return;
    }
    for (final String relativePath in extractedFiles) {
      targetDirectory.fileSystem.file(
          targetDirectory.fileSystem.path.joinAll(<String>[
            targetDirectory.path,
            ...relativePath.split('/'),
          ]),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('extracted');
    }
  }
}

final class _RecordingExtensionManager extends FakeExtensionManager {
  bool? lastIncludeWorkspaceMembers;
  Set<String>? lastRequiredServices;

  @override
  List<ExtensionConnection> get connections => const <ExtensionConnection>[];

  @override
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {
    lastIncludeWorkspaceMembers = includeWorkspaceMembers;
    lastRequiredServices = requiredServices;
  }
}

final class _ThrowingInitExtensionManager extends FakeExtensionManager {
  _ThrowingInitExtensionManager(this._onInit);

  final void Function() _onInit;

  @override
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {
    _onInit();
  }
}

class _FakeHttpClient extends Fake implements HttpClient {
  _FakeHttpClient(this._handler);

  final Future<_FakeHttpClientResponse> Function(Uri url) _handler;
  bool closed = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeHttpClientRequest(url, _handler);

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

class _FakeHttpClientRequest extends Fake implements HttpClientRequest {
  _FakeHttpClientRequest(this._url, this._handler);

  final Uri _url;
  final Future<_FakeHttpClientResponse> Function(Uri url) _handler;

  @override
  Future<HttpClientResponse> close() => _handler(_url);
}

class _FakeHttpClientResponse extends Stream<List<int>> with Fake implements HttpClientResponse {
  _FakeHttpClientResponse(this.statusCode, this._bytes);

  @override
  final int statusCode;

  final List<int> _bytes;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[_bytes])
        .listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }
}
