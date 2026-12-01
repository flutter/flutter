// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' hide Directory, File;
import 'dart:typed_data';

import 'package:dwds/dwds.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/flutter_cache.dart';
import 'package:flutter_tools/src/isolated/devfs_web.dart';
import 'package:flutter_tools/src/isolated/release_asset_server.dart';
import 'package:flutter_tools/src/isolated/web_asset_server.dart';
import 'package:flutter_tools/src/isolated/web_server_utilities.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/module_metadata.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/web_template.dart';
import 'package:logging/logging.dart' as logging;
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:shelf/shelf.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fake_web_devfs.dart';
import '../../src/fakes.dart';
import '../../src/throwing_pub.dart';

/// Concrete test implementation of [WebAssetServerContext].
class _TestWebAssetServerContext({
  @override required final Artifacts artifacts,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FlutterVersion flutterVersion,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
}) implements WebAssetServerContext;

const kTransparentImage = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
];

void main() {
  late WebAssetServer webAssetServer;
  late ReleaseAssetServer releaseAssetServer;
  final Platform linux = FakePlatform(environment: <String, String>{});
  late PackageConfig packages;
  final Platform windows = FakePlatform(
    operatingSystem: 'windows',
    environment: <String, String>{},
  );
  late FakeHttpServer httpServer;
  late BufferLogger logger;
  late Artifacts artifacts;
  late Cache cache;
  late Config config;
  late FileSystem fs;
  late FlutterVersion flutterVersion;
  late Platform platform;
  late WebDevFSContext webDevFSContext;

  setUpAll(() async {
    packages = PackageConfig(<Package>[
      Package('flutter_tools', Uri.file('/flutter_tools/lib/').normalizePath()),
    ]);
  });

  setUp(() {
    httpServer = FakeHttpServer();
    logger = BufferLogger.test();
  });

  @isTest
  void runInTestbed(
    String description,
    FutureOr<void> Function() body, {
    Platform? platformOverride,
    Artifacts? artifactsOverride,
  }) {
    test(description, () {
      platform = platformOverride ?? const LocalPlatform();
      final rawFs = MemoryFileSystem(
        style: platform.isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
      );
      fs = ErrorHandlingFileSystem(delegate: rawFs, platform: platform);
      config = Config.test(
        name: Config.kFlutterSettings,
        directory: fs.systemTempDirectory.createTempSync('flutter_config_dir_test.'),
        logger: logger,
      );
      flutterVersion = FakeFlutterVersion();
      final os = FakeOperatingSystemUtils();
      cache = FlutterCache(
        flutterRoot: '',
        fileSystem: fs,
        isLocalEngineBuilder: () => artifacts.localEngineInfo != null,
        logger: logger,
        platform: platform,
        osUtils: os,
        projectFactory: FlutterProjectFactory(config: config, fileSystem: fs, logger: logger),
        pub: () => const ThrowingPub(),
      );
      artifacts =
          artifactsOverride ??
          CachedArtifacts(
            fileSystem: fs,
            cache: cache,
            platform: platform,
            operatingSystemUtils: os,
          );
      webDevFSContext = TestWebDevFSContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        os: os,
        platform: platform,
        processManager: FakeProcessManager.any(),
      );
      webAssetServer = WebAssetServer(
        httpServer,
        packages,
        InternetAddress.loopbackIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
      );
      releaseAssetServer = ReleaseAssetServer(
        fs.file('main.dart').uri,
        fileSystem: fs,
        flutterRoot: null,
        platform: FakePlatform(),
        webBuildDirectory: null,
        needsCoopCoep: false,
      );
      return body();
    });
  }

  runInTestbed('WebDevFS.assetPathsToEvict is mutable and can be cleared/modified', () {
    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      entrypoint: Uri.parse('org-dartlang-app:///main.dart'),
    );

    expect(() => webDevFS.assetPathsToEvict.clear(), returnsNormally);
    webDevFS.assetPathsToEvict.add('assets/foo.png');
    expect(webDevFS.assetPathsToEvict, contains('assets/foo.png'));
    webDevFS.assetPathsToEvict.clear();
    expect(webDevFS.assetPathsToEvict, isEmpty);
  });

  runInTestbed('.log() reports warnings', () {
    const unresolvedUriMessage = 'Unresolved uri:';
    const otherMessage = 'Something bad happened';

    final events = <logging.LogRecord>[
      logging.LogRecord(logging.Level.WARNING, unresolvedUriMessage, 'DartUri'),
      logging.LogRecord(logging.Level.WARNING, otherMessage, 'DartUri'),
    ];

    void logWithLogger(logging.LogRecord event) => log(logger, event);
    events.forEach(logWithLogger);
    expect(logger.warningText, contains(unresolvedUriMessage));
    expect(logger.warningText, contains(otherMessage));
  });

  runInTestbed('Handles against malformed manifest', () async {
    final File source = fs.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fs.file('sourcemap')..writeAsStringSync('{}');
    final File metadata = fs.file('metadata')..writeAsStringSync('{}');

    // Missing ending offset.
    final File manifestMissingOffset = fs.file('manifestA')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.js': <String, Object>{
            'code': <int>[0],
            'sourcemap': <int>[0],
            'metadata': <int>[0],
          },
        }),
      );
    final File manifestOutOfBounds = fs.file('manifest')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.js': <String, Object>{
            'code': <int>[0, 100],
            'sourcemap': <int>[0],
            'metadata': <int>[0],
          },
        }),
      );

    expect(webAssetServer.write(source, manifestMissingOffset, sourcemap, metadata), isEmpty);
    expect(webAssetServer.write(source, manifestOutOfBounds, sourcemap, metadata), isEmpty);
  });

  runInTestbed('serves JavaScript files from memory cache', () async {
    final File source = fs.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fs.file('sourcemap')..writeAsStringSync('{}');
    final File metadata = fs.file('metadata')..writeAsStringSync('{}');
    final File manifest = fs.file('manifest')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.js': <String, Object>{
            'code': <int>[0, source.lengthSync()],
            'sourcemap': <int>[0, 2],
            'metadata': <int>[0, 2],
          },
        }),
      );
    webAssetServer.write(source, manifest, sourcemap, metadata);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.js')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'application/javascript'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  }, platformOverride: linux);

  runInTestbed('serves metadata files from memory cache', () async {
    const metadataContents = '{"name":"foo"}';
    final File source = fs.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fs.file('sourcemap')..writeAsStringSync('{}');
    final File metadata = fs.file('metadata')..writeAsStringSync(metadataContents);
    final File manifest = fs.file('manifest')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.js': <String, Object>{
            'code': <int>[0, source.lengthSync()],
            'sourcemap': <int>[0, sourcemap.lengthSync()],
            'metadata': <int>[0, metadata.lengthSync()],
          },
        }),
      );
    webAssetServer.write(source, manifest, sourcemap, metadata);

    final String? merged = await webAssetServer.metadataContents('main_module.ddc_merged_metadata');
    expect(merged, equals(metadataContents));

    final String? single = await webAssetServer.metadataContents('foo.js.metadata');
    expect(single, equals(metadataContents));
  }, platformOverride: linux);

  // Ensures that no requests are made outside of served directory.
  runInTestbed('Removes leading slashes for valid requests', () async {
    fs.file('foo.png').createSync();
    fs.currentDirectory = fs.directory('project_directory')..createSync();

    final File source = fs.file(fs.path.join('web', 'foo.png'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar////foo.png')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed('takes base path into account when serving', () async {
    webAssetServer.basePath = 'base/path';

    fs.file('foo.png').createSync();
    fs.currentDirectory = fs.directory('project_directory')..createSync();

    final File source = fs.file(fs.path.join('web', 'foo.png'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/base/path/foo.png')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed('serves index.html at the base path', () async {
    webAssetServer.basePath = 'base/path';

    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/base/path/')),
    );

    expect(response.statusCode, HttpStatus.ok);
    expect(await response.readAsString(), htmlContent);
  });

  runInTestbed('serves index.html at / if href attribute is $kBaseHrefPlaceholder', () async {
    const htmlContent =
        '<html><head><base href ="$kBaseHrefPlaceholder"></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/')),
    );

    expect(response.statusCode, HttpStatus.ok);
    expect(await response.readAsString(), htmlContent.replaceAll(kBaseHrefPlaceholder, '/'));
  });

  runInTestbed('does not serve outside the base path', () async {
    webAssetServer.basePath = 'base/path';

    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/')),
    );

    expect(response.statusCode, HttpStatus.notFound);
  });

  runInTestbed('parses base path from index.html', () async {
    const htmlContent = '<html><head><base href="/foo/bar/"></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    final webAssetServer = WebAssetServer(
      httpServer,
      packages,
      InternetAddress.loopbackIPv4,
      <String, String>{},
      <String, String>{},
      context: _TestWebAssetServerContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      webRenderer: WebRendererMode.canvaskit,
      useLocalCanvasKit: false,
    );

    expect(webAssetServer.basePath, 'foo/bar');
  });

  runInTestbed('handles lack of base path in index.html', () async {
    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    final webAssetServer = WebAssetServer(
      httpServer,
      packages,
      InternetAddress.loopbackIPv4,
      <String, String>{},
      <String, String>{},
      context: _TestWebAssetServerContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      webRenderer: WebRendererMode.canvaskit,
      useLocalCanvasKit: false,
    );

    // Defaults to "/" when there's no base element.
    expect(webAssetServer.basePath, '');
  });

  runInTestbed('throws if base path is relative', () async {
    const htmlContent = '<html><head><base href="foo/bar/"></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    expect(
      () => WebAssetServer(
        httpServer,
        packages,
        InternetAddress.loopbackIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
      ),
      throwsToolExit(),
    );
  });

  runInTestbed('throws if base path does not end with slash', () async {
    const htmlContent = '<html><head><base href="/foo/bar"></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    expect(
      () => WebAssetServer(
        httpServer,
        packages,
        InternetAddress.loopbackIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
      ),
      throwsToolExit(),
    );
  });

  runInTestbed('serves JavaScript files from memory cache not from manifest', () async {
    webAssetServer.writeFile('foo.js', 'main() {}');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.js')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, '9'),
        containsPair(HttpHeaders.contentTypeHeader, 'application/javascript'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, utf8.encode('main() {}'));
  });

  runInTestbed('serves flutter_bootstrap.js without useLocalCanvasKit', () async {
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/flutter_bootstrap.js')),
    );

    expect(response.statusCode, 200);
    final String body = await response.readAsString();
    expect(body, isNot(contains('useLocalCanvasKit')));
  });

  runInTestbed('serves flutter_bootstrap.js with useLocalCanvasKit', () async {
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    webAssetServer = WebAssetServer(
      httpServer,
      packages,
      InternetAddress.loopbackIPv4,
      <String, String>{},
      <String, String>{},
      context: _TestWebAssetServerContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      webRenderer: WebRendererMode.canvaskit,
      useLocalCanvasKit: true,
    );

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/flutter_bootstrap.js')),
    );

    expect(response.statusCode, 200);
    final String body = await response.readAsString();
    expect(body, contains('"useLocalCanvasKit":true'));
  });

  runInTestbed('Returns notModified when the ifNoneMatch header matches the etag', () async {
    webAssetServer.writeFile('foo.js', 'main() {}');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.js')),
    );
    final requestHeaders = <String, String>{
      HttpHeaders.ifNoneMatchHeader: response.headers[HttpHeaders.etagHeader]!,
    };
    final Response cachedResponse = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.js'), headers: requestHeaders),
    );

    expect(cachedResponse.statusCode, HttpStatus.notModified);
    expect(await cachedResponse.read().toList(), isEmpty);
  });

  runInTestbed('serves index.html when path is unknown', () async {
    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/bar/baz')),
    );

    expect(response.statusCode, HttpStatus.ok);
    expect(await response.readAsString(), htmlContent);
  });

  runInTestbed('does not serve outside the base path', () async {
    webAssetServer.basePath = 'base/path';

    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/')),
    );

    expect(response.statusCode, HttpStatus.notFound);
  });

  runInTestbed('does not serve index.html when path is inside assets or packages', () async {
    const htmlContent = '<html><head></head><body id="test"></body></html>';
    final Directory webDir = fs.currentDirectory.childDirectory('web')..createSync();
    webDir.childFile('index.html').writeAsStringSync(htmlContent);

    Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/assets/foo/bar.png')),
    );
    expect(response.statusCode, HttpStatus.notFound);

    response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/packages/foo/bar.dart.js')),
    );
    expect(response.statusCode, HttpStatus.notFound);

    webAssetServer.basePath = 'base/path';

    response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/base/path/assets/foo/bar.png')),
    );
    expect(response.statusCode, HttpStatus.notFound);

    response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/base/path/packages/foo/bar.dart.js')),
    );
    expect(response.statusCode, HttpStatus.notFound);
  });

  runInTestbed('serves default index.html', () async {
    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/')),
    );

    expect(response.statusCode, HttpStatus.ok);
    expect((await response.read().toList()).first, containsAllInOrder(utf8.encode('<html>')));
  });

  runInTestbed('handles web server paths without .lib extension', () async {
    final File source = fs.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fs.file('sourcemap')..writeAsStringSync('{}');
    final File metadata = fs.file('metadata')..writeAsStringSync('{}');
    final File manifest = fs.file('manifest')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.dart.lib.js': <String, Object>{
            'code': <int>[0, source.lengthSync()],
            'sourcemap': <int>[0, 2],
            'metadata': <int>[0, 2],
          },
        }),
      );
    webAssetServer.write(source, manifest, sourcemap, metadata);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.dart.js')),
    );

    expect(response.statusCode, HttpStatus.ok);
  });

  runInTestbed('serves JavaScript files from memory cache on Windows', () async {
    final File source = fs.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fs.file('sourcemap')..writeAsStringSync('{}');
    final File metadata = fs.file('metadata')..writeAsStringSync('{}');
    final File manifest = fs.file('manifest')
      ..writeAsStringSync(
        json.encode(<String, Object>{
          '/foo.js': <String, Object>{
            'code': <int>[0, source.lengthSync()],
            'sourcemap': <int>[0, 2],
            'metadata': <int>[0, 2],
          },
        }),
      );
    webAssetServer.write(source, manifest, sourcemap, metadata);
    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://localhost/foo.js')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'application/javascript'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  }, platformOverride: windows);

  runInTestbed('serves asset files from filesystem with url-encoded paths', () async {
    final String path = fs.path.join('build', 'flutter_assets', Uri.encodeFull('abcd象形字.png'));
    final File source = fs.file(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await webAssetServer.handleRequest(
      Request(
        'GET',
        Uri.parse('http://foobar/assets/abcd%25E8%25B1%25A1%25E5%25BD%25A2%25E5%25AD%2597.png'),
      ),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed('serves files from web directory', () async {
    final File source = fs.file(fs.path.join('web', 'foo.png'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.png')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed('serves asset files from filesystem with known mime type on Windows', () async {
    final String path = fs.path.join('build', 'flutter_assets', 'foo.png');
    final File source = fs.file(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);
    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/assets/foo.png')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
        containsPair(HttpHeaders.etagHeader, isNotNull),
        containsPair(HttpHeaders.cacheControlHeader, 'max-age=0, must-revalidate'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  }, platformOverride: windows);

  runInTestbed('serves Dart files from filesystem on Linux/macOS', () async {
    final File source = fs.file('foo.dart').absolute
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/foo.dart')),
    );

    expect(
      response.headers,
      containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  }, platformOverride: linux);

  runInTestbed('does not serve non-Dart files from project root', () async {
    final files = <String, String>{
      '.env': 'env_secret',
      'pubspec.yaml': 'pubspec_secret',
      '.dart_tool/package_config.json': 'package_config_secret',
    };

    for (final MapEntry(:String key, :String value) in files.entries) {
      fs.file(key)
        ..createSync(recursive: true)
        ..writeAsStringSync(value);

      expect(await webAssetServer.dartSourceContents(key), isNull);
    }
  });

  runInTestbed('serves asset files from filesystem with known mime type', () async {
    final String path = fs.path.join('build', 'flutter_assets', 'foo.png');
    final File source = fs.file(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(kTransparentImage);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/assets/foo.png')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, source.lengthSync().toString()),
        containsPair(HttpHeaders.contentTypeHeader, 'image/png'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed(
    'serves asset files from filesystem with known mime type and empty content',
    () async {
      final String path = fs.path.join('web', 'foo.js');
      final File source = fs.file(path)..createSync(recursive: true);

      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http://foobar/foo.js')),
      );

      expect(
        response.headers,
        allOf(
          containsPair(HttpHeaders.contentLengthHeader, '0'),
          containsPair(HttpHeaders.contentTypeHeader, 'text/javascript'),
        ),
      );
      expect((await response.read().toList()).first, source.readAsBytesSync());
    },
  );

  runInTestbed('serves asset files from filesystem with unknown mime type', () async {
    final String path = fs.path.join('build', 'flutter_assets', 'foo');
    final File source = fs.file(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(100, 0));

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/assets/foo')),
    );

    expect(
      response.headers,
      allOf(
        containsPair(HttpHeaders.contentLengthHeader, '100'),
        containsPair(HttpHeaders.contentTypeHeader, 'application/octet-stream'),
      ),
    );
    expect((await response.read().toList()).first, source.readAsBytesSync());
  });

  runInTestbed('serves valid etag header for asset files with non-ascii characters', () async {
    final String path = fs.path.join('build', 'flutter_assets', 'fooπ');
    fs.file(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/assets/fooπ')),
    );
    final String etag = response.headers[HttpHeaders.etagHeader]!;

    expect(etag.runes, everyElement(predicate((int char) => char < 255)));
  });

  runInTestbed(
    'serves /packages/<package>/<path> files as if they were package:<package>/<path> uris',
    () async {
      final String path = fs.path.fromUri(
        packages.resolve(Uri.parse('package:flutter_tools/foo.dart')),
      );
      final File source = fs.file(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3]);

      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http:///packages/flutter_tools/foo.dart')),
      );

      expect(
        response.headers,
        allOf(
          containsPair(HttpHeaders.contentLengthHeader, '3'),
          containsPair(HttpHeaders.contentTypeHeader, 'text/x-dart'),
        ),
      );
      expect((await response.read().toList()).first, source.readAsBytesSync());

      // A dot segment that stays inside the package root still resolves.
      expect(
        await webAssetServer.dartSourceContents('packages/flutter_tools/src/../foo.dart'),
        source.readAsStringSync(),
      );
    },
  );

  runInTestbed('calling dispose closes the HTTP server', () async {
    await webAssetServer.dispose();
    expect(httpServer.closed, true);
  });

  runInTestbed('Can start web server with specified assets', () async {
    final String path = fs.path.join('lib', 'main.dart');
    final File outputFile = fs.file(path)..createSync(recursive: true);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');
    outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

    final ResidentCompiler residentCompiler = FakeResidentCompiler()
      ..output = const CompilerOutput('a', 0, <Uri>[]);

    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
    );
    webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
    webDevFS.flutterJs.createSync(recursive: true);
    webDevFS.stackTraceMapper.createSync(recursive: true);

    final Uri uri = await webDevFS.create();
    webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;
    final String webPrecompiledCanvaskitSdk = artifacts
        .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdk)
        .path;
    final String webPrecompiledCanvaskitSdkSourcemaps = artifacts
        .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdkSourcemaps)
        .path;
    fs.currentDirectory.childDirectory('lib').childFile('web_entrypoint.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('GENERATED');
    fs.file(webPrecompiledCanvaskitSdk)
      ..createSync(recursive: true)
      ..writeAsStringSync('HELLO');
    fs.file(webPrecompiledCanvaskitSdkSourcemaps)
      ..createSync(recursive: true)
      ..writeAsStringSync('THERE');

    await webDevFS.update(
      mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
      generator: residentCompiler,
      trackWidgetCreation: true,
      bundleFirstUpload: true,
      invalidatedFiles: <Uri>[],
      packageConfig: PackageConfig.empty,
      pathToReload: '',
      dillOutputPath: 'out.dill',
      shaderCompiler: const FakeShaderCompiler(),
    );

    expect(webDevFS.webAssetServer.getFile('ddc_module_loader.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('stack_trace_mapper.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('main.dart'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('manifest.json'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('flutter.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('version.json'), isNotNull);
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js'), 'HELLO');
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js.map'), 'THERE');

    // Update to the SDK.
    fs.file(webPrecompiledCanvaskitSdk).writeAsStringSync('BELLOW');

    // New SDK should be visible..
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js'), 'BELLOW');

    // Generated entrypoint.
    expect(
      await webDevFS.webAssetServer.dartSourceContents('web_entrypoint.dart'),
      contains('GENERATED'),
    );

    // served on localhost
    expect(uri.host, 'localhost');

    await webDevFS.destroy();
  }, artifactsOverride: Artifacts.test());

  runInTestbed(
    'Updates shader assets during incremental update',
    () async {
      final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))
        ..createSync(recursive: true);
      outputFile.writeAsStringSync('main() {}');
      outputFile.parent.childFile('a.sources').writeAsStringSync('');
      outputFile.parent.childFile('a.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

      final residentCompiler = FakeResidentCompiler()
        ..output = const CompilerOutput('a', 0, <Uri>[]);

      final WebDevFS webDevFS = createWebDevFS(context: webDevFSContext);

      webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
      webDevFS.flutterJs.createSync(recursive: true);
      webDevFS.stackTraceMapper.createSync(recursive: true);

      await webDevFS.create();
      webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;

      // Setup assets
      final Directory assetDir = fs.directory(getAssetBuildDirectory(config, fs))
        ..createSync(recursive: true);
      final File shaderFile = fs.file(fs.path.join(assetDir.path, 'my_shader.frag'))
        ..createSync(recursive: true)
        ..writeAsStringSync('shader_source');

      final assetBundle = FakeAssetBundle();
      assetBundle.entries['my_shader.frag'] = AssetBundleEntry(
        DevFSFileContent(shaderFile),
        kind: AssetKind.shader,
        transformers: const [],
      );

      // First update (initial upload)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        bundleFirstUpload: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
      );

      // Modify shader
      final modifiedContent = DevFSByteContent(utf8.encode('shader_source_modified'));
      assetBundle.entries['my_shader.frag'] = AssetBundleEntry(
        modifiedContent,
        kind: AssetKind.shader,
        transformers: const [],
      );

      // Second update (incremental)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
        bundle: assetBundle,
      );

      // Verify shader was recompiled and written
      final File destinationFile = fs.file(fs.path.join(assetDir.path, 'my_shader.frag'));
      expect(destinationFile.existsSync(), isTrue);
      expect(destinationFile.readAsStringSync(), equals('compiled_shader: shader_source_modified'));
      expect(webDevFS.shaderPathsToEvict, contains('my_shader.frag'));

      await webDevFS.destroy();
    },
    artifactsOverride: Artifacts.test(),
    platformOverride: linux,
  );

  runInTestbed(
    'Updates regular assets during incremental update',
    () async {
      final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))
        ..createSync(recursive: true);
      outputFile.writeAsStringSync('main() {}');
      outputFile.parent.childFile('a.sources').writeAsStringSync('');
      outputFile.parent.childFile('a.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

      final residentCompiler = FakeResidentCompiler()
        ..output = const CompilerOutput('a', 0, <Uri>[]);

      final WebDevFS webDevFS = createWebDevFS(context: webDevFSContext);

      webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
      webDevFS.flutterJs.createSync(recursive: true);
      webDevFS.stackTraceMapper.createSync(recursive: true);

      await webDevFS.create();
      webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;

      // Setup assets
      final Directory sourceDir = fs.directory('source_assets')..createSync(recursive: true);
      final File imageFile = fs.file(fs.path.join(sourceDir.path, 'my_image.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(kTransparentImage);

      final assetBundle = FakeAssetBundle();
      assetBundle.entries['my_image.png'] = AssetBundleEntry(
        DevFSFileContent(imageFile),
        kind: AssetKind.regular,
        transformers: const [],
      );

      // First update (initial upload)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        bundleFirstUpload: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
      );

      // Modify asset
      final modifiedContent = DevFSByteContent(<int>[1, 2, 3, 4]);
      assetBundle.entries['my_image.png'] = AssetBundleEntry(
        modifiedContent,
        kind: AssetKind.regular,
        transformers: const [],
      );

      // Second update (incremental)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
        bundle: assetBundle,
      );

      // Verify asset was written
      final File destinationFile = fs.file(
        fs.path.join(getAssetBuildDirectory(config, fs), 'my_image.png'),
      );
      expect(destinationFile.existsSync(), isTrue);
      expect(destinationFile.readAsBytesSync(), equals(<int>[1, 2, 3, 4]));

      await webDevFS.destroy();
    },
    artifactsOverride: Artifacts.test(),
    platformOverride: linux,
  );

  runInTestbed(
    'Writes assets during initial upload',
    () async {
      final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))
        ..createSync(recursive: true);
      outputFile.writeAsStringSync('main() {}');
      outputFile.parent.childFile('a.sources').writeAsStringSync('');
      outputFile.parent.childFile('a.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

      final residentCompiler = FakeResidentCompiler()
        ..output = const CompilerOutput('a', 0, <Uri>[]);

      final WebDevFS webDevFS = createWebDevFS(context: webDevFSContext);
      webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
      webDevFS.flutterJs.createSync(recursive: true);
      webDevFS.stackTraceMapper.createSync(recursive: true);

      await webDevFS.create();
      webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;

      // Setup assets
      final Directory sourceDir = fs.directory('source_assets')..createSync(recursive: true);
      final File shaderFile = fs.file(fs.path.join(sourceDir.path, 'my_shader.frag'))
        ..createSync(recursive: true)
        ..writeAsStringSync('shader_source');
      final File imageFile = fs.file(fs.path.join(sourceDir.path, 'my_image.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(kTransparentImage);

      final assetBundle = FakeAssetBundle();
      assetBundle.entries['my_shader.frag'] = AssetBundleEntry(
        DevFSFileContent(shaderFile),
        kind: AssetKind.shader,
        transformers: const [],
      );
      assetBundle.entries['my_image.png'] = AssetBundleEntry(
        DevFSFileContent(imageFile),
        kind: AssetKind.regular,
        transformers: const [],
      );

      // First update (initial upload)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        bundleFirstUpload: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
        bundle: assetBundle,
      );

      // Verify assets were written
      final File destinationShader = fs.file(
        fs.path.join(getAssetBuildDirectory(config, fs), 'my_shader.frag'),
      );
      final File destinationImage = fs.file(
        fs.path.join(getAssetBuildDirectory(config, fs), 'my_image.png'),
      );
      expect(destinationShader.existsSync(), isTrue);
      expect(destinationShader.readAsStringSync(), equals('compiled_shader: shader_source'));
      expect(destinationImage.existsSync(), isTrue);
      expect(destinationImage.readAsBytesSync(), equals(kTransparentImage));

      await webDevFS.destroy();
    },
    artifactsOverride: Artifacts.test(),
    platformOverride: linux,
  );

  runInTestbed(
    'Gracefully handles shader compilation failure',
    () async {
      final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))
        ..createSync(recursive: true);
      outputFile.writeAsStringSync('main() {}');
      outputFile.parent.childFile('a.sources').writeAsStringSync('');
      outputFile.parent.childFile('a.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

      final residentCompiler = FakeResidentCompiler()
        ..output = const CompilerOutput('a', 0, <Uri>[]);

      final WebDevFS webDevFS = createWebDevFS(context: webDevFSContext);

      webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
      webDevFS.flutterJs.createSync(recursive: true);
      webDevFS.stackTraceMapper.createSync(recursive: true);

      await webDevFS.create();
      webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;

      // Setup assets
      final Directory sourceDir = fs.directory('source_assets')..createSync(recursive: true);
      final File shaderFile = fs.file(fs.path.join(sourceDir.path, 'my_shader.frag'))
        ..createSync(recursive: true)
        ..writeAsStringSync('shader_source');

      final assetBundle = FakeAssetBundle();
      assetBundle.entries['my_shader.frag'] = AssetBundleEntry(
        DevFSFileContent(shaderFile),
        kind: AssetKind.shader,
        transformers: const [],
      );

      // First update (initial upload)
      await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        bundleFirstUpload: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(),
        bundle: assetBundle,
      );

      // Modify shader
      final modifiedContent = DevFSByteContent(utf8.encode('shader_source_modified'));
      assetBundle.entries['my_shader.frag'] = AssetBundleEntry(
        modifiedContent,
        kind: AssetKind.shader,
        transformers: const [],
      );

      // Second update (incremental) with failing compiler
      final UpdateFSReport report = await webDevFS.update(
        mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: 'out.dill',
        shaderCompiler: const FakeShaderCompiler(returnNull: true),
        bundle: assetBundle,
      );

      expect(report.success, isFalse);

      // Verify shader was NOT overwritten
      final File destinationFile = fs.file(
        fs.path.join(getAssetBuildDirectory(config, fs), 'my_shader.frag'),
      );
      expect(destinationFile.existsSync(), isTrue);
      expect(
        destinationFile.readAsStringSync(),
        equals('compiled_shader: shader_source'),
      ); // Still compiled_shader: shader_source
      expect(webDevFS.shaderPathsToEvict, isNot(contains('my_shader.frag')));

      await webDevFS.destroy();
    },
    artifactsOverride: Artifacts.test(),
    platformOverride: linux,
  );

  runInTestbed('Can start web server with specified assets', () async {
    final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))..createSync(recursive: true);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');
    outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');

    final ResidentCompiler residentCompiler = FakeResidentCompiler()
      ..output = const CompilerOutput('a', 0, <Uri>[]);

    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
    );
    webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
    webDevFS.flutterJs.createSync(recursive: true);
    webDevFS.stackTraceMapper.createSync(recursive: true);

    final Uri uri = await webDevFS.create();
    webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;
    fs.currentDirectory.childDirectory('lib').childFile('web_entrypoint.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('GENERATED');
    final String webPrecompiledCanvaskitSdk = artifacts
        .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdk)
        .path;
    final String webPrecompiledCanvaskitSdkSourcemaps = artifacts
        .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdkSourcemaps)
        .path;
    final String flutterJs = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(webPrecompiledCanvaskitSdk)
      ..createSync(recursive: true)
      ..writeAsStringSync('HELLO');
    fs.file(webPrecompiledCanvaskitSdkSourcemaps)
      ..createSync(recursive: true)
      ..writeAsStringSync('THERE');
    fs.file(flutterJs)
      ..createSync(recursive: true)
      ..writeAsStringSync('(flutter.js content)');

    await webDevFS.update(
      mainUri: fs.file(fs.path.join('lib', 'main.dart')).uri,
      generator: residentCompiler,
      trackWidgetCreation: true,
      bundleFirstUpload: true,
      invalidatedFiles: <Uri>[],
      packageConfig: PackageConfig.empty,
      pathToReload: '',
      dillOutputPath: '',
      shaderCompiler: const FakeShaderCompiler(),
    );

    expect(webDevFS.webAssetServer.getFile('ddc_module_loader.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('stack_trace_mapper.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('main.dart'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('manifest.json'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('flutter.js'), isNotNull);
    expect(webDevFS.webAssetServer.getFile('version.json'), isNotNull);
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js'), 'HELLO');
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js.map'), 'THERE');

    // Update to the SDK.
    fs.file(webPrecompiledCanvaskitSdk).writeAsStringSync('BELLOW');

    // New SDK should be visible..
    expect(await webDevFS.webAssetServer.dartSourceContents('dart_sdk.js'), 'BELLOW');

    // Generated entrypoint.
    expect(
      await webDevFS.webAssetServer.dartSourceContents('web_entrypoint.dart'),
      contains('GENERATED'),
    );

    // served on localhost
    expect(uri.host, 'localhost');

    await webDevFS.destroy();
  }, artifactsOverride: Artifacts.test());

  runInTestbed('.connect() will never call vmServiceFactory twice', () async {
    await FakeAsync().run<Future<void>>((FakeAsync time) {
      final String path = fs.path.join('lib', 'main.dart');
      final File outputFile = fs.file(path)..createSync(recursive: true);
      outputFile.parent.childFile('a.sources').writeAsStringSync('');
      outputFile.parent.childFile('a.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');
      final WebDevFS webDevFS = createWebDevFS(
        context: webDevFSContext,
        useSseForDebugProxy: true,
        useSseForDebugBackend: true,
        useSseForInjectedClient: true,
        buildInfo: const BuildInfo(
          BuildMode.debug,
          '',
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        enableDwds: true,
        ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
        entrypoint: Uri.base,
        // If this is any other value, we will do a real IP lookup inside FakeAsync.
        webDevServerConfig: const WebDevServerConfig(host: webDevAnyHostDefault),
      );
      final firstConnection = FakeAppConnection();
      final secondConnection = FakeAppConnection();

      final Future<void> done = webDevFS.create().then<void>((Uri _) {
        // In non-test mode, webDevFS.create() would have initialized DWDS
        webDevFS.webAssetServer.dwds = FakeDwds(<AppConnection>[firstConnection, secondConnection]);

        var vmServiceFactoryInvocationCount = 0;
        Future<vm_service.VmService> vmServiceFactory(
          Uri uri, {
          CompressionOptions? compression,
          required Logger logger,
        }) {
          if (vmServiceFactoryInvocationCount > 0) {
            fail('Called vmServiceFactory twice!');
          }
          vmServiceFactoryInvocationCount += 1;
          return Future<vm_service.VmService>.delayed(
            const Duration(seconds: 2),
            FakeVmService.new,
          );
        }

        return webDevFS
            .connect(false, vmServiceFactory: vmServiceFactory)
            .then<void>((ConnectionResult? firstConnectionResult) => webDevFS.destroy());
      });
      time.elapse(const Duration(seconds: 1));
      time.elapse(const Duration(seconds: 2));
      return done;
    });
  }, artifactsOverride: Artifacts.test());

  runInTestbed('Can start web server with default hostname', () async {
    final String path = fs.path.join('lib', 'main.dart');
    final File outputFile = fs.file(path)..createSync(recursive: true);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');

    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
    );

    final Uri uri = await webDevFS.create();
    expect(uri.host, 'localhost');
    expect(webDevFS.webAssetServer.internetAddress.isLoopback, isTrue);
    await webDevFS.destroy();
  });

  runInTestbed('Can start web server with hostname any', () async {
    final String path = fs.path.join('lib', 'main.dart');
    final File outputFile = fs.file(path)..createSync(recursive: true);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');

    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
      webDevServerConfig: const WebDevServerConfig(host: webDevAnyHostDefault),
    );

    final Uri uri = await webDevFS.create();
    expect(uri.host, 'localhost');
    expect(webDevFS.webAssetServer.internetAddress, InternetAddress.anyIPv4);
    await webDevFS.destroy();
  });

  runInTestbed('Can start web server with canvaskit enabled', () async {
    final String path = fs.path.join('lib', 'main.dart');
    final File outputFile = fs.file(path)..createSync(recursive: true);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');
    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        dartDefines: <String>['FLUTTER_WEB_USE_SKIA=true'],
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
    );

    await webDevFS.create();

    expect(webDevFS.webAssetServer.webRenderer, WebRendererMode.canvaskit);

    await webDevFS.destroy();
  });

  runInTestbed('Can start web server with tls connection', () async {
    final String dataPath = fs.path.join(
      getFlutterRoot(),
      'packages',
      'flutter_tools',
      'test',
      'data',
      'asset_test',
    );

    final String dummyCertPath = fs.path.join(dataPath, 'tls_cert', 'dummy-cert.pem');
    final String dummyCertKeyPath = fs.path.join(dataPath, 'tls_cert', 'dummy-key.pem');
    final webDevServerConfig = WebDevServerConfig(
      https: HttpsConfig(certPath: dummyCertPath, certKeyPath: dummyCertKeyPath),
    );
    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
      webDevServerConfig: webDevServerConfig,
    );
    final Uri uri = await webDevFS.create();

    // Ensure the connection established is secure
    expect(uri.scheme, 'https');

    await webDevFS.destroy();
  }, artifactsOverride: Artifacts.test());

  runInTestbed('allows frame embedding', () async {
    const webDevServerConfig = WebDevServerConfig();
    final WebAssetServer webAssetServer = await WebAssetServer.start(
      null,
      null,
      const BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      false,
      const DartDevelopmentServiceConfiguration(enable: false),
      Uri.base,
      null,
      context: _TestWebAssetServerContext(
        artifacts: Artifacts.test(),
        cache: Cache.test(processManager: FakeProcessManager.any()),
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      useLocalCanvasKit: false,
      testMode: true,
      webConfig: const WebDebugConfig(devServerConfig: webDevServerConfig),
    );

    expect(webAssetServer.defaultResponseHeaders['x-frame-options'], null);
    await webAssetServer.dispose();
  });

  runInTestbed('passes on extra headers', () async {
    const extraHeaderKey = 'hurray';
    const extraHeaderValue = 'flutter';
    const webDevServerConfig = WebDevServerConfig(
      headers: <String, String>{extraHeaderKey: extraHeaderValue},
    );
    final WebAssetServer webAssetServer = await WebAssetServer.start(
      null,
      null,
      const BuildInfo(
        BuildMode.debug,
        '',
        treeShakeIcons: false,
        packageConfigPath: '.dart_tool/package_config.json',
      ),
      false,
      const DartDevelopmentServiceConfiguration(enable: false),
      Uri.base,
      null,
      context: _TestWebAssetServerContext(
        artifacts: Artifacts.test(),
        cache: Cache.test(processManager: FakeProcessManager.any()),
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      useLocalCanvasKit: false,
      testMode: true,
      webConfig: const WebDebugConfig(devServerConfig: webDevServerConfig),
    );

    expect(webAssetServer.defaultResponseHeaders[extraHeaderKey], <String>[extraHeaderValue]);

    await webAssetServer.dispose();
  });

  runInTestbed('WebAssetServer responds to POST requests with 404 not found', () async {
    final Response response = await webAssetServer.handleRequest(
      Request('POST', Uri.parse('http://foobar/something')),
    );
    expect(response.statusCode, 404);
  });

  runInTestbed('ReleaseAssetServer responds to POST requests with 404 not found', () async {
    final Response response = await releaseAssetServer.handle(
      Request('POST', Uri.parse('http://foobar/something')),
    );
    expect(response.statusCode, 404);
  });

  runInTestbed('ReleaseAssetServer does not serve files outside of the project', () async {
    const testHomePath = '/home/user';
    const testFlutterRoot = '/home/user/flutter';
    const testProjectPath = '/home/user/project';
    const testWebBuildPath = '/home/user/project/build/web';

    final platform = FakePlatform();
    platform.environment = <String, String>{'HOME': testHomePath};

    // The secret file that should not be accessible.
    fs.directory(testHomePath).childFile('secret.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('top secret');

    // The index.html file of the project.
    fs.directory(testWebBuildPath).childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('<html><body>Test</body></html>');

    // Set current directory to the project path.
    fs.currentDirectory = fs.directory(testProjectPath)..createSync(recursive: true);

    final server = ReleaseAssetServer(
      fs.directory(testProjectPath).childFile('main.dart').uri,
      fileSystem: fs,
      platform: platform,
      flutterRoot: testFlutterRoot,
      webBuildDirectory: testWebBuildPath,
      needsCoopCoep: false,
    );

    final possibleSecretPaths = <String>[
      // A direct path in the home directory.
      'secret.txt',
      // A relative path that escapes the project directory.
      '../secret.txt',
      '../../user/secret.txt',
      // An absolute path.
      '/home/user/secret.txt',
      // A request path that is itself an absolute URI reference, in which case
      // resolving it against a search root returns the reference instead of a
      // location below that root.
      'file:///home/user/secret.txt',
      'FILE:///home/user/secret.txt',
      'file://localhost/home/user/secret.txt',
      // Extra leading slashes. Only one is removed when `Request.url` is built,
      // so the colon is no longer in the first segment and survives
      // unencoded, and `stripBasePath` then strips the remaining slashes off
      // the front. This reaches the same absolute reference without a base
      // path.
      '/file:///home/user/secret.txt',
      '//file:///home/user/secret.txt',
      '///file:///home/user/secret.txt',
      // The same reference reached through a prefix the handler strips.
      'assets/../../../home/user/secret.txt',
    ];

    for (final path in possibleSecretPaths) {
      final Response response = await server.handle(
        Request('GET', Uri.parse('http://foobar/$path')),
      );
      expect(response.statusCode, 200, reason: 'Path "$path" should return 200 and index.html');
      expect(
        await response.readAsString(),
        '<html><body>Test</body></html>',
        reason: 'Path "$path" should return 200 and index.html',
      );
    }

    // A base path changes how the request path is encoded before it reaches the
    // handler: a colon in the first segment is percent-encoded, one in a later
    // segment is not. So the same paths have to be checked again behind one.
    for (final basePath in <String>['my_app', 'foo', 'a/b']) {
      final prefixed = ReleaseAssetServer(
        fs.directory(testProjectPath).childFile('main.dart').uri,
        fileSystem: fs,
        platform: platform,
        flutterRoot: testFlutterRoot,
        webBuildDirectory: testWebBuildPath,
        needsCoopCoep: false,
        basePath: basePath,
      );
      for (final path in possibleSecretPaths) {
        final Response response = await prefixed.handle(
          Request('GET', Uri.parse('http://foobar/$basePath/$path')),
        );
        // Either the index.html fallback or a 404, never the file itself. A
        // path that no longer starts with the base path once the URI is
        // normalized is rejected outright.
        expect(
          await response.readAsString(),
          isNot(contains('top secret')),
          reason: 'Path "/$basePath/$path" should not be served',
        );
      }
    }
  }, platformOverride: linux);

  runInTestbed('WebAssetServer does not serve files outside of the project', () async {
    const testHomePath = '/home/user';
    const testProjectPath = '/home/user/project';

    // Files outside the project that should not be reachable, one of each kind
    // the handler has a lookup path for.
    fs.directory(testHomePath).childFile('secret.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('top secret');
    fs.directory(testHomePath).childFile('secret.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('top secret source');

    fs.currentDirectory = fs.directory(testProjectPath)..createSync(recursive: true);

    // The index.html fallback the handler serves for an unknown path.
    const htmlContent = '<html><head></head><body id="test"></body></html>';
    fs.currentDirectory.childDirectory('web').childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync(htmlContent);
    fs.file(
        fs.path.join(artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path, 'flutter.js'),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final requestPaths = <String>[
      'file:///home/user/secret.txt',
      'FILE:///home/user/secret.txt',
      'file:///home/user/secret.dart',
      '/file:///home/user/secret.txt',
      '//file:///home/user/secret.txt',
      '///file:///home/user/secret.txt',
      'assets/file:///home/user/secret.txt',
      'assets/../../secret.txt',
      'canvaskit/file:///home/user/secret.txt',
      // An absolute path behind a prefix the handler strips, which resolves
      // against the search root as a root-relative reference rather than
      // below it. No colon is involved.
      'assets//home/user/secret.txt',
      'canvaskit//home/user/secret.txt',
      '../secret.txt',
      '../secret.dart',
      // Encoded separators, which do not name a file path once decoded.
      '..%2F..%2Fsecret.txt',
      'assets/..%2F..%2F..%2Fhome%2Fuser%2Fsecret.txt',
      // An absolute path after the package name, which a package URI resolves
      // against the package root as a root-relative reference.
      'packages/flutter_tools//home/user/secret.dart',
      // No path after the package name, which is not a valid package URI.
      'packages/secret.dart',
    ];

    for (final path in requestPaths) {
      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http://foobar/$path')),
      );
      // Answered either way, rather than throwing out of the handler.
      expect(
        response.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.notFound),
        reason: 'Path "$path" should be answered',
      );
      expect(
        await response.readAsString(),
        isNot(contains('top secret')),
        reason: 'Path "$path" should not be served',
      );
    }

    // Source map lookups go through the same resolution.
    expect(await webAssetServer.dartSourceContents('../secret.dart'), isNull);
    expect(
      await webAssetServer.dartSourceContents('packages/flutter_tools/../../secret.dart'),
      isNull,
    );
    expect(
      await webAssetServer.dartSourceContents('packages/flutter_tools//home/user/secret.dart'),
      isNull,
    );
    expect(await webAssetServer.dartSourceContents('packages/secret.dart'), isNull);

    // Again behind a base path, which leaves a colon in a later segment
    // unencoded on its way to the handler.
    for (final basePath in <String>['my_app', 'foo', 'a/b']) {
      webAssetServer.basePath = basePath;
      for (final path in requestPaths) {
        final Response response = await webAssetServer.handleRequest(
          Request('GET', Uri.parse('http://foobar/$basePath/$path')),
        );
        expect(
          response.statusCode,
          anyOf(HttpStatus.ok, HttpStatus.notFound),
          reason: 'Path "/$basePath/$path" should be answered',
        );
        expect(
          await response.readAsString(),
          isNot(contains('top secret')),
          reason: 'Path "/$basePath/$path" should not be served',
        );
      }
    }
    webAssetServer.basePath = '';
  }, platformOverride: linux);

  runInTestbed('WebAssetServer strips leading base href off of asset requests', () async {
    const htmlContent = '<html><head><base href="/foo/"></head><body id="test"></body></html>';
    fs.currentDirectory.childDirectory('web').childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync(htmlContent);
    final webAssetServer = WebAssetServer(
      FakeHttpServer(),
      PackageConfig.empty,
      InternetAddress.anyIPv4,
      <String, String>{},
      <String, String>{},
      context: _TestWebAssetServerContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      webRenderer: WebRendererMode.canvaskit,
      useLocalCanvasKit: false,
    );

    expect(await webAssetServer.metadataContents('foo/main_module.ddc_merged_metadata'), null);
    // Not base href.
    expect(
      () => webAssetServer.metadataContents('bar/main_module.ddc_merged_metadata'),
      throwsException,
    );
  });

  runInTestbed('DevFS URI includes any specified base path.', () async {
    final String path = fs.path.join('lib', 'main.dart');
    final File outputFile = fs.file(path)..createSync(recursive: true);
    const htmlContent = '<html><head><base href="/foo/"></head><body id="test"></body></html>';
    fs.currentDirectory.childDirectory('web').childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync(htmlContent);
    outputFile.parent.childFile('a.sources').writeAsStringSync('');
    outputFile.parent.childFile('a.json').writeAsStringSync('{}');
    outputFile.parent.childFile('a.map').writeAsStringSync('{}');
    outputFile.parent.childFile('a.metadata').writeAsStringSync('{}');
    final WebDevFS webDevFS = createWebDevFS(
      context: webDevFSContext,
      useSseForDebugProxy: true,
      useSseForDebugBackend: true,
      useSseForInjectedClient: true,
      ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
      entrypoint: Uri.base,
    );

    final Uri uri = await webDevFS.create();

    // served on localhost
    expect(uri.host, 'localhost');
    // Matches base URI specified in html.
    expect(uri.path, '/foo');

    await webDevFS.destroy();
  }, artifactsOverride: Artifacts.test());

  runInTestbed(
    'WebAssetServer serves index.html without user defined web-define variables',
    () async {
      // Simple test case with no custom variables - should work like before
      fs.file(
          fs.path.join(
            artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
            'flutter.js',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('flutter.js content');

      final webAssetServer = WebAssetServer(
        FakeHttpServer(),
        PackageConfig.empty,
        InternetAddress.anyIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
      );

      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http://foobar/')),
      );
      expect(response.statusCode, 200);
    },
  );

  runInTestbed(
    'WebAssetServer warns for missing user defined web-define variables in index.html',
    () async {
      const htmlContent = '''
<!DOCTYPE html>
<html>
<head>
  <title>Test</title>
  <base href="/">
</head>
<body>
  <script>
    const apiUrl = '{{MISSING_VAR}}';
  </script>
</body>
</html>''';

      fs.currentDirectory.childDirectory('web').childFile('index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync(htmlContent);
      final String flutterJsPath = fs.path.join(
        artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
        'flutter.js',
      );
      fs.file(flutterJsPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('flutter.js content');

      final webAssetServer = WebAssetServer(
        FakeHttpServer(),
        PackageConfig.empty,
        InternetAddress.anyIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
        webDefines: <String, String>{}, // Empty webDefines
      );

      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http://foobar/')),
      );

      expect(response.statusCode, HttpStatus.ok);
      // Verify the placeholder is preserved
      expect(await response.readAsString(), contains("const apiUrl = '{{MISSING_VAR}}';"));
      expect(logger.warningText, contains('Missing web-define variable: MISSING_VAR'));
    },
  );

  runInTestbed(
    'WebAssetServer logs warning for multiple missing web-define variables in index.html',
    () async {
      const htmlContent = '''
<!DOCTYPE html>
<html>
<head>
  <title>Test</title>
  <base href="/">
</head>
<body>
  <script>
    const apiUrl = '{{MISSING_VAR_1}}';
    const apiKey = '{{MISSING_VAR_2}}';
  </script>
</body>
</html>''';

      fs.currentDirectory.childDirectory('web').childFile('index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync(htmlContent);

      final String flutterJsPath = fs.path.join(
        artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
        'flutter.js',
      );
      fs.file(flutterJsPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('flutter.js content');

      final webAssetServer = WebAssetServer(
        FakeHttpServer(),
        PackageConfig.empty,
        InternetAddress.anyIPv4,
        <String, String>{},
        <String, String>{},
        context: _TestWebAssetServerContext(
          artifacts: artifacts,
          cache: cache,
          config: config,
          fs: fs,
          flutterVersion: flutterVersion,
          logger: logger,
          platform: platform,
        ),
        webRenderer: WebRendererMode.canvaskit,
        useLocalCanvasKit: false,
        webDefines: <String, String>{}, // Empty webDefines
      );

      final Response response = await webAssetServer.handleRequest(
        Request('GET', Uri.parse('http://foobar/')),
      );

      expect(response.statusCode, HttpStatus.ok);
      // Verify the placeholders are preserved
      final String responseBody = await response.readAsString();
      expect(responseBody, contains("const apiUrl = '{{MISSING_VAR_1}}';"));
      expect(responseBody, contains("const apiKey = '{{MISSING_VAR_2}}';"));
      expect(
        logger.warningText,
        contains('Missing web-define variables: MISSING_VAR_1, MISSING_VAR_2'),
      );
    },
  );

  runInTestbed('WebAssetServer serves flutter_bootstrap.js with web-define variables', () async {
    const bootstrapContent = '''
// Flutter bootstrap script
const config = {
  api: '{{API_URL}}',
  debug: {{DEBUG_MODE}}
};
''';

    fs.currentDirectory.childDirectory('web').childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync(bootstrapContent);

    final String flutterJsPath = fs.path.join(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    );
    fs.file(flutterJsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter.js content');

    final webAssetServer = WebAssetServer(
      FakeHttpServer(),
      PackageConfig.empty,
      InternetAddress.anyIPv4,
      <String, String>{},
      <String, String>{},
      context: _TestWebAssetServerContext(
        artifacts: artifacts,
        cache: cache,
        config: config,
        fs: fs,
        flutterVersion: flutterVersion,
        logger: logger,
        platform: platform,
      ),
      webRenderer: WebRendererMode.canvaskit,
      useLocalCanvasKit: false,
      webDefines: <String, String>{'API_URL': 'https://test.api.com', 'DEBUG_MODE': 'true'},
    );

    final Response response = await webAssetServer.handleRequest(
      Request('GET', Uri.parse('http://foobar/flutter_bootstrap.js')),
    );
    expect(response.statusCode, 200);

    final String body = await response.readAsString();
    expect(body, contains("api: 'https://test.api.com'"));
    expect(body, contains('debug: true'));
  });

  for (final (String? baseHref, String expectedSrcPrefix) in <(String?, String)>[
    (null, ''),
    ('/f/', '/f'),
  ]) {
    runInTestbed('DDC library bundle reloaded sources are root-relative paths '
        '(baseHref: $baseHref)', () async {
      // `reloadedSourcesUri` should itself be relative.
      expect(WebAssetServer.reloadedSourcesUri.host, isEmpty);

      // Set up initial compile.
      final File outputFile = fs.file(fs.path.join('lib', 'main.dart'))
        ..createSync(recursive: true);
      outputFile.parent.childFile('a.lib.js.sources').writeAsStringSync('main() {}');
      outputFile.parent.childFile('a.lib.js.json').writeAsStringSync('{}');
      outputFile.parent.childFile('a.lib.js.map').writeAsStringSync('{}');
      outputFile.parent.childFile('a.lib.js.metadata').writeAsStringSync('{}');

      final residentCompiler = FakeResidentCompiler()
        ..output = const CompilerOutput('a.lib.js', 0, <Uri>[]);

      final WebDevFS webDevFS = createWebDevFS(
        context: webDevFSContext,
        useSseForDebugProxy: true,
        useSseForDebugBackend: true,
        useSseForInjectedClient: true,
        buildInfo: const BuildInfo(
          BuildMode.debug,
          '',
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        ddsConfig: const DartDevelopmentServiceConfiguration(enable: false),
        entrypoint: Uri.base,
        webDevServerConfig: WebDevServerConfig(baseHref: baseHref),
      );
      webDevFS.ddcModuleLoaderJS.createSync(recursive: true);
      webDevFS.flutterJs.createSync(recursive: true);
      webDevFS.stackTraceMapper.createSync(recursive: true);

      await webDevFS.create();

      webDevFS.webAssetServer.entrypointCacheDirectory = fs.currentDirectory;
      fs.currentDirectory.childDirectory('lib').childFile('web_entrypoint.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('GENERATED');
      final String webPrecompiledCanvaskitSdk = artifacts
          .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdk)
          .path;
      final String webPrecompiledCanvaskitSdkSourcemaps = artifacts
          .getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdkSourcemaps)
          .path;
      final String flutterJs = fs.path.join(
        artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
        'flutter.js',
      );
      fs.file(webPrecompiledCanvaskitSdk)
        ..createSync(recursive: true)
        ..writeAsStringSync('HELLO');
      fs.file(webPrecompiledCanvaskitSdkSourcemaps)
        ..createSync(recursive: true)
        ..writeAsStringSync('THERE');
      fs.file(flutterJs)
        ..createSync(recursive: true)
        ..writeAsStringSync('(flutter.js content)');

      await webDevFS.update(
        mainUri: outputFile.uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        bundleFirstUpload: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: '',
        shaderCompiler: const FakeShaderCompiler(),
      );

      // Recompile with modules in the top-level and in a subdirectory.
      const aSource = 'void main() {}';
      const bSource = 'void func() {}';
      final File sources = outputFile.parent.childFile('a.lib.js.sources')
        ..writeAsStringSync('$aSource$bSource');
      outputFile.parent.childFile('a.lib.js.map').writeAsStringSync('{}{}');
      final String aMetadata = json.encode(
        ModuleMetadata('a.lib.js', 'closure', 'a.map', 'a.lib.js')
          ..addLibrary(LibraryMetadata('lib_a', 'dart:lib_a', ['lib_a.dart']))
          ..toJson(),
      );
      final String bMetadata = json.encode(
        ModuleMetadata('b.lib.js', 'closure', 'b.map', 'b.lib.js')
          ..addLibrary(LibraryMetadata('lib_b', 'dart:lib_b', ['lib_b.dart']))
          ..toJson(),
      );
      final File metadata = outputFile.parent.childFile('a.lib.js.metadata')
        ..writeAsStringSync('$aMetadata$bMetadata');
      outputFile.parent
          .childFile('a.lib.js.json')
          .writeAsStringSync(
            json.encode(<String, Object>{
              'a.lib.js': <String, Object>{
                'code': <int>[0, aSource.length],
                'sourcemap': <int>[0, 2],
                'metadata': <int>[0, aMetadata.length],
              },
              'sub/b.lib.js': <String, Object>{
                'code': <int>[aSource.length, sources.lengthSync()],
                'sourcemap': <int>[2, 4],
                'metadata': <int>[aMetadata.length, metadata.lengthSync()],
              },
            }),
          );

      await webDevFS.update(
        mainUri: outputFile.uri,
        generator: residentCompiler,
        trackWidgetCreation: true,
        invalidatedFiles: <Uri>[],
        packageConfig: PackageConfig.empty,
        pathToReload: '',
        dillOutputPath: '',
        shaderCompiler: const FakeShaderCompiler(),
      );

      final Uint8List? reloadedSources = webDevFS.webAssetServer.getFile(
        WebAssetServer.reloadedSourcesUri.path,
      );
      expect(reloadedSources, isNotNull);
      expect(json.decode(utf8.decode(reloadedSources!)), [
        {
          // The paths within `reloadedSources` should be root-relative and
          // include the base href so they resolve through the same prefix as
          // the initial load (e.g. behind a reverse proxy).
          'src': '$expectedSrcPrefix/a.lib.js',
          'module': 'a.lib.js',
          'libraries': ['dart:lib_a'],
        },
        {
          'src': '$expectedSrcPrefix/sub/b.lib.js',
          'module': 'b.lib.js',
          'libraries': ['dart:lib_b'],
        },
      ]);

      await webDevFS.destroy();
    }, artifactsOverride: Artifacts.test());
  }
}
