// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/test/flutter_web_platform.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/memory_fs.dart';
import 'package:flutter_tools/src/web/module_metadata.dart';
import 'package:package_config/package_config.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:stream_channel/stream_channel.dart';
import 'package:test_core/backend.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart' hide FakeProcess;
import '../../src/fakes.dart';

/// Thrown by [_RecordingChromiumLauncher] to terminate the browser startup early
/// once browser launch arguments have been intercepted and recorded.
class _TestBrowserLaunchException implements Exception {
  const _TestBrowserLaunchException();
}

/// A test fake [ChromiumLauncher] that captures the `webBrowserFlags` passed to [ChromiumLauncher.launch]
/// for verification in hermetic tests.
class _RecordingChromiumLauncher extends ChromiumLauncher {
  _RecordingChromiumLauncher({
    required super.fileSystem,
    required super.platform,
    required super.processManager,
    required super.operatingSystemUtils,
    required super.browserFinder,
    required super.logger,
  });

  List<String>? lastWebBrowserFlags;

  @override
  Future<Chromium> launch(
    String url, {
    bool headless = false,
    int? debugPort,
    bool skipCheck = false,
    Directory? cacheDir,
    List<String> webBrowserFlags = const <String>[],
  }) async {
    lastWebBrowserFlags = List<String>.from(webBrowserFlags);
    throw const _TestBrowserLaunchException();
  }
}

/// A [WebSocketSink] that forwards to a plain [StreamSink].
class FakeWebSocketSink implements WebSocketSink {
  FakeWebSocketSink(this._sink);

  final StreamSink<Object?> _sink;

  @override
  void add(Object? data) => _sink.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) => _sink.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<Object?> stream) => _sink.addStream(stream);

  @override
  Future<void> close([int? closeCode, String? closeReason]) => _sink.close();

  @override
  Future<void> get done => _sink.done;
}

/// A [WebSocketChannel] whose incoming stream is driven by the test.
class FakeWebSocketChannel extends StreamChannelMixin<Object?> implements WebSocketChannel {
  FakeWebSocketChannel(this.controller) : sink = FakeWebSocketSink(controller.foreign.sink);

  final StreamChannelController<Object?> controller;

  @override
  Stream<Object?> get stream => controller.foreign.stream;

  @override
  final WebSocketSink sink;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;

  @override
  Future<void> get ready async {}
}

class FakeServer implements shelf.Server {
  shelf.Handler? mountedHandler;

  @override
  Future<void> close() async {}

  @override
  void mount(shelf.Handler handler) {
    mountedHandler = handler;
  }

  @override
  Uri get url => Uri.parse('');
}

void main() {
  late FileSystem fileSystem;
  late BufferLogger logger;
  late Platform platform;
  late Artifacts artifacts;
  late ProcessManager processManager;
  late FakeOperatingSystemUtils operatingSystemUtils;
  late Directory tempDir;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    platform = FakePlatform();
    artifacts = Artifacts.test(fileSystem: fileSystem);
    processManager = FakeProcessManager.empty();
    operatingSystemUtils = FakeOperatingSystemUtils();
    tempDir = fileSystem.systemTempDirectory.createTempSync('flutter_web_platform_test.');

    for (final artifact in <HostArtifact>[
      HostArtifact.webPrecompiledDDCCanarySdk,
      HostArtifact.webPrecompiledDDCCanarySdkSourcemaps,
    ]) {
      final artifactFile = artifacts.getHostArtifact(artifact) as File;
      artifactFile.createSync();
      artifactFile.writeAsStringSync(artifact.name);
    }
  });

  tearDown(() {
    tryToDelete(tempDir);
  });

  test('FlutterWebPlatform serves the correct dart_sdk.js (ddc library bundle module system) for the passed web renderer', () async {
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (Platform platform, FileSystem filesystem) => 'chrome',
      logger: logger,
    );
    final server = FakeServer();
    final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
      'ProjectRoot',
      buildDirectory: fileSystem.directory('build'),
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      ),
      chromiumLauncher: chromiumLauncher,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      toolContext: FakeToolContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: logger,
        processManager: processManager,
      ),
      useWasm: false,
      webMemoryFS: WebMemoryFS(),
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
      templateRenderer: const MustacheTemplateRenderer(),
    );
    final shelf.Handler? handler = server.mountedHandler;
    expect(handler, isNotNull);
    handler!;
    final shelf.Response response = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/dart_sdk.js')),
    );
    expect(response.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(
      response.headers[HttpHeaders.contentLengthHeader],
      HostArtifact.webPrecompiledDDCCanarySdk.name.length.toString(),
    );
    final String contents = await response.readAsString();
    expect(contents, HostArtifact.webPrecompiledDDCCanarySdk.name);

    final shelf.Response sourcemapResponse = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/dart_sdk.js.map')),
    );
    expect(sourcemapResponse.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(
      sourcemapResponse.headers[HttpHeaders.contentLengthHeader],
      HostArtifact.webPrecompiledDDCCanarySdkSourcemaps.name.length.toString(),
    );
    expect(
      await sourcemapResponse.readAsString(),
      HostArtifact.webPrecompiledDDCCanarySdkSourcemaps.name,
    );

    final shelf.Response missingWasmResponse = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/main.dart.wasm')),
    );
    expect(missingWasmResponse.statusCode, HttpStatus.notFound);
    await missingWasmResponse.read().drain<void>();

    await webPlatform.close();
  });

  test('createDirectoryHandler sets Cache-Control and cross-origin isolation headers', () async {
    final Directory dir = tempDir.childDirectory('dir')..createSync();
    dir.childFile('index.html').writeAsStringSync('<html></html>');
    dir.childFile('asset.js').writeAsStringSync('// asset');

    final shelf.Handler handler = createDirectoryHandler(dir, crossOriginIsolated: true);

    final shelf.Response htmlResponse = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/index.html')),
    );
    expect(htmlResponse.statusCode, HttpStatus.ok);
    expect(htmlResponse.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(
      htmlResponse.headers[HttpHeaders.contentLengthHeader],
      '<html></html>'.length.toString(),
    );
    expect(htmlResponse.headers['Cross-Origin-Opener-Policy'], 'same-origin');
    expect(htmlResponse.headers['Cross-Origin-Embedder-Policy'], 'credentialless');
    await htmlResponse.read().drain<void>();

    final shelf.Response jsResponse = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/asset.js')),
    );
    expect(jsResponse.statusCode, HttpStatus.ok);
    expect(jsResponse.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(jsResponse.headers[HttpHeaders.contentLengthHeader], '// asset'.length.toString());
    expect(jsResponse.headers['Cross-Origin-Opener-Policy'], isNull);
    await jsResponse.read().drain<void>();
  });

  test('FlutterWebPlatform serves the correct bootstrap files (ddc library bundle module system)', () async {
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (Platform platform, FileSystem filesystem) => 'chrome',
      logger: logger,
    );
    // Generating the bootstrap requires a merged metadata file written during
    // the initial compile to build and inject the correct scripts object.
    final server = FakeServer();
    final webMemoryFS = WebMemoryFS();
    final File source = fileSystem.file('source')..writeAsStringSync('main() {}');
    final File sourcemap = fileSystem.file('sourcemap')..writeAsStringSync('{}');
    final fakeMetadata = ModuleMetadata(
      'main',
      'unused',
      'main.dart.lib.js.map',
      'main.dart.lib.js',
    );
    final File metadata = fileSystem.file('metadata')
      ..writeAsStringSync(jsonEncode(fakeMetadata.toJson()));
    final File manifest = fileSystem.file('manifest')
      ..writeAsStringSync(
        '{"main.dart.lib.js":{"code":[0,${source.lengthSync()}],"sourcemap":[0,${sourcemap.lengthSync()}],"metadata":[0,${metadata.lengthSync()}]}}',
      );
    webMemoryFS.write(source, manifest, sourcemap, metadata);

    final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
      'ProjectRoot',
      buildDirectory: fileSystem.directory('build'),
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      ),
      chromiumLauncher: chromiumLauncher,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      toolContext: FakeToolContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: logger,
        processManager: processManager,
      ),
      useWasm: false,
      webMemoryFS: webMemoryFS,
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
      templateRenderer: const MustacheTemplateRenderer(),
    );
    final shelf.Handler? handler = server.mountedHandler;
    expect(handler, isNotNull);
    handler!;

    final shelf.Response responseBootstrap = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/main.dart.browser_test.dart.js')),
    );
    expect(responseBootstrap.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    final String contentsBootstrap = await responseBootstrap.readAsString();
    expect(contentsBootstrap, contains('ddc_module_loader.js'));
    expect(contentsBootstrap, contains('dart_stack_trace_mapper.js'));
    expect(contentsBootstrap, contains('main_module.bootstrap.js'));

    final shelf.Response responseMainModule = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/main_module.bootstrap.js')),
    );
    expect(responseMainModule.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    final String contentsMainModule = await responseMainModule.readAsString();
    expect(contentsMainModule, contains('on_load_end_bootstrap.js'));
    expect(contentsMainModule, contains('org-dartlang-app:///main.dart'));

    final shelf.Response responseOnLoadEnd = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/on_load_end_bootstrap.js')),
    );
    expect(responseOnLoadEnd.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    final String contentsOnLoadEnd = await responseOnLoadEnd.readAsString();
    expect(contentsOnLoadEnd, contains(r'window.$onLoadEndCallback();'));

    final shelf.Response responseModule = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/main.dart.lib.js')),
    );
    expect(responseModule.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(await responseModule.readAsString(), 'main() {}');

    final shelf.Response responseSourcemap = await handler(
      shelf.Request('GET', Uri.parse('http://localhost/main.dart.lib.js.map')),
    );
    expect(responseSourcemap.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
    expect(await responseSourcemap.readAsString(), '{}');

    await webPlatform.close();
  });

  for (final style in <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
    final os = style == FileSystemStyle.windows ? 'windows' : 'linux';
    test(
      'FlutterWebPlatform sets Cache-Control headers on static and Wasm test assets ($os)',
      () async {
        final testFs = MemoryFileSystem.test(style: style);
        final testPlatform = FakePlatform(operatingSystem: os);
        final testArtifacts = Artifacts.test(fileSystem: testFs);
        final Directory projectDir = testFs.systemTempDirectory.createTempSync(
          'flutter_web_platform_test.',
        );
        final chromiumLauncher = ChromiumLauncher(
          fileSystem: testFs,
          platform: testPlatform,
          processManager: processManager,
          operatingSystemUtils: operatingSystemUtils,
          browserFinder: (Platform platform, FileSystem filesystem) => 'chrome',
          logger: logger,
        );
        final server = FakeServer();
        final Directory buildDirectory = testFs.directory('build')..createSync(recursive: true);
        buildDirectory.childFile('main.dart.mjs').writeAsStringSync('export default {}');
        buildDirectory.childFile('main.dart.wasm').writeAsBytesSync(<int>[0, 97, 115, 109]);

        final Directory flutterJsDir = testFs.directory(
          testArtifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
        )..createSync(recursive: true);
        flutterJsDir.childFile('flutter.js').writeAsStringSync('// flutter.js');

        final String dartSdkPath = testArtifacts.getArtifactPath(
          Artifact.engineDartSdkPath,
          platform: TargetPlatform.web_javascript,
        );
        testFs.file(
            testFs.path.join(dartSdkPath, 'lib', 'dev_compiler', 'ddc', 'ddc_module_loader.js'),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('// ddc_module_loader.js');
        testFs.file(
            testFs.path.join(
              dartSdkPath,
              'lib',
              'dev_compiler',
              'web',
              'dart_stack_trace_mapper.js',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('// mapper.js');

        final Directory testPkgDir = testFs.directory('test_pkg')..createSync(recursive: true);
        testPkgDir.childFile('dart.js').writeAsStringSync('// dart.js');
        testPkgDir.childFile(testFs.path.join('src', 'runner', 'browser', 'static', 'host.dart.js'))
          ..createSync(recursive: true)
          ..writeAsStringSync('// host.dart.js');

        final toolContext = FakeToolContext(
          artifacts: testArtifacts,
          cache: FakeCache(fileSystem: testFs, flutterRoot: testFs.directory('flutter').path),
          fs: testFs,
          logger: logger,
          platform: testPlatform,
          processManager: processManager,
        );
        final File ahemFile =
            testFs.file(
                testFs.path.join(
                  toolContext.cache.flutterRoot,
                  'packages',
                  'flutter_tools',
                  'static',
                  'Ahem.ttf',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsBytesSync(<int>[1, 2, 3]);

        final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
          'ProjectRoot',
          buildDirectory: buildDirectory,
          buildInfo: const BuildInfo(
            BuildMode.debug,
            '',
            packageConfigPath: '.dart_tool/package_config.json',
            treeShakeIcons: false,
          ),
          chromiumLauncher: chromiumLauncher,
          crossOriginIsolation: true,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          flutterTesterBinPath: testArtifacts.getArtifactPath(Artifact.flutterTester),
          toolContext: toolContext,
          useWasm: true,
          webMemoryFS: WebMemoryFS(),
          webRenderer: WebRendererMode.skwasm,
          serverFactory: () async => server,
          testPackageUri: testPkgDir.uri,
          templateRenderer: const MustacheTemplateRenderer(),
        );
        final shelf.Handler handler = server.mountedHandler!;

        for (final assetPath in <String>[
          'flutter.js',
          'ddc_module_loader.js',
          'dart_stack_trace_mapper.js',
          'static/dart.js',
          'host.dart.js',
          'ahem.ttf',
          'main.dart.mjs',
          'main.dart.wasm',
        ]) {
          final shelf.Response response = await handler(
            shelf.Request('GET', Uri.parse('http://localhost/$assetPath')),
          );
          expect(response.statusCode, HttpStatus.ok, reason: assetPath);
          expect(
            response.headers[HttpHeaders.cacheControlHeader],
            'public, max-age=3600',
            reason: assetPath,
          );
          await response.read().drain<void>();
        }

        final shelf.Response ahemResponse = await handler(
          shelf.Request('GET', Uri.parse('http://localhost/ahem.ttf')),
        );
        expect(
          ahemResponse.headers[HttpHeaders.contentLengthHeader],
          ahemFile.lengthSync().toString(),
        );
        await ahemResponse.read().drain<void>();

        final shelf.Response wrapperResponse = await handler(
          shelf.Request('GET', Uri.parse('http://localhost/rendering/sample_test.html')),
        );
        expect(wrapperResponse.statusCode, HttpStatus.ok);
        expect(wrapperResponse.headers[HttpHeaders.cacheControlHeader], isNull);
        final String wrapperHtml = await wrapperResponse.readAsString();
        expect(wrapperHtml, contains('mainWasmPath: "/main.dart.wasm"'));
        expect(wrapperHtml, contains('jsSupportRuntimePath: "/main.dart.mjs"'));

        await webPlatform.close();
      },
    );
  }

  test('FlutterWebPlatform launches Chrome with scale factor and window size flags for goldens alignment', () async {
    final recordingLauncher = _RecordingChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (Platform platform, FileSystem filesystem) => 'chrome',
      logger: logger,
    );
    final server = FakeServer();
    final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
      'ProjectRoot',
      buildDirectory: fileSystem.directory('build'),
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      ),
      chromiumLauncher: recordingLauncher,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      toolContext: FakeToolContext(
        artifacts: artifacts,
        fs: fileSystem,
        logger: logger,
        processManager: processManager,
      ),
      useWasm: false,
      webMemoryFS: WebMemoryFS(),
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
      templateRenderer: const MustacheTemplateRenderer(),
    );

    final suitePlatform = SuitePlatform(Runtime.chrome);
    try {
      await webPlatform.load(
        'test/foo_test.dart',
        suitePlatform,
        SuiteConfiguration.empty,
        Object(),
      );
    } on _TestBrowserLaunchException catch (_) {}

    expect(
      recordingLauncher.lastWebBrowserFlags,
      containsAll(<String>['--force-device-scale-factor=3', '--window-size=800,600']),
    );

    await webPlatform.close();
  });

  BrowserManager createBrowserManager(
    StreamChannelController<Object?> controller,
    Process process,
  ) {
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (Platform platform, FileSystem fileSystem) => 'chrome',
      logger: logger,
    );
    final chromium = Chromium(
      0,
      ChromeConnection('localhost', 1234),
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    return BrowserManager.test(
      chromium,
      Runtime.chrome,
      FakeWebSocketChannel(controller),
      logger,
      const SystemClock(),
    );
  }

  test('BrowserManager reports a disconnect and starts cleanup at once', () {
    // Regression test for https://github.com/flutter/flutter/issues/191920.
    FakeAsync().run((FakeAsync time) {
      logger = BufferLogger.test(verbose: true);
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      createBrowserManager(controller, FakeProcess(exitCode: exitCode.future));

      controller.local.sink.close();
      time.flushMicrotasks();

      expect(logger.errorText, contains('closed its connection to the test host unexpectedly'));
      expect(logger.traceText, contains('Shutting down Chromium.'));

      exitCode.complete(0);
      time.flushMicrotasks();
    });
  });

  test('BrowserManager reports an exit code delivered after cleanup starts', () {
    // Regression test for https://github.com/flutter/flutter/issues/191920.
    FakeAsync().run((FakeAsync time) {
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      createBrowserManager(controller, FakeProcess(exitCode: exitCode.future));

      // A dying process takes its connection with it, and the connection is
      // seen to close before the exit code arrives.
      controller.local.sink.close();
      time.flushMicrotasks();
      // The exit notification can be delivered after cleanup starts. It must
      // not depend on an arbitrary grace period after the channel closes.
      time.elapse(const Duration(seconds: 2));
      exitCode.complete(-9);
      time.flushMicrotasks();

      expect(logger.errorText, contains('closed its connection to the test host unexpectedly'));
      expect(
        logger.errorText,
        contains('exited with code -9 after disconnecting from the test host'),
      );
    });
  });

  test('BrowserManager reports a process exit before the connection closes', () {
    FakeAsync().run((FakeAsync time) {
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      createBrowserManager(controller, FakeProcess(exitCode: exitCode.future));

      exitCode.complete(-9);
      time.flushMicrotasks();

      expect(logger.errorText, contains('exited unexpectedly with code -9'));

      controller.local.sink.close();
      time.flushMicrotasks();

      expect(logger.errorText, contains('closed its connection to the test host unexpectedly'));
    });
  });

  test('BrowserManager does not diagnose an intentional shutdown as a disconnect', () {
    FakeAsync().run((FakeAsync time) {
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      final BrowserManager manager = createBrowserManager(
        controller,
        FakeProcess(exitCode: exitCode.future),
      );

      manager.close();
      controller.local.sink.close();
      time.flushMicrotasks();
      exitCode.complete(-15);
      time.flushMicrotasks();

      expect(logger.errorText, isEmpty);
    });
  });

  test('BrowserManager does not report a clean exit after cleanup', () {
    FakeAsync().run((FakeAsync time) {
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      createBrowserManager(controller, FakeProcess(exitCode: exitCode.future));

      controller.local.sink.close();
      time.flushMicrotasks();
      // A healthy browser may exit normally when closed after its page dies.
      exitCode.complete(0);
      time.flushMicrotasks();

      expect(logger.errorText, contains('closed its connection to the test host unexpectedly'));
      expect(logger.errorText, isNot(contains('exited with code')));
      expect(logger.errorText, isNot(contains('exited unexpectedly')));
    });
  });

  for (final style in <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
    final styleName = style == FileSystemStyle.windows ? 'Windows' : 'POSIX';
    test('createDirectoryHandler keeps file resolution within directory ($styleName)', () async {
      final testFs = MemoryFileSystem.test(style: style);
      final Directory root = testFs.systemTempDirectory.createTempSync('dir_handler_test.');
      final Directory servedDir = root.childDirectory('served')..createSync();
      servedDir.childFile('ok.js').writeAsStringSync('// ok');
      root.childFile('outside.txt').writeAsStringSync('outside');
      final File topFile = testFs.file(
        testFs.path.join(testFs.path.rootPrefix(root.path), 'top.txt'),
      )..writeAsStringSync('top');

      final shelf.Handler handler = createDirectoryHandler(servedDir, crossOriginIsolated: false);

      final shelf.Response okResp = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/ok.js')),
      );
      expect(okResp.statusCode, HttpStatus.ok);
      expect(await okResp.readAsString(), '// ok');

      for (final rawUrl in <String>[
        'http://localhost/',
        'http://localhost//top.txt',
        'http://localhost/..%2foutside.txt',
        'http://localhost/..%5coutside.txt',
        'http://localhost/ok.js%00.txt',
        'http://localhost/${Uri.encodeComponent(topFile.path)}',
        if (style == FileSystemStyle.windows) 'http://localhost/C:/top.txt',
      ]) {
        final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(rawUrl)));
        expect(resp.statusCode, HttpStatus.notFound, reason: rawUrl);
      }
    });
  }

  test(
    'FlutterWebPlatform validates hosts, package paths, golden targets, and wrapper selector',
    () async {
      final Directory projectDir = tempDir.childDirectory('project')..createSync();
      // A flutter_test_config.dart above projectDir must not enable custom golden schemes.
      tempDir.childFile('flutter_test_config.dart').createSync();
      final Link projectDirAlias = tempDir.childLink('project_alias')..createSync(projectDir.path);
      final Directory testDir = projectDir.childDirectory('test')..createSync();
      final File validTestFile = testDir.childFile('widget_test.dart')..createSync();
      final Directory customGoldensDir = testDir.childDirectory('custom_goldens')..createSync();
      customGoldensDir.childFile('flutter_test_config.dart').createSync();
      final File customGoldensTestFile = customGoldensDir.childFile('custom_test.dart')
        ..createSync();
      final Directory outsideDir = tempDir.childDirectory('outside_dir')..createSync();
      final File outsideFile = tempDir.childFile('outside.txt')..writeAsStringSync('outside');
      testDir.childLink('link_test.dart').createSync(outsideFile.path);
      testDir.childLink('outside_goldens').createSync(outsideDir.path);
      testDir.childLink('outside_golden.png').createSync(outsideFile.path);
      testDir
          .childLink('dangling_golden.png')
          .createSync(fileSystem.path.join(outsideDir.path, 'missing.png'));
      final Directory sharedGoldensDir = projectDir.childDirectory('shared_goldens')..createSync();
      testDir.childLink('internal_goldens').createSync(sharedGoldensDir.path);

      final Directory pkgRoot = projectDir.childDirectory('my_pkg')..createSync();
      final Directory pkgLib = pkgRoot.childDirectory('lib')..createSync();
      pkgLib.childFile('a.js').writeAsStringSync('// a');

      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: (Platform platform, FileSystem filesystem) => 'chrome',
        logger: logger,
      );
      final server = FakeServer();
      final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
        projectDir.path,
        buildDirectory: projectDir.childDirectory('build'),
        buildInfo: BuildInfo(
          BuildMode.debug,
          '',
          packageConfigPath: '.dart_tool/package_config.json',
          packageConfig: PackageConfig(<Package>[
            Package('my_pkg', pkgRoot.uri, packageUriRoot: pkgLib.uri),
          ]),
          treeShakeIcons: false,
        ),
        chromiumLauncher: chromiumLauncher,
        crossOriginIsolation: false,
        flutterProject: FlutterProject.fromDirectoryTest(projectDir),
        flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
        toolContext: FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
        useWasm: false,
        webMemoryFS: WebMemoryFS(),
        webRenderer: WebRendererMode.canvaskit,
        serverFactory: () async => server,
        testPackageUri: Uri.parse('test'),
        templateRenderer: const MustacheTemplateRenderer(),
      );
      try {
        final shelf.Handler handler = server.mountedHandler!;

        // Non-loopback or malformed Host or Origin is rejected; loopback hosts succeed.
        for (final host in <String>[
          'example.com:8080',
          'other.example@localhost',
          'localhost/foo',
          'localhost:8080?x',
          'localhost:8080#x',
        ]) {
          expect(
            (await handler(
              shelf.Request(
                'GET',
                Uri.parse('http://localhost/packages/my_pkg/a.js'),
                headers: <String, String>{HttpHeaders.hostHeader: host},
              ),
            )).statusCode,
            HttpStatus.forbidden,
            reason: host,
          );
        }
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
                Uri.parse('http://localhost/packages/my_pkg/a.js'),
                headers: <String, String>{'origin': origin},
              ),
            )).statusCode,
            HttpStatus.forbidden,
            reason: origin,
          );
        }
        for (final host in <String>[
          'localhost:8080',
          '127.0.0.1:8080',
          '[::1]:8080',
          'LOCALHOST:8080',
        ]) {
          final shelf.Response pkgOk = await handler(
            shelf.Request(
              'GET',
              Uri.parse('http://localhost/packages/my_pkg/a.js'),
              headers: <String, String>{
                HttpHeaders.hostHeader: host,
                'origin': 'http://localhost:8080',
              },
            ),
          );
          expect(pkgOk.statusCode, HttpStatus.ok, reason: host);
          expect(await pkgOk.readAsString(), '// a');
        }

        // Package handler rejects invalid and out-of-root paths.
        for (final rawUrl in <String>[
          'http://localhost/',
          'http://localhost/packages/foo.dart',
          'http://localhost/packages/my_pkg//outside.txt',
          'http://localhost/packages/my_pkg/${Uri.encodeComponent(outsideFile.path)}',
          'http://localhost/packages/my_pkg/..%2f..%2foutside.txt',
        ]) {
          final shelf.Response resp = await handler(shelf.Request('GET', Uri.parse(rawUrl)));
          expect(resp.statusCode, HttpStatus.notFound, reason: rawUrl);
        }

        // Wrapper handler encodes quotes and `<` (covering both `</script>` and `<!--<script>`).
        final shelf.Response wrapperResp = await handler(
          shelf.Request('GET', Uri.parse('http://localhost/a%22%3C!--%3Cscript%3E_test.html')),
        );
        expect(wrapperResp.statusCode, HttpStatus.ok);
        expect(
          await wrapperResp.readAsString(),
          contains(r'window.testSelector = "a\"\u003c!--\u003cscript>_test.dart";'),
        );

        // Golden handler requires POST and targets inside projectDir.
        expect(
          (await handler(shelf.Request('GET', Uri.parse('http://localhost/flutter_goldens'))))
              .statusCode,
          HttpStatus.notFound,
        );
        for (final body in <Map<String, String>>[
          <String, String>{'testUri': outsideFile.uri.toString(), 'key': 'a.png'},
          <String, String>{
            'testUri': outsideFile.uri.toString(),
            'key': 'gold://screenshots/widget',
          },
          <String, String>{
            'testUri': testDir.childLink('link_test.dart').uri.toString(),
            'key': 'a.png',
          },
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': '/abs.png'},
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': '//host/outside.png'},
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'file:///outside.png'},
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'C:/outside.png'},
          <String, String>{
            'testUri': validTestFile.uri.toString(),
            'key': 'gold://screenshots/widget',
          },
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'gold:///outside.png'},
          <String, String>{
            'testUri': validTestFile.uri.toString(),
            'key': 'gold://host/../../../outside.png',
          },
          <String, String>{
            'testUri': customGoldensTestFile.uri.toString(),
            'key': 'file:///outside.png',
          },
          <String, String>{
            'testUri': customGoldensTestFile.uri.toString(),
            'key': 'C:/outside.png',
          },
          <String, String>{
            'testUri': customGoldensTestFile.uri.toString(),
            'key': 'gold://host/a%00.png',
          },
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'goldens/a%00.png'},
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': '../../outside.png'},
          <String, String>{
            'testUri': validTestFile.uri.toString(),
            'key': 'outside_goldens/widget.png',
          },
          <String, String>{
            'testUri': validTestFile.uri.toString(),
            'key': 'outside_goldens/new_sub/widget.png',
          },
          <String, String>{
            'testUri': validTestFile.uri.toString(),
            'key': 'outside_goldens%2fwidget.png',
          },
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'outside_golden.png'},
          <String, String>{'testUri': validTestFile.uri.toString(), 'key': 'dangling_golden.png'},
        ]) {
          final shelf.Response resp = await handler(
            shelf.Request(
              'POST',
              Uri.parse('http://localhost/flutter_goldens'),
              body: jsonEncode(body),
            ),
          );
          expect(resp.statusCode, HttpStatus.forbidden, reason: body.toString());
        }
        // Accepts relative keys (including inside symlinked roots/subdirs) and custom comparator
        // schemes when a flutter_test_config.dart exists within the project root.
        final File aliasedTestFile = fileSystem.file(
          fileSystem.path.join(projectDirAlias.path, 'test', 'widget_test.dart'),
        );
        for (final testUri in <Uri>[validTestFile.uri, aliasedTestFile.uri]) {
          for (final key in <String>['goldens/widget.png', 'internal_goldens/widget.png']) {
            final shelf.Response validGolden = await handler(
              shelf.Request(
                'POST',
                Uri.parse('http://localhost/flutter_goldens'),
                body: jsonEncode(<String, String>{'testUri': testUri.toString(), 'key': key}),
              ),
            );
            expect(validGolden.statusCode, HttpStatus.ok, reason: '$testUri $key');
            expect(await validGolden.readAsString(), 'Request must contain bytes in the body.');
          }
        }
        final File aliasedCustomTestFile = fileSystem.file(
          fileSystem.path.join(projectDirAlias.path, 'test', 'custom_goldens', 'custom_test.dart'),
        );
        for (final testUri in <Uri>[customGoldensTestFile.uri, aliasedCustomTestFile.uri]) {
          final shelf.Response validCustomGolden = await handler(
            shelf.Request(
              'POST',
              Uri.parse('http://localhost/flutter_goldens'),
              body: jsonEncode(<String, String>{
                'testUri': testUri.toString(),
                'key': 'gold://screenshots/widget',
              }),
            ),
          );
          expect(validCustomGolden.statusCode, HttpStatus.ok, reason: testUri.toString());
          expect(await validCustomGolden.readAsString(), 'Request must contain bytes in the body.');
        }
      } finally {
        await webPlatform.close();
      }
    },
  );
}
