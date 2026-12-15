// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dwds/dwds.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/isolated/release_asset_server.dart';
import 'package:flutter_tools/src/isolated/web_asset_server.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/devfs_proxy.dart';
import 'package:flutter_tools/src/web/web_constants.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:shelf/shelf.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

const kTransparentImage = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
];

final Platform platform = FakePlatform(environment: <String, String>{'HOME': '/'});

void main() {
  late FileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fileSystem.file('lib/main.dart').createSync(recursive: true);
    fileSystem.file('web/index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('hello');
    fileSystem.file('build/flutter_assets/foo.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    fileSystem.file('build/flutter_assets/bar')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);
  });

  test('release asset server serves correct mime type and content length for png', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    fileSystem.file('build/web/assets/foo.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/assets/foo.png')),
    );

    expect(response.headers, <String, String>{
      'Content-Type': 'image/png',
      'Cross-Origin-Resource-Policy': 'cross-origin',
      'Access-Control-Allow-Origin': '*',
      'content-length': '64',
    });
  });

  test('release asset server serves correct mime type and content length for JavaScript', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    fileSystem.file('build/web/assets/foo.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('function main() {}');
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/assets/foo.js')),
    );

    expect(response.headers, <String, String>{
      'Content-Type': 'text/javascript',
      'Cross-Origin-Resource-Policy': 'cross-origin',
      'Access-Control-Allow-Origin': '*',
      'content-length': '18',
    });
  });

  test('release asset server serves correct mime type and content length for html', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    fileSystem.file('build/web/assets/foo.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('<!doctype html><html></html>');
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/assets/foo.html')),
    );

    expect(response.headers, <String, String>{
      'Content-Type': 'text/html',
      'Cross-Origin-Resource-Policy': 'cross-origin',
      'Access-Control-Allow-Origin': '*',
      'content-length': '28',
    });
  });

  test('release asset server serves content from flutter root', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    fileSystem.file('flutter/bar.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() { }');
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/flutter/bar.dart')),
    );

    expect(response.statusCode, HttpStatus.ok);
  });

  test('release asset server serves content from project directory', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    fileSystem.file('bar.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() { }');
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/bar.dart')),
    );

    expect(response.statusCode, HttpStatus.ok);
  });

  test(
    'release asset server does not serve non-source files from the project or flutter root',
    () async {
      final assetServer = ReleaseAssetServer(
        Uri.base,
        fileSystem: fileSystem,
        platform: platform,
        flutterRoot: '/flutter',
        webBuildDirectory: 'build/web',
        needsCoopCoep: false,
      );
      // The build output (index.html) is the fallback response for anything
      // that is not served directly.
      fileSystem.file('build/web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('<html></html>');

      // Files that may legitimately be requested for source-map resolution.
      fileSystem.file('lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() { }');
      fileSystem.file('flutter/packages/flutter/lib/widget.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// sdk source');

      // Files in the project root and flutter root that should not be served.
      fileSystem.file('.env')
        ..createSync(recursive: true)
        ..writeAsStringSync('API_KEY=super-secret');
      fileSystem.file('android/key.properties')
        ..createSync(recursive: true)
        ..writeAsStringSync('storePassword=hunter2');
      fileSystem.file('flutter/bin/internal/engine.version')
        ..createSync(recursive: true)
        ..writeAsStringSync('deadbeef');

      // Source files referenced by source maps are still served from the
      // project and flutter roots.
      for (final path in <String>['lib/main.dart', 'flutter/packages/flutter/lib/widget.dart']) {
        final Response response = await assetServer.handle(
          Request('GET', Uri.parse('http://localhost:8080/$path')),
        );
        expect(response.statusCode, HttpStatus.ok, reason: '"$path" should be served');
        expect(
          await response.readAsString(),
          isNot('<html></html>'),
          reason: '"$path" should be served, not the index.html fallback',
        );
      }

      // Unrelated files in the project/flutter roots fall through to the
      // index.html fallback instead of being served.
      for (final path in <String>[
        '.env',
        'android/key.properties',
        'flutter/bin/internal/engine.version',
      ]) {
        final Response response = await assetServer.handle(
          Request('GET', Uri.parse('http://localhost:8080/$path')),
        );
        expect(
          await response.readAsString(),
          '<html></html>',
          reason: '"$path" should not be served and should return the index.html fallback',
        );
      }
    },
  );

  test('release asset server does not serve an absolute reference on Windows', () async {
    final windowsFileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
    final windowsPlatform = FakePlatform(
      operatingSystem: 'windows',
      environment: <String, String>{},
    );
    windowsFileSystem.file(r'C:\project\build\web\index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('<html></html>');
    windowsFileSystem.file(r'C:\Windows\win.ini')
      ..createSync(recursive: true)
      ..writeAsStringSync('[secret]');
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: windowsFileSystem,
      platform: windowsPlatform,
      flutterRoot: r'C:\flutter',
      webBuildDirectory: r'C:\project\build\web',
      needsCoopCoep: false,
    );

    for (final path in <String>['file:///C:/Windows/win.ini', 'C:/Windows/win.ini']) {
      final Response response = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/$path')),
      );
      expect(
        await response.readAsString(),
        '<html></html>',
        reason: '"$path" should not be served and should return the index.html fallback',
      );
    }

    // Behind a base path the colon is no longer in the first segment, so it
    // reaches the handler unencoded.
    final prefixed = ReleaseAssetServer(
      Uri.base,
      fileSystem: windowsFileSystem,
      platform: windowsPlatform,
      flutterRoot: r'C:\flutter',
      webBuildDirectory: r'C:\project\build\web',
      needsCoopCoep: false,
      basePath: 'my_app',
    );
    for (final path in <String>['file:///C:/Windows/win.ini', 'C:/Windows/win.ini']) {
      final Response response = await prefixed.handle(
        Request('GET', Uri.parse('http://localhost:8080/my_app/$path')),
      );
      expect(
        await response.readAsString(),
        '<html></html>',
        reason: '"/my_app/$path" should not be served',
      );
    }
  });

  test('release asset server serves nested build output paths', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: false,
    );
    // A colon is only meaningful in the first segment of a relative reference,
    // so it stays usable in an asset name.
    for (final path in <String>['assets/fonts/MyFont-Regular.ttf', 'assets/a:b.png']) {
      fileSystem.file('build/web/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync('asset bytes');
      final Response response = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/$path')),
      );
      expect(response.statusCode, HttpStatus.ok, reason: '"$path" should be served');
      expect(await response.readAsString(), 'asset bytes', reason: '"$path" should be served');
    }
  });

  test('release asset server serves html content with COOP/COEP headers when specified', () async {
    final assetServer = ReleaseAssetServer(
      Uri.base,
      fileSystem: fileSystem,
      platform: platform,
      flutterRoot: '/flutter',
      webBuildDirectory: 'build/web',
      needsCoopCoep: true,
    );
    fileSystem.file('build/web/index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('<html></html>');
    final Response response = await assetServer.handle(
      Request('GET', Uri.parse('http://localhost:8080/index.html')),
    );

    expect(response.statusCode, HttpStatus.ok);
    final Map<String, String> headers = response.headers;
    for (final MapEntry<String, String> entry in kCrossOriginIsolationHeaders.entries) {
      expect(headers, containsPair(entry.key, entry.value));
    }
  });

  test(
    'release asset server serves html content without COOP/COEP headers when specified',
    () async {
      final assetServer = ReleaseAssetServer(
        Uri.base,
        fileSystem: fileSystem,
        platform: platform,
        flutterRoot: '/flutter',
        webBuildDirectory: 'build/web',
        needsCoopCoep: false,
      );
      fileSystem.file('build/web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('<html></html>');
      final Response response = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/index.html')),
      );

      expect(response.statusCode, HttpStatus.ok);
      final Map<String, String> headers = response.headers;
      expect(headers.containsKey('Cross-Origin-Opener-Policy'), false);
      expect(headers.containsKey('Cross-Origin-Embedder-Policy'), false);
    },
  );

  group('WebAssetServer', () {
    test('serves with COOP/COEP headers when crossOriginIsolation is true', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          crossOriginIsolation: true,
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.defaultResponseHeaders['Cross-Origin-Opener-Policy'], ['same-origin']);
      expect(server.defaultResponseHeaders['Cross-Origin-Embedder-Policy'], ['credentialless']);
    });

    test('serves without COOP/COEP headers when crossOriginIsolation is false', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.defaultResponseHeaders['Cross-Origin-Opener-Policy'], isNull);
      expect(server.defaultResponseHeaders['Cross-Origin-Embedder-Policy'], isNull);
    });

    test('serves with COOP/COEP headers when web renderer is skwasm', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          crossOriginIsolation: true,
          renderer: WebRendererMode.skwasm,
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.defaultResponseHeaders['Cross-Origin-Opener-Policy'], ['same-origin']);
      expect(server.defaultResponseHeaders['Cross-Origin-Embedder-Policy'], ['credentialless']);
    });

    test('serves without COOP/COEP headers when web renderer is not skwasm', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.defaultResponseHeaders['Cross-Origin-Opener-Policy'], isNull);
      expect(server.defaultResponseHeaders['Cross-Origin-Embedder-Policy'], isNull);
    });

    test('sets basePath from baseHref config', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          devServerConfig: WebDevServerConfig(baseHref: '/preview/'),
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.basePath, 'preview');
    });

    test('basePath defaults to empty when baseHref is not provided', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      expect(server.basePath, isEmpty);
    });

    test('isReady is completed by markReady() or dispose()', () async {
      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      var serverReady = false;
      unawaited(server.isReady.then((_) => serverReady = true));
      expect(serverReady, false);

      server.markReady();
      await pumpEventQueue();
      expect(serverReady, true);

      final WebAssetServer server2 = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      var server2Ready = false;
      unawaited(server2.isReady.then((_) => server2Ready = true));
      expect(server2Ready, false);

      await server2.dispose();
      await pumpEventQueue();
      expect(server2Ready, true);
    });

    test('pauses requests until markReady() is called', () async {
      fileSystem.file('build/web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('hello');

      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.release,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          crossOriginIsolation: false,
          renderer: WebRendererMode.canvaskit,
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
          useWasm: true,
        ),
        useLocalCanvasKit: false,
      );

      final client = HttpClient();
      try {
        final Future<HttpClientResponse> responseFuture = client
            .getUrl(Uri.parse('http://localhost:${server.selectedPort}/'))
            .then((HttpClientRequest request) => request.close());

        var responseReceived = false;
        unawaited(responseFuture.then((_) => responseReceived = true));

        // Pump events to ensure request is in flight.
        await pumpEventQueue();
        expect(responseReceived, false);

        server.markReady();

        final HttpClientResponse response = await responseFuture;
        expect(response.statusCode, HttpStatus.ok);
        expect(await utf8.decoder.bind(response).join(), 'hello');
      } finally {
        client.close();
        await server.dispose();
      }
    });

    test(
      'serves assets with exact key and does not serve non-source project files as assets',
      () async {
        final WebAssetServer server = await WebAssetServer.start(
          null,
          null,
          BuildInfo.debug,
          false,
          const DartDevelopmentServiceConfiguration(enable: false),
          Uri.base,
          null,
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(),
            cache: Cache.test(processManager: FakeProcessManager.any()),
            config: Config.test(),
            fs: fileSystem,
            flutterVersion: FakeFlutterVersion(),
            logger: BufferLogger.test(),
            platform: platform,
          ),
          webConfig: const WebDebugConfig(
            useSseForDebugBackend: false,
            useSseForDebugProxy: false,
            useSseForInjectedClient: false,
          ),
          useLocalCanvasKit: false,
          testMode: true,
        );

        // Project source file exists in assets/ directory.
        fileSystem.file('assets/my_asset.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('project file');

        // Built asset exists in build/flutter_assets/assets/my_asset.txt.
        fileSystem.file('build/flutter_assets/assets/my_asset.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('built asset');

        // Correct key 'assets/my_asset.txt' (URL /assets/assets/my_asset.txt) succeeds.
        final Response validResponse = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/assets/assets/my_asset.txt')),
        );
        expect(validResponse.statusCode, HttpStatus.ok);
        expect(await validResponse.readAsString(), 'built asset');

        // Incorrect key 'my_asset.txt' (URL /assets/my_asset.txt) must return 404.
        final Response invalidResponse = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/assets/my_asset.txt')),
        );
        expect(invalidResponse.statusCode, HttpStatus.notFound);

        // Legitimate source files (e.g. lib/main.dart) are served for debugging.
        fileSystem.file('lib/main.dart').writeAsStringSync('void main() {}');
        final Response dartSourceResponse = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/lib/main.dart')),
        );
        expect(dartSourceResponse.statusCode, HttpStatus.ok);
        expect(await dartSourceResponse.readAsString(), 'void main() {}');
      },
    );

    test('serves assets from configured build-dir', () async {
      final config = Config.test()..setValue('build-dir', 'out');
      fileSystem.file('out/flutter_assets/assets/custom_dir_asset.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('custom dir asset');

      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          config: config,
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      final Response response = await server.handleRequest(
        Request('GET', Uri.parse('http://localhost:8080/assets/assets/custom_dir_asset.txt')),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(await response.readAsString(), 'custom dir asset');
    });

    test('does not expose reserved files through normalized or encoded paths', () async {
      fileSystem.file('HostArtifact.flutterJsDirectory/flutter.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// loader');
      fileSystem.file('web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('hello');
      fileSystem.file('web/flavors/staging/robots.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('staging');

      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        BuildInfo.debug,
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: FakePlatform(operatingSystem: 'macos'),
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      for (final path in <String>[
        'flavors/staging/robots.txt',
        './flavors/staging/robots.txt',
        'foo/../flavors/staging/robots.txt',
        '%66lavors/staging/robots.txt',
        'FLAVORS/staging/robots.txt',
        'flavors/client-route',
      ]) {
        final Response response = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/$path')),
        );
        expect(response.statusCode, HttpStatus.ok, reason: path);
        expect(await response.readAsString(), contains('hello'), reason: path);
      }

      // A case-sensitive macOS volume can have a distinct public directory.
      fileSystem.file('web/FLAVORS/public.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('public');
      final Response response = await server.handleRequest(
        Request('GET', Uri.parse('http://localhost:8080/FLAVORS/public.txt')),
      );
      expect(await response.readAsString(), 'public');
    });

    test('serves the flavor version of a web resource at the shared path', () async {
      fileSystem.file('web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('hello');
      fileSystem.file('web/robots.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('shared');
      fileSystem.file('web/flavors/staging/robots.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('staging');

      fileSystem.file('web/flavors/staging/flavors/public.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('public');

      final WebAssetServer server = await WebAssetServer.start(
        null,
        null,
        const BuildInfo(
          BuildMode.debug,
          'staging',
          trackWidgetCreation: true,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        false,
        const DartDevelopmentServiceConfiguration(enable: false),
        Uri.base,
        null,
        toolContext: FakeToolContext(
          artifacts: Artifacts.test(),
          config: Config.test(),
          fs: fileSystem,
          flutterVersion: FakeFlutterVersion(),
          logger: BufferLogger.test(),
          platform: platform,
        ),
        webConfig: const WebDebugConfig(
          useSseForDebugBackend: false,
          useSseForDebugProxy: false,
          useSseForInjectedClient: false,
        ),
        useLocalCanvasKit: false,
        testMode: true,
      );

      final Response response = await server.handleRequest(
        Request('GET', Uri.parse('http://localhost:8080/robots.txt')),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(await response.readAsString(), 'staging');
      final Response nested = await server.handleRequest(
        Request('GET', Uri.parse('http://localhost:8080/flavors/public.txt')),
      );
      expect(nested.statusCode, HttpStatus.ok);
      expect(await nested.readAsString(), 'public');
    });

    group('on Windows', () {
      late FileSystem windowsFileSystem;
      late Platform windowsPlatform;

      setUp(() {
        windowsFileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        windowsPlatform = FakePlatform(
          operatingSystem: 'windows',
          environment: <String, String>{'HOME': r'C:\Users\test'},
        );
        windowsFileSystem.file('lib/main.dart').createSync(recursive: true);
        windowsFileSystem.file('web/index.html')
          ..createSync(recursive: true)
          ..writeAsStringSync('hello');
      });

      test('serves assets with exact key on Windows filesystem', () async {
        final WebAssetServer server = await WebAssetServer.start(
          null,
          null,
          BuildInfo.debug,
          false,
          const DartDevelopmentServiceConfiguration(enable: false),
          Uri.base,
          null,
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(),
            cache: Cache.test(processManager: FakeProcessManager.any()),
            config: Config.test(),
            fs: windowsFileSystem,
            flutterVersion: FakeFlutterVersion(),
            logger: BufferLogger.test(),
            platform: windowsPlatform,
          ),
          webConfig: const WebDebugConfig(
            useSseForDebugBackend: false,
            useSseForDebugProxy: false,
            useSseForInjectedClient: false,
          ),
          useLocalCanvasKit: false,
          testMode: true,
        );

        // Project source file exists in assets/ directory.
        windowsFileSystem.file(r'assets\my_asset.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('project file');

        // Built asset exists in build/flutter_assets/assets/my_asset.txt.
        windowsFileSystem.file(r'build\flutter_assets\assets\my_asset.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('built asset');

        // Correct key 'assets/my_asset.txt' (URL /assets/assets/my_asset.txt) succeeds.
        final Response validResponse = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/assets/assets/my_asset.txt')),
        );
        expect(validResponse.statusCode, HttpStatus.ok);
        expect(await validResponse.readAsString(), 'built asset');

        // Incorrect key 'my_asset.txt' (URL /assets/my_asset.txt) must return 404.
        final Response invalidResponse = await server.handleRequest(
          Request('GET', Uri.parse('http://localhost:8080/assets/my_asset.txt')),
        );
        expect(invalidResponse.statusCode, HttpStatus.notFound);
      });
    });
    test('release asset server returns 404 for missing static file asset requests across all static cases', () async {
      final assetServer = ReleaseAssetServer(
        Uri.base,
        fileSystem: fileSystem,
        platform: platform,
        flutterRoot: '/flutter',
        webBuildDirectory: 'build/web',
        needsCoopCoep: true,
      );

      // Populate build/web with index.html only
      fileSystem.file('build/web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('<html></html>');

      // Case 1: assets/ prefix missing
      final Response assetsResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/assets/icons/missing.png')),
      );
      expect(assetsResponse.statusCode, equals(404));

      // Case 2: canvaskit/ prefix missing
      final Response canvaskitResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/canvaskit/skwasm.wasm')),
      );
      expect(canvaskitResponse.statusCode, equals(404));

      // Case 3: *.wasm file missing
      final Response wasmResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/main.dart.wasm')),
      );
      expect(wasmResponse.statusCode, equals(404));

      // Case 4: *.mjs file missing
      final Response mjsResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/main.dart.mjs')),
      );
      expect(mjsResponse.statusCode, equals(404));

      // Case 5: *.js file missing
      final Response jsResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/main.dart.js')),
      );
      expect(jsResponse.statusCode, equals(404));

      // Case 6: *.css file missing
      final Response cssResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/styles.css')),
      );
      expect(cssResponse.statusCode, equals(404));

      // Case 7: *.json file missing
      final Response jsonResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/manifest.json')),
      );
      expect(jsonResponse.statusCode, equals(404));

      // Case 8: *.ico file missing
      final Response icoResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/favicon.ico')),
      );
      expect(icoResponse.statusCode, equals(404));

      // Case 9: *.map file missing
      final Response mapResponse = await assetServer.handle(
        Request('GET', Uri.parse('http://localhost:8080/main.dart.js.map')),
      );
      expect(mapResponse.statusCode, equals(404));
    });

    test('release asset server serves index.html SPA fallback for route paths without file extensions', () async {
      final assetServer = ReleaseAssetServer(
        Uri.base,
        fileSystem: fileSystem,
        platform: platform,
        flutterRoot: '/flutter',
        webBuildDirectory: 'build/web',
        needsCoopCoep: false,
      );

      fileSystem.file('build/web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('<html>index</html>');

      // Client-side route paths like /settings, /assets, or /canvaskit must fall back to index.html
      for (final route in <String>['/settings', '/assets', '/canvaskit']) {
        final Response routeResponse = await assetServer.handle(
          Request('GET', Uri.parse('http://localhost:8080$route')),
        );

        expect(routeResponse.statusCode, equals(200));
        expect(routeResponse.headers['Content-Type'], equals('text/html'));
        expect(await routeResponse.readAsString(), equals('<html>index</html>'));
      }
    });

    for (final (String label, BuildInfo buildInfo, bool isWasm, WebRendererMode webRenderer)
        in <(String, BuildInfo, bool, WebRendererMode)>[
          ('debug with isWasm: true', BuildInfo.debug, true, WebRendererMode.skwasm),
          ('release with isWasm: false', BuildInfo.release, false, WebRendererMode.canvaskit),
        ]) {
      test('applies proxy rules instead of falling back to index.html ($label)', () async {
        fileSystem.file('build/web/index.html')
          ..createSync(recursive: true)
          ..writeAsStringSync('<html>index</html>');

        final HttpServer backendServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        backendServer.listen((HttpRequest request) async {
          if (request.uri.path == '/get') {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', 'application/json')
              ..write('{"method":"${request.method}","proxied":true}');
            await request.response.close();
          } else {
            request.response.statusCode = HttpStatus.notFound;
            await request.response.close();
          }
        });

        final logger = BufferLogger.test();
        WebAssetServer? server;
        final client = HttpClient();
        try {
          server = await WebAssetServer.start(
            null,
            null,
            buildInfo,
            false,
            const DartDevelopmentServiceConfiguration(enable: false),
            Uri.base,
            null,
            toolContext: FakeToolContext(
              artifacts: Artifacts.test(),
              cache: Cache.test(processManager: FakeProcessManager.any()),
              config: Config.test(),
              fs: fileSystem,
              flutterVersion: FakeFlutterVersion(),
              logger: logger,
              platform: platform,
            ),
            webConfig: WebDebugConfig(
              crossOriginIsolation: false,
              devServerConfig: WebDevServerConfig(
                proxy: <ProxyRule>[
                  PrefixProxyRule(
                    prefix: '/get',
                    target: 'http://localhost:${backendServer.port}/',
                  ),
                ],
              ),
              renderer: webRenderer,
              useSseForDebugBackend: false,
              useSseForDebugProxy: false,
              useSseForInjectedClient: false,
              useWasm: isWasm,
            ),
            useLocalCanvasKit: false,
          );
          server.markReady();

          // 1. Proxied GET request should reach backendServer instead of returning index.html.
          final HttpClientRequest getRequest = await client.getUrl(
            Uri.parse('http://localhost:${server.selectedPort}/get'),
          );
          final HttpClientResponse getResponse = await getRequest.close();
          expect(getResponse.statusCode, HttpStatus.ok);
          expect(await utf8.decoder.bind(getResponse).join(), '{"method":"GET","proxied":true}');
          expect(
            logger.statusText,
            contains(
              '[proxyMiddleware] Matched "/get". '
              'Requesting "http://localhost:${backendServer.port}/get"',
            ),
          );

          // 2. Proxied POST request should also be forwarded instead of 404ing in ReleaseAssetServer.
          final HttpClientRequest postRequest = await client.postUrl(
            Uri.parse('http://localhost:${server.selectedPort}/get'),
          );
          final HttpClientResponse postResponse = await postRequest.close();
          expect(postResponse.statusCode, HttpStatus.ok);
          expect(await utf8.decoder.bind(postResponse).join(), '{"method":"POST","proxied":true}');

          // 3. Unmatched SPA route still falls back to index.html.
          final HttpClientRequest spaRequest = await client.getUrl(
            Uri.parse('http://localhost:${server.selectedPort}/unmatched-route'),
          );
          final HttpClientResponse spaResponse = await spaRequest.close();
          expect(spaResponse.statusCode, HttpStatus.ok);
          expect(await utf8.decoder.bind(spaResponse).join(), '<html>index</html>');
        } finally {
          client.close();
          await server?.dispose();
          await backendServer.close(force: true);
        }
      });
    }
  });
}
