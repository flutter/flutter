// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:http_multi_server/http_multi_server.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import '../../dev/felt_config.dart';
import '../../dev/test_platform.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('web_ui_test_platform_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('loopbackHostMiddleware', () {
    final shelf.Handler handler = const shelf.Pipeline()
        .addMiddleware(loopbackHostMiddleware())
        .addHandler((shelf.Request _) => shelf.Response.ok('ok'));

    test('allows loopback request hosts and rejects other hosts', () async {
      for (final url in <String>[
        'http://localhost/test',
        'http://localhost:8080/test',
        'http://127.0.0.1:8080/test',
        'http://[::1]:8080/test',
      ]) {
        final shelf.Response response = await handler(shelf.Request('GET', Uri.parse(url)));
        expect(response.statusCode, HttpStatus.ok, reason: url);
      }

      for (final url in <String>[
        'http://example.com/test',
        'http://example.com:8080/test',
        'http://localhost.example.com/test',
      ]) {
        final shelf.Response response = await handler(shelf.Request('GET', Uri.parse(url)));
        expect(response.statusCode, HttpStatus.forbidden, reason: url);
      }

      for (final host in <String>[
        'localhost:8080',
        '127.0.0.1:8080',
        '[::1]:8080',
        'LOCALHOST:8080',
      ]) {
        final shelf.Response response = await handler(
          shelf.Request(
            'GET',
            Uri.parse('http://localhost/test'),
            headers: <String, String>{HttpHeaders.hostHeader: host},
          ),
        );
        expect(response.statusCode, HttpStatus.ok, reason: host);
      }

      for (final host in <String>[
        'example.com:8080',
        'other.example@localhost',
        'localhost/foo',
        'localhost:8080?x',
        'localhost:8080#x',
      ]) {
        final shelf.Response response = await handler(
          shelf.Request(
            'GET',
            Uri.parse('http://localhost/test'),
            headers: <String, String>{HttpHeaders.hostHeader: host},
          ),
        );
        expect(response.statusCode, HttpStatus.forbidden, reason: host);
      }

      // Rejects non-loopback or malformed Origin and accepts loopback Origin.
      for (final origin in <String>[
        'https://example.com',
        'http://evil.com@localhost',
        'http://localhost/foo',
        'http://localhost?x',
        'http://localhost#x',
      ]) {
        expect(
          (await handler(
            shelf.Request(
              'GET',
              Uri.parse('http://localhost/test'),
              headers: <String, String>{'origin': origin},
            ),
          )).statusCode,
          HttpStatus.forbidden,
          reason: origin,
        );
      }
      expect(
        (await handler(
          shelf.Request(
            'GET',
            Uri.parse('http://localhost/test'),
            headers: <String, String>{'origin': 'http://localhost:8080'},
          ),
        )).statusCode,
        HttpStatus.ok,
      );
    });

    test(
      'rejects non-loopback Host headers over HTTP regardless of forwarded headers or target',
      () async {
        final server = shelf_io.IOServer(await HttpMultiServer.loopback(0));
        server.mount(handler);
        final client = HttpClient();
        try {
          final HttpClientRequest okReq = await client.get('127.0.0.1', server.url.port, '/test');
          final HttpClientResponse okResp = await okReq.close();
          expect(okResp.statusCode, HttpStatus.ok);
          await okResp.drain<void>();

          final HttpClientRequest badReq = await client.get('127.0.0.1', server.url.port, '/test');
          badReq.headers.set(HttpHeaders.hostHeader, 'example.com:${server.url.port}');
          badReq.headers.set('x-forwarded-host', 'localhost');
          final HttpClientResponse badResp = await badReq.close();
          expect(badResp.statusCode, HttpStatus.forbidden);
          await badResp.drain<void>();

          // Absolute request-target with non-loopback Host must still return 403.
          final Socket socket = await Socket.connect(InternetAddress.loopbackIPv4, server.url.port);
          socket.write(
            'GET http://localhost/test HTTP/1.1\r\n'
            'Host: example.com:${server.url.port}\r\n'
            'Connection: close\r\n\r\n',
          );
          await socket.flush();
          final String raw = await utf8.decodeStream(socket);
          await socket.close();
          expect(raw, startsWith('HTTP/1.1 403 '));
        } finally {
          client.close(force: true);
          await server.close();
        }
      },
    );
  });

  test('resolveFileInDirectory keeps file resolution within root', () {
    final root = Directory(p.join(tempDir.path, 'root'))..createSync();
    final insideFile = File(p.join(root.path, 'sub', 'ok.js'))
      ..createSync(recursive: true)
      ..writeAsStringSync('// ok');
    final outsideFile = File(p.join(tempDir.path, 'outside.js'))..writeAsStringSync('// outside');
    Link(p.join(root.path, 'link_out.js')).createSync(outsideFile.path);

    expect(
      resolveFileInDirectory(root, <String>['sub', 'ok.js'])?.path,
      insideFile.resolveSymbolicLinksSync(),
    );
    expect(resolveFileInDirectory(root, const <String>[]), isNull);
    expect(
      resolveFileInDirectory(Directory(p.join(tempDir.path, 'missing')), <String>['ok.js']),
      isNull,
    );
    expect(resolveFileInDirectory(root, <String>['sub']), isNull);
    expect(resolveFileInDirectory(root, <String>['', 'sub', 'ok.js']), isNull);
    expect(resolveFileInDirectory(root, <String>['..', 'outside.js']), isNull);
    expect(resolveFileInDirectory(root, <String>[outsideFile.path]), isNull);
    expect(resolveFileInDirectory(root, <String>['sub', 'ok.js\u0000.js']), isNull);
    expect(resolveFileInDirectory(root, <String>['link_out.js']), isNull);
  });

  test('createDirectoryHandler serves files within root and applies isolation headers', () async {
    final root = Directory(p.join(tempDir.path, 'dir'))..createSync();
    File(p.join(root.path, 'app.js')).writeAsStringSync('// js');
    File(p.join(root.path, 'icon.png')).writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(root.path, 'notes.unknown')).writeAsStringSync('plain');
    final outsideFile = File(p.join(tempDir.path, 'outside.js'))..writeAsStringSync('// outside');
    Link(p.join(root.path, 'link_out.js')).createSync(outsideFile.path);

    final shelf.Handler handler = createDirectoryHandler(root, crossOriginIsolated: true);

    final shelf.Response jsResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/app.js')),
    );
    expect(jsResp.statusCode, HttpStatus.ok);
    expect(await jsResp.readAsString(), '// js');
    expect(jsResp.headers['Cross-Origin-Opener-Policy'], 'same-origin');
    expect(jsResp.headers['Cross-Origin-Embedder-Policy'], 'require-corp');

    final shelf.Response pngResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/icon.png')),
    );
    expect(pngResp.statusCode, HttpStatus.ok);
    expect(pngResp.headers['Cross-Origin-Opener-Policy'], isNull);

    final shelf.Response unknownResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/notes.unknown')),
    );
    expect(unknownResp.statusCode, HttpStatus.internalServerError);

    for (final url in <String>[
      'http://localhost/',
      'http://localhost/..%2foutside.js',
      'http://localhost/link_out.js',
    ]) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.notFound, reason: url);
    }
  });

  test('createSourceHandler serves allowed source extensions within root', () async {
    final root = Directory(p.join(tempDir.path, 'src'))..createSync();
    File(p.join(root.path, 'main.dart')).writeAsStringSync('void main() {}');
    File(p.join(root.path, 'impl.cc')).writeAsStringSync('// cc');
    File(p.join(root.path, 'notes.txt')).writeAsStringSync('text');
    final outsideFile = File(p.join(tempDir.path, 'outside.dart'))..writeAsStringSync('// outside');
    Link(p.join(root.path, 'link_out.dart')).createSync(outsideFile.path);

    final shelf.Handler handler = createSourceHandler(root);

    for (final url in <String>['http://localhost/main.dart', 'http://localhost/impl.cc']) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.ok, reason: url);
    }
    for (final url in <String>[
      'http://localhost/notes.txt',
      'http://localhost/..%2foutside.dart',
      'http://localhost/link_out.dart',
    ]) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.notFound, reason: url);
    }
  });

  test('createAbsolutePackageUrlHandler matches package prefixes within package roots', () async {
    final pkgRoot = Directory(p.join(tempDir.path, 'abs_pkg'))..createSync();
    File(p.join(pkgRoot.path, 'lib', 'part.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('// part');
    final outsideFile = File(p.join(tempDir.path, 'outside.dart'))..writeAsStringSync('// outside');
    Link(p.join(pkgRoot.path, 'link_out.dart')).createSync(outsideFile.path);

    final config = PackageConfig(<Package>[
      Package('abs_pkg', pkgRoot.uri, packageUriRoot: pkgRoot.uri.resolve('lib/')),
    ]);
    final shelf.Handler handler = createAbsolutePackageUrlHandler(config);

    final String rootRelative = p.relative(pkgRoot.path, from: p.rootPrefix(pkgRoot.path));
    final String pkgUrlPrefix = p.split(rootRelative).map(Uri.encodeComponent).join('/');

    final shelf.Response okResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/$pkgUrlPrefix/lib/part.dart')),
    );
    expect(okResp.statusCode, HttpStatus.ok);
    expect(await okResp.readAsString(), '// part');

    for (final url in <String>[
      'http://localhost/$pkgUrlPrefix',
      'http://localhost/$pkgUrlPrefix/link_out.dart',
      'http://localhost/${pkgUrlPrefix}_other/lib/part.dart',
      'http://localhost/$pkgUrlPrefix/..%2foutside.dart',
    ]) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.notFound, reason: url);
    }
  });

  test('createPackageUrlHandler resolves files strictly within package roots', () async {
    final pkgRoot = Directory(p.join(tempDir.path, 'my_pkg'))..createSync();
    final pkgLib = Directory(p.join(pkgRoot.path, 'lib'))..createSync();
    File(p.join(pkgLib.path, 'a.js')).writeAsStringSync('// a');
    final outsideFile = File(p.join(tempDir.path, 'outside.js'))..writeAsStringSync('// outside');
    Link(p.join(pkgLib.path, 'link_out.js')).createSync(outsideFile.path);

    final config = PackageConfig(<Package>[
      Package('my_pkg', pkgRoot.uri, packageUriRoot: pkgLib.uri),
    ]);
    final shelf.Handler handler = createPackageUrlHandler(config);

    for (final url in <String>[
      'http://localhost/packages/my_pkg/a.js',
      'http://localhost/nested/packages/my_pkg/a.js',
      'http://localhost/a:b/packages/my_pkg/a.js',
    ]) {
      final shelf.Response response = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(response.statusCode, HttpStatus.ok, reason: url);
      expect(await response.readAsString(), '// a');
    }

    // Preserves shelf_static conditional caching (ETag / If-None-Match).
    final shelf.Response notModified = await handler(
      shelf.Request(
        'GET',
        Uri.parse('http://localhost/packages/my_pkg/a.js'),
        headers: <String, String>{HttpHeaders.ifNoneMatchHeader: '*'},
      ),
    );
    expect(notModified.statusCode, HttpStatus.notModified);

    for (final url in <String>[
      'http://localhost/',
      'http://localhost/packages/my_pkg',
      'http://localhost/packages/unknown/a.js',
      'http://localhost/packages/my_pkg//outside.js',
      'http://localhost/packages/my_pkg/a.js%00.js',
      'http://localhost/packages/my_pkg/..%2f..%2foutside.js',
      'http://localhost/packages/my_pkg/${Uri.encodeComponent(outsideFile.path)}',
      'http://localhost/packages/my_pkg/link_out.js',
    ]) {
      final shelf.Response response = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(response.statusCode, HttpStatus.notFound, reason: url);
    }
  });

  test('createCanvasKitOverrideHandler serves files strictly under override directory', () async {
    final overrideDir = Directory(p.join(tempDir.path, 'canvaskit_override'))..createSync();
    File(p.join(overrideDir.path, 'canvaskit.js')).writeAsStringSync('// ck');
    File(p.join(overrideDir.path, 'canvaskit.wasm')).writeAsBytesSync(<int>[0, 97, 115, 109]);
    File(p.join(overrideDir.path, 'notes.unknown')).writeAsStringSync('plain');
    final outsideFile = File(p.join(tempDir.path, 'outside.js'))..writeAsStringSync('// outside');
    Link(p.join(overrideDir.path, 'link_out.js')).createSync(outsideFile.path);

    final shelf.Handler disabledHandler = createCanvasKitOverrideHandler(null);
    expect(
      (await disabledHandler(
        shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.js')),
      )).statusCode,
      HttpStatus.notFound,
    );

    final shelf.Handler handler = createCanvasKitOverrideHandler(overrideDir.path);

    final shelf.Response jsResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.js')),
    );
    expect(jsResp.statusCode, HttpStatus.ok);
    expect(jsResp.headers[HttpHeaders.contentTypeHeader], 'text/javascript');
    expect(jsResp.headers['Cross-Origin-Opener-Policy'], isNull);
    expect(await jsResp.readAsString(), '// ck');

    final shelf.Response wasmResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.wasm')),
    );
    expect(wasmResp.statusCode, HttpStatus.ok);
    expect(wasmResp.headers[HttpHeaders.contentTypeHeader], 'application/wasm');
    expect(await wasmResp.read().expand((List<int> b) => b).toList(), <int>[0, 97, 115, 109]);

    final shelf.Response unknownResp = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/canvaskit/notes.unknown')),
    );
    expect(unknownResp.statusCode, HttpStatus.internalServerError);

    for (final url in <String>[
      'http://localhost/other/canvaskit.js',
      'http://localhost/canvaskit',
      'http://localhost/canvaskit/',
      'http://localhost/canvaskit//canvaskit.js',
      'http://localhost/canvaskit/..%2foutside.js',
      'http://localhost/canvaskit/link_out.js',
      'http://localhost/canvaskit/${Uri.encodeComponent(outsideFile.path)}',
    ]) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.notFound, reason: url);
    }
  });

  test('createTestBootstrapHandler validates paths and escapes script literals', () async {
    final suite = TestSuite(
      'test-suite',
      TestBundle('test-bundle', TestSet('engine', 'test/engine'), <CompileConfiguration>[
        CompileConfiguration('dart2js-canvaskit', Compiler.dart2js, Renderer.canvaskit),
        CompileConfiguration('dart2wasm-skwasm', Compiler.dart2wasm, Renderer.skwasm),
      ]),
      RunConfiguration(
        'chrome-run',
        BrowserName.chrome,
        const <String>[],
        CanvasKitVariant.chromium,
        true,
        false,
        false,
        false,
        const <String, bool>{'chrome': true},
      ),
      ArtifactDependencies.none(),
      true,
    );
    final shelf.Handler handler = createTestBootstrapHandler(suite);

    final shelf.Response response = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/sub/a%22%3C!--%3Cscript%3E_test.html')),
    );
    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers['Content-Type'], 'text/html');
    expect(response.headers['Cross-Origin-Opener-Policy'], 'same-origin');
    expect(response.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
    final String body = await response.readAsString();
    expect(
      body,
      contains(r'mainJsPath: "a\"\u003c!--\u003cscript>_test.dart.browser_test.dart.js",'),
    );
    expect(
      body,
      contains(r'mainWasmPath: "a\"\u003c!--\u003cscript>_test.dart.browser_test.dart.wasm",'),
    );
    expect(
      body,
      contains(
        r'jsSupportRuntimePath: "a\"\u003c!--\u003cscript>_test.dart.browser_test.dart.mjs",',
      ),
    );

    for (final url in <String>[
      'http://localhost/',
      'http://localhost/test.dart',
      'http://localhost//foo_test.html',
      'http://localhost/sub//foo_test.html',
    ]) {
      final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(url)));
      expect(resp.statusCode, HttpStatus.notFound, reason: url);
    }
  });
}
