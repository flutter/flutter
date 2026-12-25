// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:fake_async/fake_async.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/test/flutter_web_platform.dart';
import 'package:flutter_tools/src/test/test_wrapper.dart' show webSuitePlatform;
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/firefox.dart';
import 'package:flutter_tools/src/web/memory_fs.dart';
import 'package:flutter_tools/src/web/module_metadata.dart';
import 'package:package_config/package_config.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:stream_channel/stream_channel.dart';
import 'package:test_core/backend.dart';
import 'package:test_core/src/platform.dart'; // ignore: implementation_imports
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart' hide FakeProcess;
import '../../src/fake_process_manager.dart' as fpm show FakeProcess;
import '../../src/fakes.dart';
import '../../src/test_runner_contexts.dart';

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
    Future<void>? cancel,
  }) async {
    lastWebBrowserFlags = List<String>.from(webBrowserFlags);
    throw const _TestBrowserLaunchException();
  }
}

/// A fake [ChromiumLauncher] that delegates [launch] failures to [onLaunch].
class _ThrowingChromiumLauncher extends ChromiumLauncher {
  _ThrowingChromiumLauncher({
    required super.fileSystem,
    required super.platform,
    required super.processManager,
    required super.operatingSystemUtils,
    required super.browserFinder,
    required super.logger,
    required this.onLaunch,
  });

  final FutureOr<Never> Function() onLaunch;
  int launchCount = 0;

  @override
  Future<Chromium> launch(
    String url, {
    bool headless = false,
    int? debugPort,
    bool skipCheck = false,
    Directory? cacheDir,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) async {
    launchCount++;
    return await onLaunch();
  }
}

/// A [WebSocketSink] that forwards to a plain [StreamSink].
class FakeWebSocketSink implements WebSocketSink {
  FakeWebSocketSink(this._sink);

  final StreamSink<Object?> _sink;
  bool closed = false;

  @override
  void add(Object? data) => _sink.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) => _sink.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<Object?> stream) => _sink.addStream(stream);

  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closed = true;
    return _sink.close();
  }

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
  final FakeWebSocketSink sink;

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

typedef _WebPlatformHarness = ({
  FlutterWebPlatform webPlatform,
  MultiChannel<Object?> hostChannel,
  List<Map<String, Object?>> hostMessages,
  Completer<int> exitCode,
});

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
      browserFinder: (_, _, _) => 'chrome',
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
      browserLauncher: chromiumLauncher,
      context: TestFlutterWebPlatformContext(
        toolContext: FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      ),
      runtime: Runtime.chrome,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      useWasm: false,
      webMemoryFS: WebMemoryFS(),
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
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
      browserFinder: (_, _, _) => 'chrome',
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
      browserLauncher: chromiumLauncher,
      context: TestFlutterWebPlatformContext(
        toolContext: FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      ),
      runtime: Runtime.chrome,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      useWasm: false,
      webMemoryFS: webMemoryFS,
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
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
          browserFinder: (_, _, _) => 'chrome',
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
          browserLauncher: chromiumLauncher,
          context: TestFlutterWebPlatformContext(toolContext: toolContext),
          runtime: Runtime.chrome,
          crossOriginIsolation: true,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          flutterTesterBinPath: testArtifacts.getArtifactPath(Artifact.flutterTester),
          useWasm: true,
          webMemoryFS: WebMemoryFS(),
          webRenderer: WebRendererMode.skwasm,
          serverFactory: () async => server,
          testPackageUri: testPkgDir.uri,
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
      browserFinder: (_, _, _) => 'chrome',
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
      browserLauncher: recordingLauncher,
      context: TestFlutterWebPlatformContext(
        toolContext: FakeToolContext(
          artifacts: artifacts,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      ),
      runtime: Runtime.chrome,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      useWasm: false,
      webMemoryFS: WebMemoryFS(),
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => server,
      testPackageUri: Uri.parse('test'),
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
      browserFinder: (_, _, _) => 'chrome',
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
        browserFinder: (_, _, _) => 'chrome',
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
        browserLauncher: chromiumLauncher,
        context: TestFlutterWebPlatformContext(
          toolContext: FakeToolContext(
            artifacts: artifacts,
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        ),
        runtime: Runtime.chrome,
        crossOriginIsolation: false,
        flutterProject: FlutterProject.fromDirectoryTest(projectDir),
        flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
        useWasm: false,
        webMemoryFS: WebMemoryFS(),
        webRenderer: WebRendererMode.canvaskit,
        serverFactory: () async => server,
        testPackageUri: Uri.parse('test'),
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

  Future<FlutterWebPlatform> startPlatformWithLauncher(
    ChromiumLauncher chromiumLauncher, {
    Future<BrowserManager> Function(Runtime)? browserManagerFactory,
  }) {
    return FlutterWebPlatform.start(
      tempDir.path,
      buildDirectory: fileSystem.directory('build'),
      buildInfo: const BuildInfo(
        BuildMode.debug,
        '',
        packageConfigPath: '.dart_tool/package_config.json',
        treeShakeIcons: false,
      ),
      browserLauncher: chromiumLauncher,
      context: TestFlutterWebPlatformContext(
        toolContext: FakeToolContext(
          artifacts: artifacts,
          cache: FakeCache(
            fileSystem: fileSystem,
            flutterRoot: fileSystem.directory('flutter').path,
          ),
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      ),
      runtime: Runtime.chrome,
      crossOriginIsolation: false,
      flutterProject: FlutterProject.fromDirectoryTest(tempDir),
      flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
      useWasm: true,
      webMemoryFS: WebMemoryFS(),
      webRenderer: WebRendererMode.canvaskit,
      serverFactory: () async => FakeServer(),
      testPackageUri: Uri.parse('test'),
      browserManagerFactory: browserManagerFactory,
    );
  }

  _WebPlatformHarness createWebPlatformHarness(FakeAsync time) {
    final exitCode = Completer<int>();
    final controller = StreamChannelController<Object?>();
    final hostChannel = MultiChannel<Object?>(
      controller.local.cast<String>().transform(jsonDocument),
    );
    final hostMessages = <Map<String, Object?>>[];
    hostChannel.stream.listen((Object? message) {
      hostMessages.add(message! as Map<String, Object?>);
    });

    final BrowserManager manager = createBrowserManager(
      controller,
      FakeProcess(exitCode: exitCode.future),
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (_, _, _) => 'chrome',
      logger: logger,
    );
    late FlutterWebPlatform webPlatform;
    startPlatformWithLauncher(
      chromiumLauncher,
      browserManagerFactory: (_) => Future<BrowserManager>.value(manager),
    ).then((FlutterWebPlatform value) {
      webPlatform = value;
    });
    time.flushMicrotasks();
    return (
      webPlatform: webPlatform,
      hostChannel: hostChannel,
      hostMessages: hostMessages,
      exitCode: exitCode,
    );
  }

  VirtualChannel<Object?> suiteChannelForLoad(
    MultiChannel<Object?> hostChannel,
    List<Map<String, Object?>> hostMessages,
    int suiteId,
  ) {
    final Map<String, Object?> loadMsg = hostMessages.singleWhere(
      (Map<String, Object?> m) => m['command'] == 'loadSuite' && m['id'] == suiteId,
    );
    final Uri suiteUrl = Uri.parse(loadMsg['url']! as String);
    final fragment = jsonDecode(Uri.decodeFull(suiteUrl.fragment)) as Map<String, Object?>;
    expect(fragment['id'], suiteId);
    return hostChannel.virtualChannel((loadMsg['channel']! as num).toInt());
  }

  Map<String, Object?> suiteSuccessMessage() {
    return <String, Object?>{
      'type': 'success',
      'root': <String, Object?>{
        'type': 'group',
        'name': '',
        'metadata': Metadata().serialize(),
        'entries': <Object?>[],
      },
    };
  }

  Future<RunnerSuite> loadSuite(FlutterWebPlatform webPlatform, String fileName) {
    return webPlatform.load(
      tempDir.childDirectory('test').childFile(fileName).path,
      SuitePlatform(Runtime.chrome),
      SuiteConfiguration.empty,
      <String, Object?>{},
    );
  }

  _ThrowingChromiumLauncher createThrowingLauncher(FutureOr<Never> Function() onLaunch) {
    return _ThrowingChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: (_, _, _) => 'chrome',
      logger: logger,
      onLaunch: onLaunch,
    );
  }

  test('FlutterWebPlatform.load releases _suiteLock and closes stalled iframe on 3m timeout', () {
    FakeAsync().run((FakeAsync time) {
      final _WebPlatformHarness harness = createWebPlatformHarness(time);

      Object? firstError;
      loadSuite(
        harness.webPlatform,
        'stalled_test.dart',
      ).then<void>((_) {}, onError: (Object error) => firstError = error);
      time.flushMicrotasks();

      final VirtualChannel<Object?> firstSuiteChannel = suiteChannelForLoad(
        harness.hostChannel,
        harness.hostMessages,
        0,
      );

      time.elapse(const Duration(seconds: 45));
      expect(logger.statusText, contains('Chrome Web Test Timeout Diagnostic'));
      expect(firstError, isNull);

      time.elapse(const Duration(minutes: 2, seconds: 15));
      expect(
        firstError,
        isA<ToolExit>().having(
          (ToolExit e) => e.message,
          'message',
          contains('Failing this suite so the remaining suites can run.'),
        ),
      );
      expect(logger.errorText, contains('Hard timeout of 3 minutes reached for test suite'));
      expect(
        harness.hostMessages.where(
          (Map<String, Object?> m) => m['command'] == 'closeSuite' && m['id'] == 0,
        ),
        hasLength(1),
      );

      // Late frames sent by the stalled iframe before Chrome processes
      // closeSuite must be ignored because suiteChannel was closed on timeout.
      // deserializeSuite wraps suiteChannel in a nested MultiChannel whose
      // default channel 0 carries load messages.
      final firstRemoteChannel = MultiChannel<Object?>(firstSuiteChannel);
      firstRemoteChannel.sink.add(suiteSuccessMessage());
      firstRemoteChannel.sink.add(<String, Object?>{
        'type': 'error',
        'error': <String, Object?>{
          'type': 'StateError',
          'toString': 'Bad state: late error',
          'message': 'late error',
          'supertype': null,
          'stackChain': '',
        },
      });
      time.flushMicrotasks();

      // Next suite must acquire _suiteLock immediately rather than deadlocking.
      RunnerSuite? secondSuite;
      Object? secondError;
      loadSuite(harness.webPlatform, 'healthy_test.dart').then<void>(
        (RunnerSuite suite) => secondSuite = suite,
        onError: (Object error) => secondError = error,
      );
      time.flushMicrotasks();

      final VirtualChannel<Object?> secondSuiteChannel = suiteChannelForLoad(
        harness.hostChannel,
        harness.hostMessages,
        1,
      );
      MultiChannel<Object?>(secondSuiteChannel).sink.add(suiteSuccessMessage());
      time.flushMicrotasks();

      expect(secondError, isNull);
      expect(secondSuite, isNotNull);

      // A delayed channel close from the stalled suite must not double-release
      // _suiteLock or send a duplicate closeSuite command.
      firstSuiteChannel.sink.close();
      time.flushMicrotasks();
      expect(
        harness.hostMessages.where(
          (Map<String, Object?> m) => m['command'] == 'closeSuite' && m['id'] == 0,
        ),
        hasLength(1),
      );

      secondSuite!.close();
      harness.webPlatform.close();
      time.flushMicrotasks();
      harness.exitCode.complete(0);
      time.flushMicrotasks();
    });
  });

  test('FlutterWebPlatform.load releases _suiteLock when suite load fails', () {
    FakeAsync().run((FakeAsync time) {
      final _WebPlatformHarness harness = createWebPlatformHarness(time);

      Object? firstError;
      loadSuite(
        harness.webPlatform,
        'failing_test.dart',
      ).then<void>((_) {}, onError: (Object error) => firstError = error);
      time.flushMicrotasks();

      final VirtualChannel<Object?> firstSuiteChannel = suiteChannelForLoad(
        harness.hostChannel,
        harness.hostMessages,
        0,
      );
      MultiChannel<Object?>(firstSuiteChannel).sink
          .add(<String, Object?>{'type': 'loadException', 'message': 'boom'});
      time.flushMicrotasks();

      expect(firstError.toString(), contains('boom'));
      expect(
        harness.hostMessages.where(
          (Map<String, Object?> m) => m['command'] == 'closeSuite' && m['id'] == 0,
        ),
        hasLength(1),
      );

      // Confirm cancelWatchdogs() cleared the 45s and 3m timers for the failed suite.
      time.elapse(const Duration(minutes: 3));
      expect(logger.statusText, isEmpty);
      expect(logger.errorText, isEmpty);

      RunnerSuite? secondSuite;
      loadSuite(
        harness.webPlatform,
        'healthy_test.dart',
      ).then<void>((RunnerSuite suite) => secondSuite = suite);
      time.flushMicrotasks();

      final VirtualChannel<Object?> secondSuiteChannel = suiteChannelForLoad(
        harness.hostChannel,
        harness.hostMessages,
        1,
      );
      MultiChannel<Object?>(secondSuiteChannel).sink.add(suiteSuccessMessage());
      time.flushMicrotasks();

      expect(secondSuite, isNotNull);

      firstSuiteChannel.sink.close();
      secondSuite!.close();
      harness.webPlatform.close();
      time.flushMicrotasks();
      harness.exitCode.complete(0);
      time.flushMicrotasks();
    });
  });

  test(
    'FlutterWebPlatform.load releases _suiteLock when _launchBrowser throws Exception',
    () async {
      final _ThrowingChromiumLauncher launcher = createThrowingLauncher(
        () => throw const _TestBrowserLaunchException(),
      );
      final FlutterWebPlatform webPlatform = await startPlatformWithLauncher(launcher);

      await expectLater(
        loadSuite(webPlatform, 'first_test.dart'),
        throwsA(isA<_TestBrowserLaunchException>()),
      );
      await expectLater(
        loadSuite(webPlatform, 'second_test.dart'),
        throwsA(isA<_TestBrowserLaunchException>()),
      );
      expect(launcher.launchCount, 2);

      await webPlatform.close();
    },
  );

  test('FlutterWebPlatform.load releases _suiteLock before closing pool when _launchBrowser throws Error', () async {
    final _ThrowingChromiumLauncher launcher = createThrowingLauncher(
      () => throw StateError('launch failed'),
    );
    final FlutterWebPlatform webPlatform = await startPlatformWithLauncher(launcher);

    await expectLater(loadSuite(webPlatform, 'first_test.dart'), throwsA(isA<StateError>()));
    await expectLater(loadSuite(webPlatform, 'second_test.dart'), throwsA(isA<StateError>()));
    expect(launcher.launchCount, 1);

    await webPlatform.close();
  });

  test('FlutterWebPlatform.load releases _suiteLock if closed while load completes', () {
    FakeAsync().run((FakeAsync time) {
      final _WebPlatformHarness harness = createWebPlatformHarness(time);

      Object? firstError;
      loadSuite(
        harness.webPlatform,
        'first_test.dart',
      ).then<void>((_) {}, onError: (Object error) => firstError = error);
      time.flushMicrotasks();

      Object? queuedError;
      loadSuite(
        harness.webPlatform,
        'queued_test.dart',
      ).then<void>((_) {}, onError: (Object error) => queuedError = error);
      time.flushMicrotasks();

      final VirtualChannel<Object?> firstSuiteChannel = suiteChannelForLoad(
        harness.hostChannel,
        harness.hostMessages,
        0,
      );
      // Close the platform while first load is in-flight and second load is
      // queued on _suiteLock.request().
      harness.webPlatform.close();
      MultiChannel<Object?>(firstSuiteChannel).sink.add(suiteSuccessMessage());
      time.flushMicrotasks();

      expect(firstError, isA<StateError>());
      expect(queuedError, isA<StateError>());

      firstSuiteChannel.sink.close();
      harness.exitCode.complete(0);
      time.flushMicrotasks();
    });
  });

  test('FlutterWebPlatform.load does not launch browser for queued load after close', () async {
    final launchGate = Completer<void>();
    final _ThrowingChromiumLauncher launcher = createThrowingLauncher(() async {
      await launchGate.future;
      throw const _TestBrowserLaunchException();
    });
    final FlutterWebPlatform webPlatform = await startPlatformWithLauncher(launcher);

    final Future<RunnerSuite> firstLoad = loadSuite(webPlatform, 'first_test.dart');
    final Future<RunnerSuite> queuedLoad = loadSuite(webPlatform, 'queued_test.dart');
    // Let firstLoad reach _launchBrowser and queuedLoad wait on _suiteLock.
    await Future<void>.value();
    final Future<void> firstLoadExpectation = expectLater(
      firstLoad,
      throwsA(isA<_TestBrowserLaunchException>()),
    );
    final Future<void> queuedLoadExpectation = expectLater(queuedLoad, throwsA(isA<StateError>()));

    final Future<void> closeFuture = webPlatform.close();
    await Future<void>.value();

    launchGate.complete();
    await closeFuture;
    await firstLoadExpectation;
    await queuedLoadExpectation;
    expect(launcher.launchCount, 1);
  });

  test('FlutterWebPlatform.load closes newly launched BrowserManager if closed while launch is in flight', () {
    FakeAsync().run((FakeAsync time) {
      logger = BufferLogger.test(verbose: true);
      final exitCode = Completer<int>();
      final controller = StreamChannelController<Object?>();
      final launchGate = Completer<BrowserManager>();
      final BrowserManager manager = createBrowserManager(
        controller,
        FakeProcess(exitCode: exitCode.future),
      );
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: (_, _, _) => 'chrome',
        logger: logger,
      );
      late FlutterWebPlatform webPlatform;
      startPlatformWithLauncher(
        chromiumLauncher,
        browserManagerFactory: (_) => launchGate.future,
      ).then((FlutterWebPlatform value) {
        webPlatform = value;
      });
      time.flushMicrotasks();

      Object? firstError;
      loadSuite(
        webPlatform,
        'first_test.dart',
      ).then<void>((_) {}, onError: (Object error) => firstError = error);
      Object? queuedError;
      loadSuite(
        webPlatform,
        'queued_test.dart',
      ).then<void>((_) {}, onError: (Object error) => queuedError = error);
      time.flushMicrotasks();

      // Close the platform while _browserManager is still null, so _closeMemo
      // runs before the in-flight browser launch completes.
      webPlatform.close();
      time.flushMicrotasks();
      expect(logger.traceText, isNot(contains('Shutting down Chromium.')));

      launchGate.complete(manager);
      time.flushMicrotasks();

      expect(firstError, isA<StateError>());
      expect(queuedError, isA<StateError>());
      expect(logger.traceText, contains('Shutting down Chromium.'));

      exitCode.complete(0);
      time.flushMicrotasks();
    });
  });

  group('Non-Blink FlutterWebPlatform and BrowserManager', () {
    Future<({FlutterWebPlatform webPlatform, FakeServer server, BufferLogger logger})>
    startNonBlinkPlatform({
      required MemoryFileSystem fs,
      required Runtime runtime,
      required WebTestBrowserLauncher launcher,
      required bool crossOriginIsolation,
      required WebRendererMode webRenderer,
      bool useWasm = false,
      bool headless = true,
      bool pauseAfterLoad = false,
      List<String> webBrowserFlags = const <String>[],
      PackageConfig? packageConfig,
      Directory? projectDir,
      FakeProcessManager? fakeProcessManager,
    }) async {
      final localLogger = BufferLogger.test();
      final localArtifacts = Artifacts.test(fileSystem: fs);
      final Directory resolvedProjectDir =
          projectDir ?? fs.systemTempDirectory.createTempSync('project.');
      final server = FakeServer();
      final Directory flutterJsDir = fs.directory(
        localArtifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      )..createSync(recursive: true);
      flutterJsDir.childFile('flutter.js').writeAsStringSync('// flutter.js');

      final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
        resolvedProjectDir.path,
        buildDirectory: resolvedProjectDir.childDirectory('build'),
        buildInfo: BuildInfo(
          BuildMode.debug,
          '',
          packageConfigPath: '.dart_tool/package_config.json',
          packageConfig: packageConfig ?? PackageConfig.empty,
          treeShakeIcons: false,
        ),
        browserLauncher: launcher,
        context: TestFlutterWebPlatformContext(
          toolContext: FakeToolContext(
            artifacts: localArtifacts,
            fs: fs,
            logger: localLogger,
            processManager: fakeProcessManager ?? FakeProcessManager.empty(),
          ),
        ),
        runtime: runtime,
        headless: headless,
        webBrowserFlags: webBrowserFlags,
        crossOriginIsolation: crossOriginIsolation,
        flutterProject: FlutterProject.fromDirectoryTest(resolvedProjectDir),
        flutterTesterBinPath: localArtifacts.getArtifactPath(Artifact.flutterTester),
        useWasm: useWasm,
        webMemoryFS: WebMemoryFS(),
        webRenderer: webRenderer,
        pauseAfterLoad: pauseAfterLoad,
        serverFactory: () async => server,
        testPackageUri: Uri.parse('test'),
      );
      return (webPlatform: webPlatform, server: server, logger: localLogger);
    }

    test('serves full CanvasKit variant, wasmAllowList, loader .catch, require-corp COI headers, and FLUTTER_TEST_BROWSER=firefox', () async {
      final fs = MemoryFileSystem.test();
      final localArtifacts = Artifacts.test(fileSystem: fs);
      final Directory pkgRoot = fs.directory('/pkg_root')..createSync(recursive: true);
      final Directory pkgLib = pkgRoot.childDirectory('lib')..createSync(recursive: true);
      pkgLib.childFile('worker.mjs').writeAsStringSync('export default 1;');
      fs.file('test/support.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// support');
      final Directory canvasKitDir = fs.directory(
        fs.path.join(localArtifacts.getHostArtifact(HostArtifact.flutterWebSdk).path, 'canvaskit'),
      )..createSync(recursive: true);
      canvasKitDir.childFile('canvaskit.js').writeAsStringSync('// ck js');
      canvasKitDir.childFile('canvaskit.wasm').writeAsBytesSync(<int>[0, 97, 115, 109]);
      fs.file(localArtifacts.getHostArtifact(kDDCSdkArtifactMap[WebRendererMode.canvaskit]!).path)
        ..createSync(recursive: true)
        ..writeAsStringSync('// sdk');
      fs.file(
          localArtifacts
              .getHostArtifact(kDDCSdkSourcemapsArtifactMap[WebRendererMode.canvaskit]!)
              .path,
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');

      final recordingLauncher = _RecordingWebTestBrowserLauncher();
      final (
        :FlutterWebPlatform webPlatform,
        :FakeServer server,
        logger: BufferLogger localLogger,
      ) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: recordingLauncher,
        crossOriginIsolation: true,
        webRenderer: WebRendererMode.skwasm,
        useWasm: true,
        headless: false,
        webBrowserFlags: const <String>['--custom-ff-flag'],
        packageConfig: PackageConfig(<Package>[
          Package('my_pkg', pkgRoot.uri, packageUriRoot: pkgLib.uri),
        ]),
      );

      expect(webPlatform.testGoldenComparator.environment['FLUTTER_TEST_BROWSER'], 'firefox');
      // Starting the platform does not print prose to stdout before any golden runs.
      expect(localLogger.statusText, isEmpty);

      final shelf.Handler handler = server.mountedHandler!;
      final shelf.Response wrapperResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
      );
      expect(wrapperResponse.statusCode, HttpStatus.ok);
      expect(wrapperResponse.headers['Cross-Origin-Opener-Policy'], 'same-origin');
      expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      final String wrapperHtml = await wrapperResponse.readAsString();
      expect(wrapperHtml, contains('canvasKitVariant: "full"'));
      expect(wrapperHtml, contains('gecko: true'));
      expect(wrapperHtml, contains('webkit: true'));
      expect(wrapperHtml, contains("type: 'loadException'"));
      expect(wrapperHtml, contains('stack.includes(errorText)'));

      final shelf.Response flutterJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/flutter.js')),
      );
      expect(flutterJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await flutterJsResponse.read().drain<void>();

      final shelf.Response testJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/support.js')),
      );
      expect(testJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await testJsResponse.read().drain<void>();

      final shelf.Response pkgMjsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/packages/my_pkg/worker.mjs')),
      );
      expect(pkgMjsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await pkgMjsResponse.read().drain<void>();

      final shelf.Response ckJsResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.js')),
      );
      expect(ckJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await ckJsResponse.read().drain<void>();

      final shelf.Response ckWasmResponse = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/canvaskit/canvaskit.wasm')),
      );
      expect(ckWasmResponse.headers['Cross-Origin-Embedder-Policy'], isNull);
      await ckWasmResponse.read().drain<void>();

      final (
        webPlatform: FlutterWebPlatform ddcPlatform,
        server: FakeServer ddcServer,
        logger: _,
      ) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: _RecordingWebTestBrowserLauncher(),
        crossOriginIsolation: true,
        webRenderer: WebRendererMode.canvaskit,
      );
      final shelf.Response sdkJsResponse = await ddcServer.mountedHandler!(
        shelf.Request('GET', Uri.parse('http://localhost/dart_sdk.js')),
      );
      expect(sdkJsResponse.statusCode, HttpStatus.ok);
      expect(sdkJsResponse.headers['Cross-Origin-Embedder-Policy'], 'require-corp');
      await sdkJsResponse.read().drain<void>();

      final shelf.Response sdkMapResponse = await ddcServer.mountedHandler!(
        shelf.Request('GET', Uri.parse('http://localhost/dart_sdk.js.map')),
      );
      expect(sdkMapResponse.statusCode, HttpStatus.ok);
      expect(sdkMapResponse.headers['Cross-Origin-Embedder-Policy'], isNull);
      await sdkMapResponse.read().drain<void>();
      await ddcPlatform.close();

      try {
        await webPlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}

      expect(recordingLauncher.lastHeadless, isFalse);
      expect(recordingLauncher.lastWebBrowserFlags, <String>['--custom-ff-flag']);

      await webPlatform.close();
    });

    test('logs non-Chrome Skia Gold note once on first golden request and skips for json/silent reporters', () async {
      for (final reporter in <String>['compact', 'json', 'silent']) {
        final fs = MemoryFileSystem.test();
        final Directory projectDir = fs.directory('/project')..createSync(recursive: true);
        final File testFile = projectDir.childFile('test/sample_test.dart')
          ..createSync(recursive: true);

        await Configuration.empty.change(reporter: reporter).asCurrent(() async {
          final (
            :FlutterWebPlatform webPlatform,
            :FakeServer server,
            logger: BufferLogger localLogger,
          ) = await startNonBlinkPlatform(
            fs: fs,
            runtime: Runtime.firefox,
            launcher: _RecordingWebTestBrowserLauncher(),
            crossOriginIsolation: false,
            webRenderer: WebRendererMode.canvaskit,
            projectDir: projectDir,
          );

          expect(localLogger.statusText, isEmpty);

          final String payload = jsonEncode(<String, Object?>{
            'key': 'gold.png',
            'testUri': testFile.uri.toString(),
            'bytes': base64.encode(<int>[1, 2, 3]),
          });
          // Exercise _goldenFileHandler twice (compile will fail harmlessly in empty FakeProcessManager,
          // returning an error response after the note gate runs).
          for (var i = 0; i < 2; i++) {
            final shelf.Response resp = await server.mountedHandler!(
              shelf.Request('POST', Uri.parse('http://localhost/flutter_goldens'), body: payload),
            );
            await resp.read().drain<void>();
          }

          final int noteCount = 'Skia Gold does not currently maintain baselines'
              .allMatches(localLogger.statusText)
              .length;
          expect(noteCount, reporter == 'compact' ? 1 : 0);

          await webPlatform.close();
        });
      }
    });

    test(
      'omits wrapper HTML COI headers when crossOriginIsolation is false even for skwasm',
      () async {
        final fs = MemoryFileSystem.test();
        final (
          :FlutterWebPlatform webPlatform,
          :FakeServer server,
          logger: _,
        ) = await startNonBlinkPlatform(
          fs: fs,
          runtime: Runtime.firefox,
          launcher: _RecordingWebTestBrowserLauncher(),
          crossOriginIsolation: false,
          webRenderer: WebRendererMode.skwasm,
          useWasm: true,
        );

        final shelf.Response wrapperResponse = await server.mountedHandler!(
          shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
        );
        expect(wrapperResponse.headers['Cross-Origin-Opener-Policy'], isNull);
        expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], isNull);
        await wrapperResponse.read().drain<void>();

        await webPlatform.close();
      },
    );

    test('Chrome applies default --window-size=800,600 unless overridden and sends COI headers when enabled', () async {
      final fs = MemoryFileSystem.test();
      final defaultLauncher = _RecordingWebTestBrowserLauncher();
      final (
        webPlatform: FlutterWebPlatform defaultPlatform,
        server: FakeServer defaultServer,
        logger: _,
      ) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.chrome,
        launcher: defaultLauncher,
        crossOriginIsolation: true,
        webRenderer: WebRendererMode.canvaskit,
      );
      final shelf.Response wrapperResponse = await defaultServer.mountedHandler!(
        shelf.Request('GET', Uri.parse('http://localhost/widgets/basic_test.html')),
      );
      expect(wrapperResponse.headers['Cross-Origin-Embedder-Policy'], 'credentialless');
      expect(await wrapperResponse.readAsString(), contains("type: 'loadException'"));
      try {
        await defaultPlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.chrome),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}
      expect(defaultLauncher.lastWebBrowserFlags, contains('--window-size=800,600'));
      await defaultPlatform.close();

      final overrideLauncher = _RecordingWebTestBrowserLauncher();
      final (
        webPlatform: FlutterWebPlatform overridePlatform,
        server: _,
        logger: _,
      ) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.chrome,
        launcher: overrideLauncher,
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
        webBrowserFlags: const <String>['--window-size=1024,768'],
      );
      try {
        await overridePlatform.load(
          'test/widgets/basic_test.dart',
          SuitePlatform(Runtime.chrome),
          SuiteConfiguration.empty,
          Object(),
        );
      } on _TestBrowserLaunchException catch (_) {}
      expect(overrideLauncher.lastWebBrowserFlags, contains('--window-size=1024,768'));
      expect(overrideLauncher.lastWebBrowserFlags, isNot(contains('--window-size=800,600')));
      await overridePlatform.close();
    });

    test('FlutterWebPlatform.load forwards SuitePlatform into deserialized RunnerSuite', () {
      FakeAsync().run((FakeAsync time) {
        final _WebPlatformHarness harness = createWebPlatformHarness(time);
        final SuitePlatform expectedPlatform = webSuitePlatform(
          Runtime.firefox,
          platform: FakePlatform(),
          useWasm: true,
        );

        RunnerSuite? loadedSuite;
        harness.webPlatform
            .load(
              tempDir.childDirectory('test').childFile('firefox_wasm_test.dart').path,
              expectedPlatform,
              SuiteConfiguration.empty,
              <String, Object?>{},
            )
            .then((RunnerSuite suite) => loadedSuite = suite);
        time.flushMicrotasks();

        final VirtualChannel<Object?> suiteChannel = suiteChannelForLoad(
          harness.hostChannel,
          harness.hostMessages,
          0,
        );
        MultiChannel<Object?>(suiteChannel).sink.add(suiteSuccessMessage());
        time.flushMicrotasks();

        expect(loadedSuite, isNotNull);
        expect(loadedSuite!.platform.runtime, Runtime.firefox);
        expect(loadedSuite!.platform.compiler, Compiler.dart2wasm);
        expect(loadedSuite!.platform.os.identifier, 'linux');

        unawaited(loadedSuite!.close());
        unawaited(harness.webPlatform.close());
        harness.exitCode.complete(0);
        time.flushMicrotasks();
      });
    });

    test('FlutterWebPlatform.close cancels and cleans up in-flight Firefox Xvfb launch immediately', () async {
      final fs = MemoryFileSystem.test();
      final xvfbStdout = StreamController<List<int>>();
      final xvfbStderr = StreamController<List<int>>();
      final xvfbExit = Completer<int>();
      final killedSignals = <io.ProcessSignal>[];
      final xvfbProcess = _SignalRecordingProcess(
        stdoutController: xvfbStdout,
        stderrController: xvfbStderr,
        exitCompleter: xvfbExit,
        onKill: (io.ProcessSignal signal) {
          killedSignals.add(signal);
          if (!xvfbExit.isCompleted) {
            xvfbExit.complete(0);
          }
        },
      );
      final localProcessManager = FakeProcessManager.list(<FakeCommand>[
        FakeCommand(
          command: const <String>[
            'Xvfb',
            '-displayfd',
            '1',
            '-screen',
            '0',
            '1280x800x24',
            '-ac',
            '-nolisten',
            'tcp',
          ],
          process: xvfbProcess,
        ),
      ]);
      final localLogger = BufferLogger.test();
      final launcher = FirefoxLauncher(
        fileSystem: fs,
        platform: FakePlatform(
          environment: const <String, String>{kFirefoxEnvironment: '/opt/firefox/firefox'},
        ),
        processManager: localProcessManager,
        logger: localLogger,
      );
      final (:FlutterWebPlatform webPlatform, server: _, logger: _) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: launcher,
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
      );

      final Future<RunnerSuite> loadFuture = webPlatform.load(
        'test/widgets/basic_test.dart',
        SuitePlatform(Runtime.firefox),
        SuiteConfiguration.empty,
        Object(),
      );
      // Let launch enter _startXvfb() and wait on Xvfb stdout.
      await pumpEventQueue();
      expect(killedSignals, isEmpty);

      // Closing the platform must cancel _startXvfb() and terminate Xvfb before close() completes.
      await webPlatform.close();
      expect(killedSignals, contains(io.ProcessSignal.sigterm));
      await expectLater(loadFuture, throwsA(isA<StateError>()));
      expect(localProcessManager, hasNoRemainingExpectations);
      await xvfbStdout.close();
      await xvfbStderr.close();
    });

    test('FlutterWebPlatform.close bounds wait when an unresponsive launcher ignores cancel', () {
      FakeAsync().run((FakeAsync time) {
        final neverCompleter = Completer<WebTestBrowser>();
        late FlutterWebPlatform webPlatform;
        startNonBlinkPlatform(
          fs: MemoryFileSystem.test(),
          runtime: Runtime.firefox,
          launcher: _PendingBrowserLauncher(neverCompleter.future),
          crossOriginIsolation: false,
          webRenderer: WebRendererMode.canvaskit,
        ).then((record) => webPlatform = record.webPlatform);
        time.flushMicrotasks();

        unawaited(
          webPlatform
              .load(
                'test/widgets/basic_test.dart',
                SuitePlatform(Runtime.firefox),
                SuiteConfiguration.empty,
                Object(),
              )
              .then<void>((_) {}, onError: (_) {}),
        );
        time.flushMicrotasks();

        var closed = false;
        webPlatform.close().then((_) => closed = true);
        time.elapse(const Duration(seconds: 14));
        expect(closed, isFalse);

        time.elapse(const Duration(seconds: 2));
        expect(closed, isTrue);
      });
    });

    test('FlutterWebPlatform.close waits past 5s for SIGTERM-ignoring browser teardown before returning', () {
      FakeAsync().run((FakeAsync time) {
        final closeGate = Completer<void>();
        final browser = _CloseTrackingBrowser(closeCompleter: closeGate);
        late FlutterWebPlatform webPlatform;
        startNonBlinkPlatform(
          fs: MemoryFileSystem.test(),
          runtime: Runtime.firefox,
          launcher: _FixedBrowserLauncher(browser),
          crossOriginIsolation: false,
          webRenderer: WebRendererMode.canvaskit,
        ).then((record) => webPlatform = record.webPlatform);
        time.flushMicrotasks();

        unawaited(
          webPlatform
              .load(
                'test/widgets/basic_test.dart',
                SuitePlatform(Runtime.firefox),
                SuiteConfiguration.empty,
                Object(),
              )
              .then<void>((_) {}, onError: (_) {}),
        );
        time.flushMicrotasks();

        var closed = false;
        webPlatform.close().then((_) => closed = true);
        time.elapse(const Duration(seconds: 6));
        expect(browser.closed, isTrue);
        expect(closed, isFalse);

        closeGate.complete();
        time.flushMicrotasks();
        expect(closed, isTrue);
      });
    });

    test('caches first browser launch ToolExit so subsequent suites fail immediately without relaunching', () async {
      final fs = MemoryFileSystem.test();
      final launcher = _RecordingWebTestBrowserLauncher(
        onLaunch: () => throwToolExit('Timed out waiting for Firefox'),
      );
      final (:FlutterWebPlatform webPlatform, server: _, logger: _) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: launcher,
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
      );

      await expectLater(
        () => webPlatform.load(
          'test/a_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        ),
        throwsToolExit(message: 'Timed out waiting for Firefox'),
      );
      await expectLater(
        () => webPlatform.load(
          'test/b_test.dart',
          SuitePlatform(Runtime.firefox),
          SuiteConfiguration.empty,
          Object(),
        ),
        throwsToolExit(message: 'Timed out waiting for Firefox'),
      );
      expect(launcher.launchCount, 1);

      await webPlatform.close();
    });

    test('FlutterWebPlatform.close cancels and awaits in-flight browser launch teardown before returning', () async {
      final fs = MemoryFileSystem.test();
      final closeCompleter = Completer<void>();
      final browser = _CloseTrackingBrowser(closeCompleter: closeCompleter);
      final (:FlutterWebPlatform webPlatform, server: _, logger: _) = await startNonBlinkPlatform(
        fs: fs,
        runtime: Runtime.firefox,
        launcher: _FixedBrowserLauncher(browser),
        crossOriginIsolation: false,
        webRenderer: WebRendererMode.canvaskit,
      );

      Object? loadError;
      final Future<void> loadFuture = webPlatform
          .load(
            'test/in_flight_test.dart',
            SuitePlatform(Runtime.firefox),
            SuiteConfiguration.empty,
            Object(),
          )
          .then<void>((_) {}, onError: (Object e) => loadError = e);

      // Allow _launchBrowser to spawn the browser and enter WebSocket wait.
      await pumpEventQueue();
      expect(browser.closed, isFalse);

      var platformClosed = false;
      final Future<void> closeFuture = webPlatform.close().then((_) => platformClosed = true);
      await pumpEventQueue();

      // close() triggered browser.close() and is still awaiting its completion.
      expect(browser.closed, isTrue);
      expect(platformClosed, isFalse);

      closeCompleter.complete();
      await closeFuture;
      await loadFuture;

      expect(platformClosed, isTrue);
      expect(loadError, isA<StateError>());
    });

    test('FlutterWebPlatform.close awaits browser teardown when called in the microtask between _launchBrowser and load', () async {
      // Probe microtask offsets 0..5 after BrowserManager._ constructs so we
      // hit the exact microtask after _launchBrowser clears _inFlightLaunch
      // and before load() resumes to assign _browserManager.
      for (var microtaskDelay = 0; microtaskDelay <= 5; microtaskDelay++) {
        final fs = MemoryFileSystem.test();
        final localArtifacts = Artifacts.test(fileSystem: fs);
        final Directory projectDir = fs.systemTempDirectory.createTempSync('project.');
        final closeCompleter = Completer<void>();
        late FlutterWebPlatform webPlatform;
        var platformClosed = false;
        Future<void>? closeFuture;
        var onExitAccessCount = 0;

        void scheduleCloseAfter(int remaining) {
          if (remaining <= 0) {
            closeFuture = webPlatform.close().then((_) => platformClosed = true);
            return;
          }
          scheduleMicrotask(() => scheduleCloseAfter(remaining - 1));
        }

        final browser = _CloseTrackingBrowser(
          closeCompleter: closeCompleter,
          onExitAccessed: () {
            onExitAccessCount++;
            // BrowserManager.start reads onExit once; BrowserManager._ reads
            // it right before completer.complete(manager).
            if (onExitAccessCount == 2) {
              scheduleCloseAfter(microtaskDelay);
            }
          },
        );

        io.WebSocket? clientSocket;
        final launcher = _WebSocketConnectingBrowserLauncher(
          browser,
          onLaunchUrl: (String launchUrl) async {
            final String managerUrl = Uri.parse(launchUrl).queryParameters['managerUrl']!;
            clientSocket = await io.WebSocket.connect(managerUrl);
          },
        );

        webPlatform = await FlutterWebPlatform.start(
          projectDir.path,
          buildDirectory: projectDir.childDirectory('build'),
          buildInfo: const BuildInfo(
            BuildMode.debug,
            '',
            packageConfigPath: '.dart_tool/package_config.json',
            treeShakeIcons: false,
          ),
          browserLauncher: launcher,
          context: TestFlutterWebPlatformContext(
            toolContext: FakeToolContext(
              artifacts: localArtifacts,
              fs: fs,
              logger: BufferLogger.test(),
              processManager: FakeProcessManager.empty(),
            ),
          ),
          runtime: Runtime.firefox,
          crossOriginIsolation: false,
          flutterProject: FlutterProject.fromDirectoryTest(projectDir),
          flutterTesterBinPath: localArtifacts.getArtifactPath(Artifact.flutterTester),
          useWasm: false,
          webMemoryFS: WebMemoryFS(),
          webRenderer: WebRendererMode.canvaskit,
          testPackageUri: Uri.parse('test'),
        );

        Object? loadError;
        final Future<void> loadFuture = webPlatform
            .load(
              'test/microtask_gap_test.dart',
              SuitePlatform(Runtime.firefox),
              SuiteConfiguration.empty,
              Object(),
            )
            .then<void>((_) {}, onError: (Object e) => loadError = e);

        // Wait until the loopback WebSocket connects and schedules close().
        for (var i = 0; i < 50 && closeFuture == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(closeFuture, isNotNull, reason: 'microtaskDelay=$microtaskDelay');
        // Close the client WebSocket so IOServer.close() can finish without
        // waiting on the open socket; platformClosed must still stay false
        // until browser.close() (closeCompleter) completes.
        await clientSocket?.close();
        await pumpEventQueue();

        expect(browser.closed, isTrue, reason: 'microtaskDelay=$microtaskDelay');
        expect(platformClosed, isFalse, reason: 'microtaskDelay=$microtaskDelay');

        closeCompleter.complete();
        await closeFuture;
        await loadFuture;

        expect(platformClosed, isTrue, reason: 'microtaskDelay=$microtaskDelay');
        expect(loadError, isNotNull, reason: 'microtaskDelay=$microtaskDelay');
      }
    });

    test(
      'BrowserManager.start awaits browser.close() on premature onExit and WebSocket future error',
      () async {
        // 1. Premature onExit awaits browser.close() before rejecting with ToolExit.
        final exitCloseGate = Completer<void>();
        final exitBrowser = _CloseTrackingBrowser(closeCompleter: exitCloseGate);
        final neverSocket = Completer<WebSocketChannel>();
        Object? exitError;
        final Future<void> startExitFuture = BrowserManager.start(
          _FixedBrowserLauncher(exitBrowser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          neverSocket.future,
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((_) {}, onError: (Object e) => exitError = e);

        await pumpEventQueue();
        exitBrowser.completeExit(1);
        await pumpEventQueue();
        expect(exitBrowser.closed, isTrue);
        expect(exitError, isNull);

        exitCloseGate.complete();
        await startExitFuture;
        expect(exitError, isA<ToolExit>());

        // 2. WebSocket future error awaits browser.close() before rejecting.
        final wsCloseGate = Completer<void>();
        final wsBrowser = _CloseTrackingBrowser(closeCompleter: wsCloseGate);
        final wsCompleter = Completer<WebSocketChannel>();
        Object? wsError;
        final Future<void> startWsFuture = BrowserManager.start(
          _FixedBrowserLauncher(wsBrowser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          wsCompleter.future,
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((_) {}, onError: (Object e) => wsError = e);

        await pumpEventQueue();
        wsCompleter.completeError(StateError('ws failed'));
        await pumpEventQueue();
        expect(wsBrowser.closed, isTrue);
        expect(wsError, isNull);

        wsCloseGate.complete();
        await startWsFuture;
        expect(wsError, isA<StateError>());
      },
    );

    test('FlutterWebPlatform._launchBrowser disables headless and connect timeout when pauseAfterLoad is true', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser();
        final launcher = _FixedBrowserLauncher(browser);
        late FlutterWebPlatform webPlatform;
        startNonBlinkPlatform(
          fs: MemoryFileSystem.test(),
          runtime: Runtime.chrome,
          launcher: launcher,
          crossOriginIsolation: false,
          webRenderer: WebRendererMode.canvaskit,
          pauseAfterLoad: true,
        ).then((record) => webPlatform = record.webPlatform);
        time.flushMicrotasks();

        Object? loadError;
        unawaited(
          webPlatform
              .load(
                'test/widgets/basic_test.dart',
                SuitePlatform(Runtime.chrome),
                SuiteConfiguration.empty,
                Object(),
              )
              .then<void>((_) {}, onError: (Object error) => loadError = error),
        );
        time.flushMicrotasks();

        expect(launcher.lastHeadless, isFalse);
        time.elapse(const Duration(minutes: 5));
        expect(browser.closed, isFalse);
        expect(loadError, isNull);

        unawaited(webPlatform.close());
        time.flushMicrotasks();
        expect(browser.closed, isTrue);
      });
    });

    test('BrowserManager.start closes browser, dumps recentLogs, and throws ToolExit when WebSocket connection times out', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser(
          recentLogs: const <String>[
            '[FIREFOX STDERR]: WebGL init failed',
            '[FIREFOX STDOUT]: bootstrap stalled',
          ],
        );
        final neverSocket = Completer<WebSocketChannel>();
        final localLogger = BufferLogger.test();
        Object? caughtError;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          neverSocket.future,
          connectTimeout: const Duration(seconds: 10),
          logger: localLogger,
          systemClock: const SystemClock(),
        ).then<void>((_) {}, onError: (Object error) => caughtError = error);

        time.elapse(const Duration(seconds: 11));

        expect(browser.closed, isTrue);
        expect(caughtError, isA<ToolExit>());
        expect(
          (caughtError! as ToolExit).message,
          contains('Timed out waiting for Firefox to connect to the test host'),
        );
        expect(localLogger.errorText, contains('Last 2 lines of Firefox output:'));
        expect(localLogger.errorText, contains('[FIREFOX STDERR]: WebGL init failed'));
        expect(localLogger.errorText, contains('[FIREFOX STDOUT]: bootstrap stalled'));
      });
    });

    test('BrowserManager.start closes late WebSocket arriving during timeout teardown and still throws ToolExit', () {
      FakeAsync().run((FakeAsync time) {
        final closeCompleter = Completer<void>();
        final browser = _CloseTrackingBrowser(closeCompleter: closeCompleter);
        final socketCompleter = Completer<WebSocketChannel>();
        final channel = FakeWebSocketChannel(StreamChannelController<Object?>());
        Object? caughtError;
        BrowserManager? manager;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          socketCompleter.future,
          connectTimeout: const Duration(seconds: 10),
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((BrowserManager m) => manager = m, onError: (Object e) => caughtError = e);

        time.elapse(const Duration(seconds: 11));
        expect(browser.closed, isTrue);
        expect(caughtError, isNull);

        socketCompleter.complete(channel);
        time.flushMicrotasks();
        expect(channel.sink.closed, isTrue);
        expect(manager, isNull);

        closeCompleter.complete();
        time.flushMicrotasks();
        expect(caughtError, isA<ToolExit>());
      });
    });

    test('BrowserManager.start still throws ToolExit on connect timeout even if browser.close() throws', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser(closeError: StateError('close failed'));
        final neverSocket = Completer<WebSocketChannel>();
        final localLogger = BufferLogger.test();
        Object? caughtError;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          neverSocket.future,
          connectTimeout: const Duration(seconds: 10),
          logger: localLogger,
          systemClock: const SystemClock(),
        ).then<void>((_) {}, onError: (Object error) => caughtError = error);

        time.elapse(const Duration(seconds: 11));

        expect(caughtError, isA<ToolExit>());
        expect(localLogger.traceText, contains('Failed to close Firefox after connect timeout'));
      });
    });

    test('BrowserManager.start disables connectTimeout when debug is true', () {
      FakeAsync().run((FakeAsync time) {
        final browser = _CloseTrackingBrowser();
        final socketCompleter = Completer<WebSocketChannel>();
        final channel = FakeWebSocketChannel(StreamChannelController<Object?>());
        Object? caughtError;
        BrowserManager? manager;

        BrowserManager.start(
          _FixedBrowserLauncher(browser),
          Runtime.firefox,
          Uri.parse('http://localhost/static/index.html'),
          socketCompleter.future,
          debug: true,
          connectTimeout: const Duration(seconds: 10),
          logger: BufferLogger.test(),
          systemClock: const SystemClock(),
        ).then<void>((BrowserManager m) => manager = m, onError: (Object e) => caughtError = e);

        time.elapse(const Duration(minutes: 5));
        expect(browser.closed, isFalse);
        expect(caughtError, isNull);
        expect(manager, isNull);

        socketCompleter.complete(channel);
        time.flushMicrotasks();
        expect(manager, isNotNull);
        unawaited(manager!.close());
      });
    });

    test(
      'BrowserManager.diagnoseHang branches on WebSocket activity when CDP is unavailable',
      () async {
        final browser = _CloseTrackingBrowser();
        final controller = StreamChannelController<Object?>();
        final channel = FakeWebSocketChannel(controller);
        final clock = SystemClock.fixed(DateTime(2026, 12, 8, 12));
        final manager = BrowserManager.test(
          browser,
          Runtime.firefox,
          channel,
          BufferLogger.test(),
          clock,
        );

        final String inactiveReport = await manager.diagnoseHang();
        expect(
          inactiveReport,
          contains('[Browser Process Unresponsive / Crash (CDP Unavailable)]'),
        );

        controller.local.sink.add(
          jsonEncode(<Object>[
            0,
            <String, Object>{'command': 'ping'},
          ]),
        );
        await pumpEventQueue();

        final String activeReport = await manager.diagnoseHang();
        expect(activeReport, contains('WebSocket Traffic: Active'));
        expect(activeReport, contains('[Iframe Execution Stalled (CDP Unavailable)]'));
        expect(activeReport, isNot(contains('[Browser Process Freeze / Crash]')));

        await manager.close();
        await controller.local.sink.close();
      },
    );
  });
}

class _RecordingWebTestBrowserLauncher implements WebTestBrowserLauncher {
  _RecordingWebTestBrowserLauncher({this.onLaunch});

  final Never Function()? onLaunch;
  String? lastUrl;
  bool? lastHeadless;
  List<String>? lastWebBrowserFlags;
  int launchCount = 0;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) {
    launchCount++;
    lastUrl = url;
    lastHeadless = headless;
    lastWebBrowserFlags = List<String>.from(webBrowserFlags);
    if (onLaunch != null) {
      onLaunch!();
    }
    throw const _TestBrowserLaunchException();
  }
}

class _CloseTrackingBrowser implements WebTestBrowser {
  _CloseTrackingBrowser({
    this.closeCompleter,
    this.closeError,
    this.recentLogs = const <String>[],
    this.onExitAccessed,
  });

  final Completer<void>? closeCompleter;
  final Error? closeError;
  final void Function()? onExitAccessed;
  @override
  final List<String> recentLogs;
  final _exitCompleter = Completer<int>();
  bool closed = false;

  void completeExit(int code) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }

  @override
  String get name => 'Firefox';

  @override
  int? get pid => 4242;

  @override
  Future<int> get onExit {
    onExitAccessed?.call();
    return _exitCompleter.future;
  }

  @override
  Uri? get remoteDebuggerUrl => null;

  @override
  Future<void> close() async {
    closed = true;
    if (closeCompleter != null) {
      await closeCompleter!.future;
    }
    if (closeError != null) {
      throw closeError!;
    }
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(0);
    }
  }
}

class _FixedBrowserLauncher implements WebTestBrowserLauncher {
  _FixedBrowserLauncher(this.browser);

  final WebTestBrowser browser;
  bool? lastHeadless;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) async {
    lastHeadless = headless;
    return browser;
  }
}

class _WebSocketConnectingBrowserLauncher implements WebTestBrowserLauncher {
  _WebSocketConnectingBrowserLauncher(this.browser, {required this.onLaunchUrl});

  final WebTestBrowser browser;
  final void Function(String url) onLaunchUrl;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) async {
    scheduleMicrotask(() => onLaunchUrl(url));
    return browser;
  }
}

class _PendingBrowserLauncher implements WebTestBrowserLauncher {
  _PendingBrowserLauncher(this._future);

  final Future<WebTestBrowser> _future;

  @override
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) => _future;
}

class _SignalRecordingProcess extends fpm.FakeProcess {
  _SignalRecordingProcess({
    required this.stdoutController,
    required this.stderrController,
    required this.exitCompleter,
    required this.onKill,
  }) : super(pid: 7777);

  final StreamController<List<int>> stdoutController;
  final StreamController<List<int>> stderrController;
  final Completer<int> exitCompleter;
  final void Function(io.ProcessSignal signal) onKill;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    onKill(signal);
    return true;
  }
}
