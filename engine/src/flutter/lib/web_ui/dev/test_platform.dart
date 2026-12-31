// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:async/async.dart';
import 'package:http_multi_server/http_multi_server.dart';
import 'package:image/image.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_static/shelf_static.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:skia_gold_client/skia_gold_client.dart';
import 'package:stream_channel/stream_channel.dart';

import 'package:test_core/backend.dart' hide Compiler;
import 'package:test_core/src/runner/environment.dart';
import 'package:test_core/src/runner/platform.dart';
import 'package:test_core/src/runner/plugin/platform_helpers.dart';
import 'package:test_core/src/runner/runner_suite.dart';
import 'package:test_core/src/util/io.dart';
import 'package:test_core/src/util/stack_trace_mapper.dart';

import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_test_utils/image_compare.dart';

import 'browser.dart';
import 'environment.dart' as env;
import 'felt_config.dart';
import 'utils.dart';

const Map<String, String> coopCoepHeaders = <String, String>{
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Embedder-Policy': 'require-corp',
};

const Set<String> _loopbackHosts = <String>{'localhost', '127.0.0.1', '::1'};

String _jsString(String value) => jsonEncode(value).replaceAll('<', r'\u003c');

bool _isLoopbackHostHeader(String hostHeader) {
  final Uri? uri = Uri.tryParse('http://$hostHeader');
  return uri != null &&
      uri.userInfo.isEmpty &&
      uri.path.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      _loopbackHosts.contains(uri.host);
}

/// Middleware that only forwards requests addressed to a loopback host and origin.
@visibleForTesting
shelf.Middleware loopbackHostMiddleware() {
  return (shelf.Handler innerHandler) {
    return (shelf.Request request) {
      final String? hostHeader = request.headers[HttpHeaders.hostHeader];
      final bool validHost = hostHeader != null
          ? _isLoopbackHostHeader(hostHeader)
          : _loopbackHosts.contains(request.requestedUri.host);
      if (!validHost) {
        return shelf.Response.forbidden('Invalid Host header.');
      }
      final String? originHeader = request.headers['origin'];
      if (originHeader != null) {
        final Uri? origin = Uri.tryParse(originHeader);
        if (origin == null ||
            (origin.scheme != 'http' && origin.scheme != 'https') ||
            origin.userInfo.isNotEmpty ||
            origin.path.isNotEmpty ||
            origin.hasQuery ||
            origin.hasFragment ||
            !_loopbackHosts.contains(origin.host)) {
          return shelf.Response.forbidden('Invalid Origin header.');
        }
      }
      return innerHandler(request);
    };
  };
}

/// Resolves [segments] to an existing regular file strictly under [root].
@visibleForTesting
File? resolveFileInDirectory(Directory root, Iterable<String> segments) {
  if (segments.isEmpty || segments.any((String s) => s.isEmpty || s.contains('\u0000'))) {
    return null;
  }
  final String filePath = p.joinAll(<String>[root.path, ...segments]);
  if (!FileSystemEntity.isFileSync(filePath)) {
    return null;
  }
  try {
    final String realRoot = root.resolveSymbolicLinksSync();
    final String realFile = File(filePath).resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realFile)) {
      return null;
    }
    return File(realFile);
  } on FileSystemException {
    return null;
  }
}

bool _hasSegmentPrefix(List<String> segments, List<String> prefix) {
  if (segments.length <= prefix.length) {
    return false;
  }
  for (var i = 0; i < prefix.length; i++) {
    if (segments[i] != prefix[i]) {
      return false;
    }
  }
  return true;
}

/// Serves source files (`.dart`, `.c`, `.cc`, `.cpp`, `.h`) strictly under [root].
@visibleForTesting
shelf.Handler createSourceHandler(Directory root) {
  return (shelf.Request request) async {
    final File? file = resolveFileInDirectory(root, request.url.pathSegments);
    if (file != null) {
      final String extension = p.extension(request.url.pathSegments.last);
      if (extension == '.dart' ||
          extension == '.c' ||
          extension == '.cc' ||
          extension == '.cpp' ||
          extension == '.h') {
        return shelf.Response.ok(file.openRead());
      }
    }
    return shelf.Response.notFound('Not found.');
  };
}

shelf.Response _serveFileFromDirectory(
  Directory directory,
  Iterable<String> segments, {
  required String requestPath,
  required bool crossOriginIsolated,
}) {
  final File? file = resolveFileInDirectory(directory, segments);

  if (file == null) {
    return shelf.Response.notFound('File not found: $requestPath');
  }

  final String extension = p.extension(segments.last);
  final String? contentType = BrowserPlatform.contentTypes[extension];

  if (contentType == null) {
    final error = 'Failed to determine Content-Type for "$requestPath".';
    stderr.writeln(error);
    return shelf.Response.internalServerError(body: error);
  }

  final bool isScript = extension == '.js' || extension == '.mjs' || extension == '.html';
  return shelf.Response.ok(
    file.readAsBytesSync(),
    headers: <String, Object>{
      HttpHeaders.contentTypeHeader: contentType,
      if (isScript && crossOriginIsolated) ...coopCoepHeaders,
    },
  );
}

/// Serves files strictly under [directory] using static content-type mappings.
@visibleForTesting
shelf.Handler createDirectoryHandler(Directory directory, {required bool crossOriginIsolated}) {
  return (shelf.Request request) => _serveFileFromDirectory(
    directory,
    request.url.pathSegments,
    requestPath: request.url.path,
    crossOriginIsolated: crossOriginIsolated,
  );
}

/// Serves `/canvaskit/<path>` requests from a custom local CanvasKit build directory.
@visibleForTesting
shelf.Handler createCanvasKitOverrideHandler(String? overridePathToCanvasKit) {
  return (shelf.Request request) {
    final List<String> segments = request.url.pathSegments;

    if (overridePathToCanvasKit == null || segments.length < 2 || segments.first != 'canvaskit') {
      return shelf.Response.notFound('Not a request for CanvasKit.');
    }

    return _serveFileFromDirectory(
      Directory(overridePathToCanvasKit),
      segments.skip(1),
      requestPath: request.url.path,
      crossOriginIsolated: false,
    );
  };
}

String _canvasKitVariant(CanvasKitVariant? variant) {
  return switch (variant) {
    CanvasKitVariant.full => 'full',
    CanvasKitVariant.chromium => 'chromium',
    null => 'auto',
  };
}

String _makeBuildConfigString(String scriptBase, CompileConfiguration config) {
  return config.compiler == Compiler.dart2wasm
      ? '''
      {
        compileTarget: "${config.compiler.name}",
        renderer: "${config.renderer.name}",
        mainWasmPath: ${_jsString('$scriptBase.browser_test.dart.wasm')},
        jsSupportRuntimePath: ${_jsString('$scriptBase.browser_test.dart.mjs')},
      }
'''
      : '''
      {
        compileTarget: "${config.compiler.name}",
        renderer: "${config.renderer.name}",
        mainJsPath: ${_jsString('$scriptBase.browser_test.dart.js')},
      }
''';
}

/// Serves the HTML file that bootstraps a test for [suite].
@visibleForTesting
shelf.Handler createTestBootstrapHandler(TestSuite suite) {
  return (shelf.Request request) {
    final List<String> segments = request.url.pathSegments;
    if (request.url.path.startsWith('/') ||
        segments.isEmpty ||
        segments.contains('') ||
        !segments.last.endsWith('.html')) {
      return shelf.Response.notFound('Not found.');
    }
    final scriptBase = '${p.withoutExtension(segments.last)}.dart';

    final String buildConfigsString = suite.testBundle.compileConfigs
        .map((CompileConfiguration config) => _makeBuildConfigString(scriptBase, config))
        .join(',\n');
    final bootstrapScript =
        '''
<script>
  // Define this before loading flutter.js to test PR flutter/engine#51294
  if (!window._flutter) {
    window._flutter = {};
  }
</script>
<script>
  _flutter.buildConfig = {
    useLocalCanvaskit: true,
    builds: [
      $buildConfigsString
    ]
  };
</script>
<script src="/flutter_js/flutter.js"></script>
<script>
  const _loaderWarnings = [];
  const _origWarn = console.warn;
  console.warn = function(...args) {
    _loaderWarnings.push(args.map(String).join(' '));
    return _origWarn.apply(console, args);
  };
  _flutter.loader.load({
    config: {
      canvasKitVariant: "${_canvasKitVariant(suite.runConfig.variant)}",
      canvasKitBaseUrl: "/canvaskit",
      forceSingleThreadedSkwasm: ${suite.runConfig.forceSingleThreadedSkwasm},
      wasmAllowList: ${jsonEncode(suite.runConfig.wasmAllowList)},
      preferWebParagraph: ${suite.runConfig.enableWebParagraph},
      enableWimp: ${suite.runConfig.enableWimp},
      verboseBuildSelection: true,
    },
  }).catch((error) => {
    console.error(error);
    const errorMessage = (error && error.stack) ? error.stack.toString() : String(error);
    const details = _loaderWarnings.length > 0
      ? errorMessage + '\\nLoader warnings:\\n  ' + _loaderWarnings.join('\\n  ')
      : errorMessage;
    window.parent.postMessage({
      exception: true,
      data: [0, { type: 'loadException', message: details }],
    }, window.location.origin);
  });
</script>
''';

    return shelf.Response.ok(
      '''
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="assetBase" content="/">
          $bootstrapScript
        </head>
        </html>
      ''',
      headers: <String, String>{
        'Content-Type': 'text/html',
        if (suite.runConfig.crossOriginIsolated) ...coopCoepHeaders,
      },
    );
  };
}

/// Handles URLs pointing to Dart sources using absolute URI paths.
///
/// Dart source paths that dart2js puts in source maps for pub packages are
/// relative to the source map file. Example:
///
///     ../../../../../../../../../Users/yegor/AppData/Local/Pub/Cache/hosted/pub.dartlang.org/stack_trace-1.10.0/lib/src/frame.dart
///
/// When the browser requests the file from the source map it sends a GET
/// request like this:
///
///     GET /Users/yegor/AppData/Local/Pub/Cache/hosted/pub.dartlang.org/stack_trace-1.10.0/lib/src/frame.dart
///
/// This handler treats the URL as an absolute path, but instead of
/// unconditionally serving it, it first checks with `package_config.json` on
/// whether this is a request for a Dart source that's listed in pubspec
/// dependencies. For example, the `stack_trace` package would be listed in
/// `package_config.json` as:
///
///     file:///C:/Users/yegor/AppData/Local/Pub/Cache/hosted/pub.dartlang.org/stack_trace-1.10.0
///
/// If the requested URL points into one of the packages in the package config,
/// the file is served. Otherwise, HTTP 404 is returned without file contents.
///
/// To handle drive letters (C:\) and *nix file system roots, the URL and
/// package paths are initially stripped of the root and compared to each
/// other as segment prefixes (e.g. `C:\Users\user\AppData` => `Users\user\AppData`).
@visibleForTesting
shelf.Handler createAbsolutePackageUrlHandler(PackageConfig packageConfig) {
  final packagePrefixes = <({List<String> segments, Directory root})>[];
  for (final Package package in packageConfig.packages) {
    final String configPath = p.fromUri(package.root);
    final String rootRelativePath = p.relative(configPath, from: p.rootPrefix(configPath));
    packagePrefixes.add((segments: p.split(rootRelativePath), root: Directory(configPath)));
  }
  return (shelf.Request request) async {
    final List<String> requestedSegments = request.url.pathSegments;
    for (final (:List<String> segments, :Directory root) in packagePrefixes) {
      if (!_hasSegmentPrefix(requestedSegments, segments)) {
        continue;
      }
      final File? fileInPackage = resolveFileInDirectory(
        root,
        requestedSegments.skip(segments.length),
      );
      if (fileInPackage == null) {
        return shelf.Response.notFound('File not found: ${request.url.path}');
      }
      return shelf.Response.ok(fileInPackage.openRead());
    }
    return shelf.Response.notFound('Not a pub.dartlang.org request');
  };
}

/// Serves `/packages/<package>/<path>` requests within each package's `packageUriRoot`.
@visibleForTesting
shelf.Handler createPackageUrlHandler(PackageConfig config) {
  final handlers = <String, shelf.Handler>{};
  return (shelf.Request request) {
    final List<String> segments = request.url.pathSegments;
    final int packagesIndex = segments.indexOf('packages');
    if (packagesIndex == -1 ||
        packagesIndex + 2 >= segments.length ||
        segments.any((String s) => s.isEmpty || s.contains('\u0000'))) {
      return shelf.Response.notFound('Not found.');
    }
    final String packageName = segments[packagesIndex + 1];
    final Package? package = config[packageName];
    if (package == null) {
      return shelf.Response.notFound('Package not found.');
    }
    final String rootPath = p.fromUri(package.packageUriRoot);
    if (!Directory(rootPath).existsSync()) {
      return shelf.Response.notFound('Package directory not found.');
    }
    final shelf.Handler staticHandler = handlers.putIfAbsent(
      packageName,
      () => createStaticHandler(rootPath),
    );
    final String remainingPath = request.requestedUri.path.substring(request.handlerPath.length);
    final String prefix = remainingPath.split('/').take(packagesIndex + 2).join('/');
    return staticHandler(request.change(path: prefix));
  };
}

/// Custom test platform that serves web engine unit tests.
class BrowserPlatform extends PlatformPlugin {
  BrowserPlatform._(
    this.suite, {
    required this.browserEnvironment,
    required this.server,
    required this.isDebug,
    required this.isVerbose,
    required this.doUpdateScreenshotGoldens,
    required this.packageConfig,
    required this.skiaClient,
    required this.overridePathToCanvasKit,
    required this.isOffline,
    required this.refreshGoldens,
    required this.screenshotRecords,
  }) {
    // The cascade of request handlers.
    final shelf.Cascade cascade = shelf.Cascade()
        // The web socket that carries the test channels for running tests and
        // reporting restuls. See [_browserManagerFor] and [BrowserManager.start]
        // for details on how the channels are established.
        .add(_webSocketHandler.handler)
        // Serves /packages/* requests; fetches files and sources from
        // pubspec dependencies.
        //
        // Includes:
        //  * Requests for Dart sources from source maps
        //  * Assets that are part of the engine sources, such as Ahem.ttf
        .add(_packageUrlHandler)
        .add(_canvasKitOverrideHandler)
        // Serves files from the bundle's output build directory
        .add(createSimpleDirectoryHandler(getBundleBuildDirectory(suite.testBundle)))
        // Serves files from the out/web_tests/artifacts directory at the root (/) URL path.
        .add(createSimpleDirectoryHandler(env.environment.webTestsArtifactsDir))
        // Serves files from the test set directory
        .add(createSimpleDirectoryHandler(getTestSetDirectory(suite.testBundle.testSet)))
        .add(_testImageListingHandler)
        // Serves the initial HTML for the test.
        .add(_testBootstrapHandler)
        // Serves source files from the engine src root for devtools debugging.
        .add(createSourceHandler(env.environment.engineSrcDir))
        // Serves files from the root of web_ui. Some tests download assets that are embedded
        // directly in the test folder, such as test/html/image/sample_image1.png etc
        .add(createStaticHandler(env.environment.webUiRootDir.path))
        // Serves absolute package URLs (i.e. not /packages/* but /Users/user/*/hosted/pub.dartlang.org/*).
        // This handler goes last, after all more specific handlers failed to handle the request.
        .add(createAbsolutePackageUrlHandler(packageConfig))
        .add(_screenshotHandler)
        // Generates and serves a test payload of given length, split into chunks
        // of given size. Responds to requests to /long_test_payload.
        .add(_testPayloadGenerator)
        // If none of the handlers above handled the request, return 404.
        .add(_fileNotFoundCatcher);

    server.mount(
      const shelf.Pipeline().addMiddleware(loopbackHostMiddleware()).addHandler(cascade.handler),
    );
  }

  /// Starts the server.
  ///
  /// [browserEnvironment] provides the browser environment to run the test.
  ///
  /// If [doUpdateScreenshotGoldens] is true updates screenshot golden files
  /// instead of failing the test on screenshot mismatches.
  static Future<BrowserPlatform> start(
    TestSuite suite, {
    required BrowserEnvironment browserEnvironment,
    required bool doUpdateScreenshotGoldens,
    required SkiaGoldClient? skiaClient,
    required String? overridePathToCanvasKit,
    required bool isVerbose,
    bool isOffline = false,
    bool refreshGoldens = false,
    Directory? screenshotRecords,
  }) async {
    final server = shelf_io.IOServer(await HttpMultiServer.loopback(0));
    return BrowserPlatform._(
      suite,
      browserEnvironment: browserEnvironment,
      server: server,
      isDebug: Configuration.current.pauseAfterLoad,
      isVerbose: isVerbose,
      doUpdateScreenshotGoldens: doUpdateScreenshotGoldens,
      packageConfig: await loadPackageConfigUri((await Isolate.packageConfig)!),
      skiaClient: skiaClient,
      overridePathToCanvasKit: overridePathToCanvasKit,
      isOffline: isOffline,
      refreshGoldens: refreshGoldens,
      screenshotRecords: screenshotRecords,
    );
  }

  final TestSuite suite;

  /// Provides the environment for the browser running tests.
  final BrowserEnvironment browserEnvironment;

  /// The underlying server.
  final shelf.Server server;

  /// If true, runs the browser with a visible windows (i.e. not headless) and
  /// pauses before running the tests to give the developer a chance to set
  /// breakpoints in the code.
  final bool isDebug;

  final bool isVerbose;

  /// Whether to update screenshot golden files.
  final bool doUpdateScreenshotGoldens;

  final PackageConfig packageConfig;

  /// A client for communicating with the Skia Gold backend to fetch, compare
  /// and update images.
  final SkiaGoldClient? skiaClient;

  final String? overridePathToCanvasKit;

  /// Whether to run tests offline using cached baselines without querying Skia Gold.
  final bool isOffline;

  /// Whether to force re-downloading baseline images from Skia Gold even if cached.
  final bool refreshGoldens;

  /// Where to write each screenshot with the parameters of its comparison
  /// instead of comparing it, for a later step to send to Skia Gold.
  final Directory? screenshotRecords;

  /// The URL for this server.
  Uri get url => server.url.resolve('/');

  /// A [OneOffHandler] for servicing WebSocket connections for
  /// [BrowserManager]s.
  ///
  /// This is one-off because each [BrowserManager] can only connect to a single
  /// WebSocket.
  final OneOffHandler _webSocketHandler = OneOffHandler();

  /// Whether [close] has been called.
  bool get _closed => _closeMemo.hasRun;

  late final shelf.Handler _packageUrlHandler = createPackageUrlHandler(packageConfig);

  /// If a path to a custom local build of CanvasKit was specified, serve from
  /// there instead of serving the default CanvasKit in the build/ directory.
  late final shelf.Handler _canvasKitOverrideHandler = createCanvasKitOverrideHandler(
    overridePathToCanvasKit,
  );

  /// Serves the HTML file that bootstraps the test.
  late final shelf.Handler _testBootstrapHandler = createTestBootstrapHandler(suite);

  /// Lists available test images under `out/web_tests/test_images`.
  Future<shelf.Response> _testImageListingHandler(shelf.Request request) async {
    const supportedImageTypes = <String, String>{
      '.png': 'image/png',
      '.jpg': 'image/jpeg',
      '.jpeg': 'image/jpeg',
      '.gif': 'image/gif',
      '.webp': 'image/webp',
      '.bmp': 'image/bmp',
    };

    if (request.url.path != 'test_images/') {
      return shelf.Response.notFound('Not found.');
    }

    final testImageDirectory = Directory(
      p.join(env.environment.webTestsArtifactsDir.path, 'test_images'),
    );

    final List<String> testImageFiles = testImageDirectory
        .listSync(recursive: true)
        .whereType<File>()
        .map<String>((File file) => p.relative(file.path, from: testImageDirectory.path))
        .where((String path) => supportedImageTypes.containsKey(p.extension(path)))
        .toList();

    return shelf.Response.ok(
      json.encode(testImageFiles),
      headers: <String, Object>{HttpHeaders.contentTypeHeader: 'application/json'},
    );
  }

  Future<shelf.Response> _fileNotFoundCatcher(shelf.Request request) async {
    if (isVerbose) {
      print('HTTP 404: ${request.url}');
    }
    return shelf.Response.notFound('File not found');
  }

  Future<shelf.Response> _testPayloadGenerator(shelf.Request request) async {
    if (!request.requestedUri.path.endsWith('/long_test_payload')) {
      return shelf.Response.notFound('This request is not handled by the test payload generator');
    }

    final int payloadLength = int.parse(request.requestedUri.queryParameters['length']!);
    final int chunkLength = int.parse(request.requestedUri.queryParameters['chunk']!);

    final controller = StreamController<List<int>>();

    Future<void> fillPayload() async {
      var remainingByteCount = payloadLength;
      var byteCounter = 0;
      while (remainingByteCount > 0) {
        final int currentChunkLength = min(chunkLength, remainingByteCount);
        final chunk = List<int>.generate(currentChunkLength, (int i) => (byteCounter + i) & 0xFF);
        byteCounter = (byteCounter + currentChunkLength) & 0xFF;
        remainingByteCount -= currentChunkLength;
        controller.add(chunk);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await controller.close();
    }

    // Kick off payload filling function but don't block on it. The stream should
    // be returned immediately, and the client should receive data in chunks.
    unawaited(fillPayload());
    return shelf.Response.ok(
      controller.stream,
      headers: <String, String>{
        'Content-Type': 'application/octet-stream',
        'Content-Length': '$payloadLength',
      },
    );
  }

  Future<shelf.Response> _screenshotHandler(shelf.Request request) async {
    if (!request.requestedUri.path.endsWith('/screenshot')) {
      return shelf.Response.notFound('This request is not handled by the screenshot handler');
    }

    final String payload = await request.readAsString();
    final requestData = json.decode(payload) as Map<String, dynamic>;
    final filename = requestData['filename'] as String;

    if (!(await browserManager).supportsScreenshots) {
      if (isVerbose) {
        print(
          'Skipping screenshot check for $filename. Current browser/OS '
          'combination does not support screenshots.',
        );
      }
      return shelf.Response.ok(json.encode('OK'));
    }

    final region = requestData['region'] as Map<String, dynamic>;
    final isCanvaskitTest = requestData['isCanvaskitTest'] as bool;
    final pixelComparisonName = requestData['pixelComparison'] as String?;
    final PixelComparison pixelComparison = pixelComparisonName == 'precise'
        ? PixelComparison.precise
        : PixelComparison.fuzzy;
    final double? maxDiffRate = (requestData['maxDiffRate'] as num?)?.toDouble();
    final pixelColorDeltaPerChannel = requestData['pixelColorDeltaPerChannel'] as int?;

    final String result = await _diffScreenshot(
      filename,
      region,
      isCanvaskitTest,
      pixelComparison: pixelComparison,
      maxDiffRate: maxDiffRate,
      pixelColorDeltaPerChannel: pixelColorDeltaPerChannel,
    );
    return shelf.Response.ok(json.encode(result));
  }

  Future<String> _diffScreenshot(
    String filename,
    Map<String, dynamic> region,
    bool isCanvaskitTest, {
    PixelComparison pixelComparison = PixelComparison.fuzzy,
    double? maxDiffRate,
    int? pixelColorDeltaPerChannel,
  }) async {
    final regionAsRectangle = Rectangle<num>(
      region['x'] as num,
      region['y'] as num,
      region['width'] as num,
      region['height'] as num,
    );

    // Take screenshot.
    final Image screenshot = await (await browserManager).captureScreenshot(regionAsRectangle);

    return compareImage(
      screenshot,
      doUpdateScreenshotGoldens,
      filename,
      getSkiaGoldDirectoryForSuite(suite),
      skiaClient,
      isCanvaskitTest: isCanvaskitTest,
      verbose: isVerbose,
      pixelComparison: pixelComparison,
      maxDiffRate: maxDiffRate,
      pixelColorDeltaPerChannel: pixelColorDeltaPerChannel,
      isOffline: isOffline,
      refreshGoldens: refreshGoldens,
      cacheDirectory: env.environment.webUiGoldensCacheDirectory,
      recordDirectory: screenshotRecords,
    );
  }

  static const Map<String, String> contentTypes = <String, String>{
    '.js': 'text/javascript',
    '.mjs': 'text/javascript',
    '.wasm': 'application/wasm',
    '.html': 'text/html',
    '.htm': 'text/html',
    '.css': 'text/css',
    '.ico': 'image/icon-x',
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.bmp': 'image/bmp',
    '.avif': 'image/avif',
    '.svg': 'image/svg+xml',
    '.json': 'application/json',
    '.map': 'application/json',
    '.ttf': 'font/ttf',
    '.otf': 'font/otf',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
  };

  /// Creates a simple file handler that serves files whose URLs and paths are
  /// statically known.
  ///
  /// This is used for trivial use-cases, such as `favicon.ico`, host pages, etc.
  shelf.Handler createSimpleDirectoryHandler(Directory directory) {
    return createDirectoryHandler(
      directory,
      crossOriginIsolated: suite.runConfig.crossOriginIsolated,
    );
  }

  void _checkNotClosed() {
    if (_closed) {
      throw StateError('Cannot load test suite. Test platform is closed.');
    }
  }

  /// Loads the test suite at [path] on the platform [platform].
  ///
  /// This will start a browser to load the suite if one isn't already running.
  /// Throws an [ArgumentError] if `platform.platform` isn't a browser.
  @override
  Future<RunnerSuite> load(
    String path,
    SuitePlatform platform,
    SuiteConfiguration suiteConfig,
    Object message,
  ) async {
    _checkNotClosed();
    if (suiteConfig.precompiledPath == null) {
      throw Exception('This test platform only supports precompiled JS.');
    }
    final Runtime browser = platform.runtime;
    assert(suiteConfig.runtimes.contains(browser.identifier));

    if (!browser.isBrowser) {
      throw ArgumentError('$browser is not a browser.');
    }
    _checkNotClosed();

    final Uri suiteUrl = url.resolveUri(p.toUri('${p.withoutExtension(path)}.html'));
    _checkNotClosed();

    final BrowserManager? browserManager = await _startBrowserManager();
    if (browserManager == null) {
      throw StateError('Failed to initialize browser manager for ${browserEnvironment.name}');
    }
    _checkNotClosed();

    final RunnerSuite runnerSuite = await browserManager.load(path, suiteUrl, suiteConfig, message);
    _checkNotClosed();
    return runnerSuite;
  }

  Future<BrowserManager?>? _browserManager;
  Future<BrowserManager> get browserManager async => (await _browserManager!)!;

  /// Starts a browser manager for the browser provided by [browserEnvironment];
  ///
  /// If no browser manager is running yet, starts one.
  Future<BrowserManager?> _startBrowserManager() {
    if (_browserManager != null) {
      return _browserManager!;
    }

    final completer = Completer<WebSocketChannel>.sync();
    final String path = _webSocketHandler.create(
      webSocketHandler((WebSocketChannel webSocket, _) {
        completer.complete(webSocket);
      }),
    );
    final Uri webSocketUrl = url.replace(scheme: 'ws').resolve(path);
    final Uri hostUrl = url
        .resolve('host/index.html')
        .replace(
          queryParameters: <String, dynamic>{
            'managerUrl': webSocketUrl.toString(),
            'debug': isDebug.toString(),
          },
        );

    final bool hasSourceMaps = suite.testBundle.compileConfigs.any(
      (CompileConfiguration config) => config.compiler == Compiler.dart2js,
    );
    final Future<BrowserManager?> future = BrowserManager.start(
      browserEnvironment: browserEnvironment,
      url: hostUrl,
      future: completer.future,
      packageConfig: packageConfig,
      debug: isDebug,
      sourceMapDirectory: hasSourceMaps ? getBundleBuildDirectory(suite.testBundle) : null,
    );

    // Store null values for browsers that error out so we know not to load them
    // again.
    _browserManager = future.catchError((dynamic _) => null);

    return future;
  }

  /// Close all the browsers that the server currently has open.
  ///
  /// Note that this doesn't close the server itself. Browser tests can still be
  /// loaded, they'll just spawn new browsers.
  @override
  Future<void> closeEphemeral() async {
    if (_browserManager != null) {
      final BrowserManager? result = await _browserManager;
      await result?.close();
    }
  }

  /// Closes the server and releases all its resources.
  ///
  /// Returns a [Future] that completes once the server is closed and its
  /// resources have been fully released.
  @override
  Future<void> close() {
    return _closeMemo.runOnce(() async {
      final futures = <Future<void>>[];
      futures.add(
        Future<void>.microtask(() async {
          if (_browserManager != null) {
            final BrowserManager? result = await _browserManager;
            await result?.close();
          }
        }),
      );
      futures.add(server.close());

      await Future.wait(futures);
    });
  }

  final AsyncMemoizer<dynamic> _closeMemo = AsyncMemoizer<dynamic>();
}

/// A Shelf handler that provides support for one-time handlers.
///
/// This is useful for handlers that only expect to be hit once before becoming
/// invalid and don't need to have a persistent URL.
class OneOffHandler {
  /// A map from URL paths to handlers.
  final Map<String, shelf.Handler> _handlers = <String, shelf.Handler>{};

  /// The counter of handlers that have been activated.
  int _counter = 0;

  /// The actual [shelf.Handler] that dispatches requests.
  shelf.Handler get handler => _onRequest;

  /// Creates a new one-off handler that forwards to [handler].
  ///
  /// Returns a string that's the URL path for hitting this handler, relative to
  /// the URL for the one-off handler itself.
  ///
  /// [handler] will be unmounted as soon as it receives a request.
  String create(shelf.Handler handler) {
    final path = _counter.toString();
    _handlers[path] = handler;
    _counter++;
    return path;
  }

  /// Dispatches [request] to the appropriate handler.
  FutureOr<shelf.Response> _onRequest(shelf.Request request) {
    final List<String> components = p.url.split(request.url.path);
    if (components.isEmpty) {
      return shelf.Response.notFound(null);
    }

    final String path = components.removeAt(0);
    final shelf.Handler? handler = _handlers.remove(path);
    if (handler == null) {
      return shelf.Response.notFound(null);
    }
    return handler(request.change(path: path));
  }
}

/// Manages the connection to a single running browser.
///
/// This is in charge of telling the browser which test suites to load and
/// converting its responses into [Suite] objects.
class BrowserManager {
  /// Creates a new BrowserManager that communicates with the browser over
  /// [webSocket].
  BrowserManager._(
    this.packageConfig,
    this._browser,
    this._browserEnvironment,
    this._sourceMapDirectory,
    WebSocketChannel webSocket,
  ) {
    // The duration should be short enough that the debugging console is open as
    // soon as the user is done setting breakpoints, but long enough that a test
    // doing a lot of synchronous work doesn't trigger a false positive.
    //
    // Start this canceled because we don't want it to start ticking until we
    // get some response from the iframe.
    _timer = RestartableTimer(const Duration(seconds: 3), () {
      for (final RunnerSuiteController controller in _controllers) {
        controller.setDebugging(true);
      }
    })..cancel();

    // Whenever we get a message, no matter which child channel it's for, we the
    // know browser is still running code which means the user isn't debugging.
    _channel = MultiChannel<dynamic>(
      webSocket.cast<String>().transform(jsonDocument).changeStream((Stream<Object?> stream) {
        return stream.map((Object? message) {
          if (!_closed) {
            _timer.reset();
          }
          for (final RunnerSuiteController controller in _controllers) {
            controller.setDebugging(false);
          }

          return message;
        });
      }),
    );

    _environment = _loadBrowserEnvironment();
    _channel.stream.listen(
      (dynamic message) => _onMessage(message as Map<dynamic, dynamic>),
      onDone: close,
    );
  }

  final PackageConfig packageConfig;

  /// The browser instance that this is connected to via [_channel].
  final Browser _browser;

  /// The browser environment for this test.
  final BrowserEnvironment _browserEnvironment;

  /// The directory containing sourcemaps for test files
  final Directory? _sourceMapDirectory;

  /// The channel used to communicate with the browser.
  ///
  /// This is connected to a page running `static/host.dart`.
  late final MultiChannel<dynamic> _channel;

  /// A pool that ensures that limits the number of initial connections the
  /// manager will wait for at once.
  ///
  /// This isn't the *total* number of connections; any number of iframes may be
  /// loaded in the same browser. However, the browser can only load so many at
  /// once, and we want a timeout in case they fail so we only wait for so many
  /// at once.
  final Pool _pool = Pool(8);

  /// The ID of the next suite to be loaded.
  ///
  /// This is used to ensure that the suites can be referred to consistently
  /// across the client and server.
  int _suiteID = 0;

  /// Whether the channel to the browser has closed.
  bool _closed = false;

  /// The completer for [_BrowserEnvironment.displayPause].
  ///
  /// This will be `null` as long as the browser isn't displaying a pause
  /// screen.
  CancelableCompleter<void>? _pauseCompleter;

  /// The controller for [_BrowserEnvironment.onRestart].
  final StreamController<dynamic> _onRestartController = StreamController<dynamic>.broadcast();

  /// The environment to attach to each suite.
  late final Future<_BrowserEnvironment> _environment;

  /// Controllers for every suite in this browser.
  ///
  /// These are used to mark suites as debugging or not based on the browser's
  /// pings.
  final Set<RunnerSuiteController> _controllers = <RunnerSuiteController>{};

  // A timer that's reset whenever we receive a message from the browser.
  //
  // Because the browser stops running code when the user is actively debugging,
  // this lets us detect whether they're debugging reasonably accurately.
  late final RestartableTimer _timer;

  /// Starts the browser identified by [runtime] and has it connect to [url].
  ///
  /// [url] should serve a page that establishes a WebSocket connection with
  /// this process. That connection, once established, should be emitted via
  /// [future]. If [debug] is true, starts the browser in debug mode, with its
  /// debugger interfaces on and detected.
  ///
  /// The [settings] indicate how to invoke this browser's executable.
  ///
  /// Returns the browser manager, or throws an [Exception] if a
  /// connection fails to be established.
  static Future<BrowserManager?> start({
    required BrowserEnvironment browserEnvironment,
    required Uri url,
    required Future<WebSocketChannel> future,
    required PackageConfig packageConfig,
    Directory? sourceMapDirectory,
    bool debug = false,
  }) async {
    final Browser browser = await _newBrowser(url, browserEnvironment, debug: debug);
    return _startBrowserManager(
      browserEnvironment: browserEnvironment,
      url: url,
      future: future,
      packageConfig: packageConfig,
      browser: browser,
      sourceMapDirectory: sourceMapDirectory,
      debug: debug,
    );
  }

  static Future<BrowserManager?> _startBrowserManager({
    required BrowserEnvironment browserEnvironment,
    required Uri url,
    required Future<WebSocketChannel> future,
    required PackageConfig packageConfig,
    required Browser browser,
    Directory? sourceMapDirectory,
    bool debug = false,
  }) {
    final completer = Completer<BrowserManager>();

    // For the cases where we use a delegator such as `adb` (for Android) or
    // `xcrun` (for IOS), these delegator processes can shut down before the
    // websocket is available. Therefore do not throw an error if process
    // exits with exitCode 0. Note that `browser` will throw and error if the
    // exit code was not 0, which will be processed by the next callback.
    browser.onExit.catchError((Object error, StackTrace stackTrace) {
      if (completer.isCompleted) {
        return;
      }
      completer.completeError(error, stackTrace);
    });

    future
        .then((WebSocketChannel webSocket) {
          if (completer.isCompleted) {
            return;
          }
          completer.complete(
            BrowserManager._(
              packageConfig,
              browser,
              browserEnvironment,
              sourceMapDirectory,
              webSocket,
            ),
          );
        })
        .catchError((Object error, StackTrace stackTrace) {
          browser.close();
          if (completer.isCompleted) {
            return null;
          }
          completer.completeError(error, stackTrace);
        });

    return completer.future;
  }

  /// Starts the browser and requests that it load the test page at [url].
  ///
  /// If [debug] is true, starts the browser in debug mode.
  static Future<Browser> _newBrowser(
    Uri url,
    BrowserEnvironment browserEnvironment, {
    bool debug = false,
  }) {
    return browserEnvironment.launchBrowserInstance(url, debug: debug);
  }

  /// Loads [_BrowserEnvironment].
  Future<_BrowserEnvironment> _loadBrowserEnvironment() async {
    return _BrowserEnvironment(
      this,
      await _browser.vmServiceUrl,
      await _browser.remoteDebuggerUrl,
      _onRestartController.stream,
    );
  }

  /// Tells the browser the load a test suite from the URL [url].
  ///
  /// [url] should be an HTML page with a reference to the JS-compiled test
  /// suite. [path] is the path of the original test suite file, which is used
  /// for reporting. [suiteConfig] is the configuration for the test suite.
  Future<RunnerSuite> load(
    String path,
    Uri url,
    SuiteConfiguration suiteConfig,
    Object message,
  ) async {
    url = url.replace(
      fragment: Uri.encodeFull(
        jsonEncode(<String, dynamic>{
          'metadata': suiteConfig.metadata.serialize(),
          'browser': _browserEnvironment.packageTestRuntime.identifier,
        }),
      ),
    );

    final int suiteID = _suiteID++;
    RunnerSuiteController? controller;
    void closeIframe() {
      if (_closed) {
        return;
      }
      _controllers.remove(controller);
      _channel.sink.add(<String, dynamic>{'command': 'closeSuite', 'id': suiteID});
    }

    // The virtual channel will be closed when the suite is closed, in which
    // case we should unload the iframe.
    final VirtualChannel<dynamic> virtualChannel = _channel.virtualChannel();
    final int suiteChannelID = virtualChannel.id;
    final StreamChannel<dynamic> suiteChannel = virtualChannel.transformStream(
      StreamTransformer<dynamic, dynamic>.fromHandlers(
        handleDone: (EventSink<dynamic> sink) {
          closeIframe();
          sink.close();
        },
      ),
    );

    if (Configuration.current.pauseAfterLoad) {
      print('Browser loaded. Press enter to start tests...');
      stdin.readLineSync();
    }

    return _pool.withResource<RunnerSuite>(() async {
      _channel.sink.add(<String, dynamic>{
        'command': 'loadSuite',
        'url': url.toString(),
        'id': suiteID,
        'channel': suiteChannelID,
      });

      try {
        controller = deserializeSuite(
          path,
          currentPlatform(_browserEnvironment.packageTestRuntime),
          suiteConfig,
          await _environment,
          suiteChannel,
          message,
        );

        if (_sourceMapDirectory == null) {
          // We don't have mapping for wasm yet. But we should send a message
          // to let the host page move forward.
          controller!.channel('test.browser.mapper').sink.add(null);
        } else {
          final sourceMapFileName = '${p.basename(path)}.browser_test.dart.js.map';
          final String pathToTest = p.dirname(path);

          final String mapPath = p.join(_sourceMapDirectory.path, pathToTest, sourceMapFileName);

          final packageMap = <String, Uri>{
            for (final Package p in packageConfig.packages) p.name: p.packageUriRoot,
          };
          final mapper = JSStackTraceMapper(
            await File(mapPath).readAsString(),
            mapUrl: p.toUri(mapPath),
            packageMap: packageMap,
            sdkRoot: p.toUri(sdkDir!),
          );

          controller!.channel('test.browser.mapper').sink.add(mapper.serialize());
        }

        _controllers.add(controller!);

        final futures = <Future<RunnerSuite>>[controller!.suite];
        if (_browser.onUncaughtException != null) {
          futures.add(
            _browser.onUncaughtException!.then<RunnerSuite>(
              (String error) => throw Exception('Exception while loading suite: $error'),
            ),
          );
        }

        final RunnerSuite suite = await Future.any(futures);
        return suite;
      } catch (_) {
        closeIframe();
        rethrow;
      }
    });
  }

  /// An implementation of [Environment.displayPause].
  CancelableOperation<void> _displayPause() {
    CancelableCompleter<void>? pauseCompleter = _pauseCompleter;
    if (pauseCompleter != null) {
      return pauseCompleter.operation;
    }

    pauseCompleter = CancelableCompleter<void>(
      onCancel: () {
        _channel.sink.add(<String, String>{'command': 'resume'});
        _pauseCompleter = null;
      },
    );
    _pauseCompleter = pauseCompleter;

    pauseCompleter.operation.value.whenComplete(() {
      _pauseCompleter = null;
    });

    _channel.sink.add(<String, String>{'command': 'displayPause'});

    return pauseCompleter.operation;
  }

  /// The callback for handling messages received from the host page.
  void _onMessage(Map<dynamic, dynamic> message) {
    switch (message['command'] as String) {
      case 'ping':
        break;

      case 'restart':
        _onRestartController.add(null);

      case 'resume':
        _pauseCompleter?.complete();

      default:
        // Unreachable.
        assert(false);
    }
  }

  bool get supportsScreenshots => _browser.supportsScreenshots;

  Future<Image> captureScreenshot(Rectangle<num> region) => _browser.captureScreenshot(region);

  /// Closes the manager and releases any resources it owns, including closing
  /// the browser.
  Future<void> close() => _closeMemoizer.runOnce(() {
    if (Configuration.current.pauseAfterLoad) {
      print('Test run finished. Press enter to close browser...');
      stdin.readLineSync();
    }
    _closed = true;
    _timer.cancel();
    _pauseCompleter?.complete();
    _pauseCompleter = null;
    _controllers.clear();
    return _browser.close();
  });
  final AsyncMemoizer<dynamic> _closeMemoizer = AsyncMemoizer<dynamic>();
}

/// An implementation of [Environment] for the browser.
///
/// All methods forward directly to [BrowserManager].
class _BrowserEnvironment implements Environment {
  _BrowserEnvironment(this._manager, this.observatoryUrl, this.remoteDebuggerUrl, this.onRestart);

  final BrowserManager _manager;

  @override
  final bool supportsDebugging = true;

  @override
  final Uri? observatoryUrl;

  @override
  final Uri? remoteDebuggerUrl;

  @override
  final Stream<dynamic> onRestart;

  @override
  CancelableOperation<void> displayPause() => _manager._displayPause();
}
