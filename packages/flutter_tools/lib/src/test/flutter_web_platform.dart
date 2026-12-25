// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:http_multi_server/http_multi_server.dart';
import 'package:meta/meta.dart';
import 'package:mime/mime.dart' as mime;
import 'package:package_config/package_config.dart';
import 'package:pool/pool.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test_core/src/platform.dart'; // ignore: implementation_imports
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../artifacts.dart';
import '../base/bot_detector.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/time.dart';
import '../build_info.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../dart/package_map.dart';
import '../project.dart';
import '../web/bootstrap.dart';
import '../web/chrome.dart';
import '../web/compile.dart';
import '../web/memory_fs.dart';
import '../web/module_metadata.dart';
import '../web/web_constants.dart';
import 'test_compiler.dart';
import 'test_config.dart';
import 'test_golden_comparator.dart';
import 'test_time_recorder.dart';

/// Dependencies required by [FlutterWebPlatform].
abstract interface class FlutterWebPlatformContext
    implements BotDetectorProvider, SystemClockProvider, TestCompilerContext, ToolContextProvider {}

/// Cache-Control header applied to test server assets that remain immutable
/// for the lifetime of a single `flutter test` invocation.
///
/// These responses carry no validator (`ETag` or `Last-Modified`), so Chrome
/// serves a cached copy without asking the server until `max-age` elapses.
/// This is only safe because the cache cannot outlive the invocation:
/// [ChromiumLauncher.launch] creates a fresh `--user-data-dir` for every
/// launch, and the tool deletes that directory when it exits. The code that
/// creates the directory carries a matching warning.
const _kStaticAssetCacheControl = 'public, max-age=3600';

const Set<String> _loopbackHosts = <String>{'localhost', '127.0.0.1', '::1'};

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
shelf.Middleware _loopbackHostMiddleware() {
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

File? _resolveFileInDirectory(Directory root, Iterable<String> segments) {
  final FileSystem fileSystem = root.fileSystem;
  if (!root.existsSync() || segments.any((String s) => s.isEmpty || s.contains('\u0000'))) {
    return null;
  }
  final String rootPath = fileSystem.path.normalize(fileSystem.path.absolute(root.path));
  final String filePath = fileSystem.path.normalize(
    fileSystem.path.joinAll(<String>[rootPath, ...segments]),
  );
  if (!fileSystem.path.isWithin(rootPath, filePath) || !fileSystem.isFileSync(filePath)) {
    return null;
  }
  return fileSystem.file(filePath);
}

shelf.Response _cachedFileResponse(
  File file, {
  String? contentType,
  Map<String, String> extraHeaders = const <String, String>{},
}) {
  return shelf.Response.ok(
    file.openRead(),
    headers: <String, Object>{
      HttpHeaders.contentTypeHeader: ?contentType,
      HttpHeaders.cacheControlHeader: _kStaticAssetCacheControl,
      HttpHeaders.contentLengthHeader: file.lengthSync().toString(),
      ...extraHeaders,
    },
  );
}

// Non-Blink browsers (Firefox, Safari) do not support `COEP: credentialless`
// for cross-origin isolation (`SharedArrayBuffer` / multi-threaded Skwasm),
// so they require `COEP: require-corp` on both HTML documents and JS/worker
// module scripts loaded by the test host and iframe.
const _kNonBlinkCrossOriginIsolationHeaders = <String, String>{
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Embedder-Policy': 'require-corp',
};

bool _needsCrossOriginIsolationHeaders(
  String path, {
  required bool crossOriginIsolated,
  required Map<String, String> headers,
}) {
  if (!crossOriginIsolated) {
    return false;
  }
  if (path.endsWith('.html')) {
    return true;
  }
  return headers['Cross-Origin-Embedder-Policy'] == 'require-corp' &&
      (path.endsWith('.js') || path.endsWith('.mjs'));
}

shelf.Response _serveFileFromDirectory(
  Directory directory,
  Iterable<String> segments, {
  required bool crossOriginIsolated,
  Map<String, String> crossOriginIsolationHeaders = kCrossOriginIsolationHeaders,
}) {
  final File? file = _resolveFileInDirectory(directory, segments);
  if (file == null) {
    return shelf.Response.notFound('Not Found');
  }
  final bool needsCrossOriginIsolated = _needsCrossOriginIsolationHeaders(
    file.path,
    crossOriginIsolated: crossOriginIsolated,
    headers: crossOriginIsolationHeaders,
  );
  return _cachedFileResponse(
    file,
    contentType: mime.lookupMimeType(file.path),
    extraHeaders: needsCrossOriginIsolated ? crossOriginIsolationHeaders : const <String, String>{},
  );
}

shelf.Handler createDirectoryHandler(
  Directory directory, {
  required bool crossOriginIsolated,
  Map<String, String> crossOriginIsolationHeaders = kCrossOriginIsolationHeaders,
}) {
  return (shelf.Request request) => _serveFileFromDirectory(
    directory,
    request.url.pathSegments,
    crossOriginIsolated: crossOriginIsolated,
    crossOriginIsolationHeaders: crossOriginIsolationHeaders,
  );
}

/// Unsupported for general Flutter developers.
///
/// This is only used by the Flutter Framework tests.
/// See: https://github.com/flutter/flutter/pull/65984.
class FlutterWebPlatform extends PlatformPlugin {
  FlutterWebPlatform._(
    this._server,
    this._config,
    this._root, {
    required this.updateGoldens,
    required this.buildInfo,
    required this.webMemoryFS,
    required FlutterProject flutterProject,
    required String flutterTesterBinPath,
    required this._buildDirectory,
    required this._testDartJs,
    required this._testHostDartJs,
    required this._browserLauncher,
    required this._runtime,
    required this._headless,
    required this._webBrowserFlags,
    required this.webRenderer,
    required this.useWasm,
    required this.crossOriginIsolation,
    required this._context,
    TestTimeRecorder? testTimeRecorder,
    this._browserManagerFactory,
  }) {
    final shelf.Cascade cascade = shelf.Cascade()
        .add(_webSocketHandler.handler)
        .add(
          createDirectoryHandler(
            _fileSystem.directory(
              _fileSystem.path.join(_context.cache.flutterRoot, 'packages', 'flutter_tools'),
            ),
            crossOriginIsolated: crossOriginIsolation,
            crossOriginIsolationHeaders: _crossOriginIsolationHeaders,
          ),
        )
        .add(_handleStaticArtifact)
        .add(_localCanvasKitHandler)
        .add(_goldenFileHandler)
        .add(_wrapperHandler)
        .add(_handleTestRequest)
        .add(
          createDirectoryHandler(
            _fileSystem.directory(_fileSystem.path.join(_fileSystem.currentDirectory.path, 'test')),
            crossOriginIsolated: crossOriginIsolation,
            crossOriginIsolationHeaders: _crossOriginIsolationHeaders,
          ),
        )
        .add(_packageFilesHandler);
    _server.mount(
      const shelf.Pipeline().addMiddleware(_loopbackHostMiddleware()).addHandler(cascade.handler),
    );
    _testGoldenComparator = TestGoldenComparator(
      compilerFactory: () => TestCompiler(
        buildInfo,
        flutterProject,
        context: _context,
        testTimeRecorder: testTimeRecorder,
      ),
      flutterTesterBinPath: flutterTesterBinPath,
      fs: _context.fs,
      logger: _context.logger,
      processManager: _context.processManager,
      environment: <String, String>{
        'FLUTTER_TEST_BROWSER': _runtime.identifier,
        'FLUTTER_WEB_RENDERER': webRenderer.name,
        // Pass FLUTTER_ROOT so flutter_goldens can locate the cache directory and resolve repo paths.
        'FLUTTER_ROOT': _context.cache.flutterRoot,
      },
    );
  }

  final WebMemoryFS webMemoryFS;
  final BuildInfo buildInfo;
  FileSystem get _fileSystem => _context.fs;
  final Directory _buildDirectory;
  final File _testDartJs;
  final File _testHostDartJs;
  final FlutterWebPlatformContext _context;
  final WebTestBrowserLauncher _browserLauncher;

  /// The launcher used to start the target web browser for test suites.
  @visibleForTesting
  WebTestBrowserLauncher get browserLauncher => _browserLauncher;

  final Runtime _runtime;
  final bool _headless;

  /// Whether the target web browser is launched in headless mode.
  @visibleForTesting
  bool get headless => _headless;
  final List<String> _webBrowserFlags;

  /// Additional command-line flags passed to the target web browser on launch.
  @visibleForTesting
  List<String> get webBrowserFlags => _webBrowserFlags;
  Logger get _logger => _context.logger;
  Artifacts get _artifacts => _context.artifacts;
  final bool updateGoldens;
  final _webSocketHandler = OneOffHandler();
  final _closeMemo = AsyncMemoizer<void>();
  final String _root;
  final WebRendererMode webRenderer;
  final bool useWasm;
  final bool crossOriginIsolation;

  Map<String, String> get _crossOriginIsolationHeaders =>
      _runtime.isBlink ? kCrossOriginIsolationHeaders : _kNonBlinkCrossOriginIsolationHeaders;

  /// Allows only one test suite (typically one test file) to be loaded and run
  /// at any given point in time. Loading more than one file at a time is known
  /// to lead to flaky tests.
  final _suiteLock = Pool(1);

  final Future<BrowserManager> Function(Runtime)? _browserManagerFactory;
  BrowserManager? _browserManager;
  Future<BrowserManager>? _inFlightLaunch;
  Completer<void>? _launchCancelCompleter;
  (ToolExit, StackTrace)? _browserLaunchFailure;

  /// Maximum time [close] waits for an in-flight browser launch to cancel and
  /// clean up before returning.
  ///
  /// Exceeds a full `SIGTERM -> SIGKILL` [kBrowserProcessCloseTimeout] browser
  /// shutdown cycle plus ephemeral helper cleanup so [close] does not cut off
  /// `SIGKILL` escalation or profile deletion when a browser ignores `SIGTERM`.
  @visibleForTesting
  static const kInFlightLaunchCloseTimeout = Duration(seconds: 15);
  var _loggedNonChromeGoldenNote = false;
  late final TestGoldenComparator _testGoldenComparator;

  /// The proxying golden comparator used for web golden file requests.
  @visibleForTesting
  TestGoldenComparator get testGoldenComparator => _testGoldenComparator;

  static Future<shelf.Server> defaultServerFactory() async {
    return shelf_io.IOServer(await HttpMultiServer.loopback(0));
  }

  static Future<FlutterWebPlatform> start(
    String root, {
    required BuildInfo buildInfo,
    required Directory buildDirectory,
    required WebTestBrowserLauncher browserLauncher,
    required FlutterWebPlatformContext context,
    required Runtime runtime,
    bool headless = true,
    List<String> webBrowserFlags = const <String>[],
    required bool crossOriginIsolation,
    required FlutterProject flutterProject,
    required String flutterTesterBinPath,
    required bool useWasm,
    required WebMemoryFS webMemoryFS,
    required WebRendererMode webRenderer,
    bool pauseAfterLoad = false,
    Future<shelf.Server> Function() serverFactory = defaultServerFactory,
    TestTimeRecorder? testTimeRecorder,
    Uri? testPackageUri,
    bool updateGoldens = false,
    @visibleForTesting Future<BrowserManager> Function(Runtime)? browserManagerFactory,
  }) async {
    final shelf.Server server = await serverFactory();
    final FileSystem fs = context.fs;
    if (testPackageUri == null) {
      final PackageConfig packageConfig = await currentPackageConfig(
        toolContext: context.toolContext,
      );
      testPackageUri = packageConfig['test']!.packageUriRoot;
    }
    final String testPackagePath = fs.path.fromUri(testPackageUri);
    final File testDartJs = fs.file(fs.path.join(testPackagePath, 'dart.js'));
    final File testHostDartJs = fs.file(
      fs.path.join(testPackagePath, 'src', 'runner', 'browser', 'static', 'host.dart.js'),
    );
    return FlutterWebPlatform._(
      server,
      Configuration.current.change(pauseAfterLoad: pauseAfterLoad),
      root,
      flutterProject: flutterProject,
      flutterTesterBinPath: flutterTesterBinPath,
      updateGoldens: updateGoldens,
      buildInfo: buildInfo,
      webMemoryFS: webMemoryFS,
      testDartJs: testDartJs,
      testHostDartJs: testHostDartJs,
      buildDirectory: buildDirectory,
      browserLauncher: browserLauncher,
      context: context,
      runtime: runtime,
      headless: headless,
      webBrowserFlags: webBrowserFlags,
      webRenderer: webRenderer,
      useWasm: useWasm,
      crossOriginIsolation: crossOriginIsolation,
      testTimeRecorder: testTimeRecorder,
      browserManagerFactory: browserManagerFactory,
    );
  }

  bool get _closed => _closeMemo.hasRun;

  final Configuration _config;
  final shelf.Server _server;
  Uri get url => _server.url;

  /// The ahem text file.
  File get _ahem => _fileSystem.file(
    _fileSystem.path.join(
      _context.cache.flutterRoot,
      'packages',
      'flutter_tools',
      'static',
      'Ahem.ttf',
    ),
  );

  /// The ddc module loader js binary.
  File get _ddcModuleLoaderJs => _fileSystem.file(
    _fileSystem.path.join(
      _artifacts.getArtifactPath(
        Artifact.engineDartSdkPath,
        platform: TargetPlatform.web_javascript,
      ),
      'lib',
      'dev_compiler',
      'ddc',
      'ddc_module_loader.js',
    ),
  );

  /// The ddc to dart stack trace mapper.
  File get _stackTraceMapper => _fileSystem.file(
    _fileSystem.path.join(
      _artifacts.getArtifactPath(
        Artifact.engineDartSdkPath,
        platform: TargetPlatform.web_javascript,
      ),
      'lib',
      'dev_compiler',
      'web',
      'dart_stack_trace_mapper.js',
    ),
  );

  File get _flutterJs => _fileSystem.file(
    _fileSystem.path.join(
      _artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
      'flutter.js',
    ),
  );

  File get _dartSdk =>
      _fileSystem.file(_artifacts.getHostArtifact(kDDCSdkArtifactMap[webRenderer]!));

  File get _dartSdkSourcemaps =>
      _fileSystem.file(_artifacts.getHostArtifact(kDDCSdkSourcemapsArtifactMap[webRenderer]!));

  String get _canvasKitPath => _fileSystem.path.join(
    _artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path,
    'canvaskit',
  );

  shelf.Response _cachedBodyResponse(Object? body, {required String contentType}) {
    return shelf.Response.ok(
      body,
      headers: <String, Object>{
        HttpHeaders.contentTypeHeader: contentType,
        HttpHeaders.cacheControlHeader: _kStaticAssetCacheControl,
      },
    );
  }

  Future<shelf.Response> _handleTestRequest(shelf.Request request) async {
    if (request.url.path.endsWith('main.dart.browser_test.dart.js')) {
      return _cachedBodyResponse(
        generateDDCLibraryBundleBootstrapScript(
          ddcModuleLoaderUrl: 'ddc_module_loader.js',
          mapperUrl: 'dart_stack_trace_mapper.js',
          generateLoadingIndicator: false,
          isWindows: _context.platform.isWindows,
        ),
        contentType: 'text/javascript',
      );
    }
    if (request.url.path.endsWith('main_module.bootstrap.js')) {
      final String? mergedMetadata = webMemoryFS.mergedMetadata;
      if (mergedMetadata == null) {
        final error =
            'Failed to generate ${request.url.path}. '
            'Missing a merged metadata file needed to construct the scripts to load.';
        _logger.printError(error);
        return shelf.Response.internalServerError(body: error);
      }
      final scripts = <Map<String, String>>[];
      for (final String rawMetadata in LineSplitter.split(mergedMetadata)) {
        final metadata = ModuleMetadata.fromJson(jsonDecode(rawMetadata) as Map<String, Object?>);
        final String srcUri = metadata.moduleUri;
        // Strip the leading '/' from the paths. The requests will have it added
        // when they are created in the browser.
        final String relativeSrcUri = srcUri.startsWith('/') ? srcUri.substring(1) : srcUri;
        scripts.add({'src': relativeSrcUri, 'id': metadata.name});
      }

      String mainModuleSrc = generateDDCLibraryBundleMainModule(
        entrypoint: 'main.dart',
        nativeNullAssertions: true,
        onLoadEndBootstrap: 'on_load_end_bootstrap.js',
        isCi: _context.botDetector.isRunningOnBot,
      );

      mainModuleSrc +=
          '''
var scripts = ${const JsonEncoder.withIndent(" ").convert(scripts)};
window.\$dartLoader.loadConfig.loadScriptFn = function(loader) {
  loader.addScriptsToQueue(scripts, null);
  loader.loadEnqueuedModules();
};
window.\$dartLoader.loader.nextAttempt();
''';
      return _cachedBodyResponse(mainModuleSrc, contentType: 'text/javascript');
    }
    if (request.url.path.endsWith('on_load_end_bootstrap.js')) {
      return _cachedBodyResponse(
        generateDDCLibraryBundleOnLoadEndBootstrap(),
        contentType: 'text/javascript',
      );
    }
    if (request.url.path.endsWith('.dart.lib.js')) {
      final String path = request.url.path;
      return _cachedBodyResponse(webMemoryFS.files[path], contentType: 'text/javascript');
    }
    if (request.url.path.endsWith('.lib.js.map')) {
      return _cachedBodyResponse(
        webMemoryFS.sourcemaps[request.url.path],
        contentType: 'text/plain',
      );
    }
    return shelf.Response.notFound('');
  }

  Future<shelf.Response> _handleStaticArtifact(shelf.Request request) async {
    final String path = request.requestedUri.path;
    final File file;
    String? contentType = 'text/javascript';
    if (path.contains('ddc_module_loader.js')) {
      file = _ddcModuleLoaderJs;
    } else if (path.contains('ahem.ttf')) {
      file = _ahem;
      contentType = null;
    } else if (path.contains('dart_sdk.js.map')) {
      file = _dartSdkSourcemaps;
    } else if (path.contains('dart_sdk.js')) {
      file = _dartSdk;
    } else if (path.contains('dart_stack_trace_mapper.js')) {
      file = _stackTraceMapper;
    } else if (path.contains('static/dart.js')) {
      file = _testDartJs;
    } else if (path.contains('host.dart.js')) {
      file = _testHostDartJs;
    } else if (path.contains('flutter.js')) {
      file = _flutterJs;
    } else if (path.contains('main.dart.mjs')) {
      file = _buildDirectory.childFile('main.dart.mjs');
    } else if (path.contains('main.dart.wasm')) {
      file = _buildDirectory.childFile('main.dart.wasm');
      contentType = 'application/wasm';
    } else {
      return shelf.Response.notFound('Not Found');
    }
    if (!file.existsSync()) {
      return shelf.Response.notFound('Not Found');
    }
    final bool needsCrossOriginIsolated = _needsCrossOriginIsolationHeaders(
      path,
      crossOriginIsolated: crossOriginIsolation,
      headers: _crossOriginIsolationHeaders,
    );
    return _cachedFileResponse(
      file,
      contentType: contentType,
      extraHeaders: needsCrossOriginIsolated
          ? _crossOriginIsolationHeaders
          : const <String, String>{},
    );
  }

  FutureOr<shelf.Response> _packageFilesHandler(shelf.Request request) async {
    final List<String> segments = request.url.pathSegments;
    if (segments.length < 3 || segments.first != 'packages') {
      return shelf.Response.notFound('Not Found');
    }
    final Package? package = buildInfo.packageConfig[segments[1]];
    if (package == null) {
      return shelf.Response.notFound('Not Found');
    }
    return _serveFileFromDirectory(
      _fileSystem.directory(_fileSystem.path.fromUri(package.packageUriRoot)),
      segments.skip(2),
      crossOriginIsolated: crossOriginIsolation,
      crossOriginIsolationHeaders: _crossOriginIsolationHeaders,
    );
  }

  Uri? _validatedGoldenTestUri(Uri testUri, Uri goldenKey) {
    if (testUri.scheme != 'file') {
      return null;
    }
    final String testPath;
    try {
      testPath = _fileSystem.path.fromUri(testUri);
    } on UnsupportedError {
      return null;
    } on ArgumentError {
      return null;
    }
    if (testPath.contains('\u0000') || !_fileSystem.isFileSync(testPath)) {
      return null;
    }
    final String realRoot;
    final String realTestPath;
    try {
      realRoot = _fileSystem.directory(_root).resolveSymbolicLinksSync();
      realTestPath = _fileSystem.file(testPath).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
    if (!_fileSystem.path.isWithin(realRoot, realTestPath)) {
      return null;
    }
    final File realTestFile = _fileSystem.file(realTestPath);
    if (goldenKey.hasScheme) {
      // Reject `file:` URIs and single-letter schemes (Windows drive letters
      // like `C:/...`), which are local paths rather than custom comparator
      // schemes.
      if (goldenKey.scheme == 'file' ||
          goldenKey.scheme.length == 1 ||
          goldenKey.pathSegments.any((String s) => s.contains('\u0000'))) {
        return null;
      }
      final File? testConfigFile = findTestConfigFile(realTestFile, _logger);
      if (testConfigFile == null) {
        return null;
      }
      final String realConfigPath;
      try {
        realConfigPath = testConfigFile.resolveSymbolicLinksSync();
      } on FileSystemException {
        return null;
      }
      return _fileSystem.path.isWithin(realRoot, realConfigPath) ? realTestFile.uri : null;
    }
    if (goldenKey.hasAuthority ||
        goldenKey.path.isEmpty ||
        goldenKey.path.startsWith('/') ||
        goldenKey.pathSegments.any(
          (String s) => s.isEmpty || s.contains('\u0000') || s.contains('/') || s.contains(r'\'),
        )) {
      return null;
    }
    // Resolve symlinks on each existing prefix step-by-step because the target
    // golden file (or new subdirectories) may not exist yet under
    // `--update-goldens`, while an existing parent symlink could still point
    // outside `realRoot`.
    String resolvedGoldenPath = _fileSystem.path.dirname(realTestPath);
    for (final String segment in goldenKey.pathSegments) {
      resolvedGoldenPath = _fileSystem.path.normalize(
        _fileSystem.path.join(resolvedGoldenPath, segment),
      );
      if (_fileSystem.typeSync(resolvedGoldenPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        try {
          resolvedGoldenPath = _fileSystem.file(resolvedGoldenPath).resolveSymbolicLinksSync();
        } on FileSystemException {
          return null;
        }
      }
    }
    return _fileSystem.path.isWithin(realRoot, resolvedGoldenPath) ? realTestFile.uri : null;
  }

  Future<shelf.Response> _goldenFileHandler(shelf.Request request) async {
    if (request.method != 'POST' || request.url.pathSegments.lastOrNull != 'flutter_goldens') {
      return shelf.Response.notFound('Not Found');
    }
    final body = json.decode(await request.readAsString()) as Map<String, Object?>;
    final Uri goldenKey = Uri.parse(body['key']! as String);
    final Uri testUri = Uri.parse(body['testUri']! as String);
    final Uri? resolvedTestUri = _validatedGoldenTestUri(testUri, goldenKey);
    if (resolvedTestUri == null) {
      return shelf.Response.forbidden('Golden target must be within the project root.');
    }
    Uint8List bytes;

    if (body.containsKey('bytes')) {
      bytes = base64.decode(body['bytes']! as String);
    } else {
      return shelf.Response.ok('Request must contain bytes in the body.');
    }
    // Skia Gold currently maintains baselines for Chrome only.
    if (_runtime != Runtime.chrome &&
        !_loggedNonChromeGoldenNote &&
        _config.reporter != 'json' &&
        _config.reporter != 'silent') {
      _loggedNonChromeGoldenNote = true;
      _logger.printStatus(
        'Note: Skia Gold does not currently maintain baselines for ${_runtime.name}; '
        'matchesGoldenFile() calls without baselines will log "No expectations" and '
        'pass without pixel comparison.',
      );
    }
    if (updateGoldens) {
      return switch (await _testGoldenComparator.update(resolvedTestUri, bytes, goldenKey)) {
        TestGoldenUpdateDone() => shelf.Response.ok('true'),
        TestGoldenUpdateError(error: final String error) => shelf.Response.ok(error),
      };
    } else {
      return switch (await _testGoldenComparator.compare(resolvedTestUri, bytes, goldenKey)) {
        TestGoldenComparisonDone(matched: final bool matched) => shelf.Response.ok('$matched'),
        TestGoldenComparisonError(error: final String error) => shelf.Response.ok(error),
      };
    }
  }

  /// Serves a local build of CanvasKit, replacing the CDN build, which can
  /// cause test flakiness due to reliance on network.
  shelf.Response _localCanvasKitHandler(shelf.Request request) {
    final List<String> pathSegments = request.url.pathSegments;
    final File? canvasKitFile = pathSegments.firstOrNull == 'canvaskit'
        ? _resolveFileInDirectory(_fileSystem.directory(_canvasKitPath), pathSegments.skip(1))
        : null;
    if (canvasKitFile == null) {
      return shelf.Response.notFound('Not a CanvasKit file request');
    }

    final String extension = _fileSystem.path.extension(canvasKitFile.path);
    String contentType;
    switch (extension) {
      case '.js':
        contentType = 'text/javascript';
      case '.wasm':
        contentType = 'application/wasm';
      default:
        final error = 'Failed to determine Content-Type for "${request.url.path}".';
        _logger.printError(error);
        return shelf.Response.internalServerError(body: error);
    }

    final bool needsCrossOriginIsolated = _needsCrossOriginIsolationHeaders(
      canvasKitFile.path,
      crossOriginIsolated: crossOriginIsolation,
      headers: _crossOriginIsolationHeaders,
    );
    return _cachedFileResponse(
      canvasKitFile,
      contentType: contentType,
      extraHeaders: needsCrossOriginIsolated
          ? _crossOriginIsolationHeaders
          : const <String, String>{},
    );
  }

  String _makeBuildConfigString() {
    return useWasm
        ? '''
        {
          compileTarget: "dart2wasm",
          renderer: "${webRenderer.name}",
          mainWasmPath: "/main.dart.wasm",
          jsSupportRuntimePath: "/main.dart.mjs",
        }
'''
        : '''
        {
          compileTarget: "dartdevc",
          renderer: "${webRenderer.name}",
          mainJsPath: "/main.dart.browser_test.dart.js",
        }
''';
  }

  // A handler that serves wrapper files used to bootstrap tests.
  shelf.Response _wrapperHandler(shelf.Request request) {
    final List<String> segments = request.url.pathSegments;
    if (segments.isNotEmpty && !segments.contains('') && segments.last.endsWith('.html')) {
      final String path = segments.join('/');
      final test = '${path.substring(0, path.length - '.html'.length)}.dart';
      // TODO(vegorov): this should probably be part of Wasm bootstrapping
      // script when compiling for testing (just like it is part of DDC runtime)
      final bumpStackTraceLimit = useWasm ? 'Error.stackTraceLimit = Infinity;' : '';
      // Non-Blink browsers cannot use the `chromium` CanvasKit build (which
      // assumes Blink image-decoding APIs), so force the `full` variant; also
      // explicitly allow Gecko/WebKit in `wasmAllowList` so `--wasm` tests run
      // regardless of flutter.js's default browser allowlist.
      final canvasKitVariant = _runtime.isBlink ? 'auto' : 'full';
      return shelf.Response.ok(
        '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="UTF-8">
  <title>${htmlEscape.convert(test)} Test</title>
  <script src="/flutter.js"></script>
  <script>
    $bumpStackTraceLimit
    _flutter.buildConfig = {
      builds: [
        ${_makeBuildConfigString()}
      ]
    }
    window.testSelector = ${jsonEncode(test).replaceAll('<', r'\u003c')};
    _flutter.loader.load({
      config: {
        canvasKitBaseUrl: "/canvaskit/",
        canvasKitVariant: "$canvasKitVariant",
        wasmAllowList: {
          blink: true,
          gecko: true,
          webkit: true,
          unknown: true,
        },
      }
    }).catch((error) => {
      console.error(error);
      const errorText = String(error);
      const stack = (error && error.stack) ? error.stack.toString() : '';
      const message = stack
        ? (stack.includes(errorText) ? stack : errorText + '\\n' + stack)
        : errorText;
      window.parent.postMessage({
        exception: true,
        data: [0, { type: 'loadException', message: message }],
      }, window.location.origin);
    });
  </script>
</head>
</html>
      ''',
        headers: <String, String>{
          'Content-Type': 'text/html',
          if (crossOriginIsolation) ..._crossOriginIsolationHeaders,
        },
      );
    }
    return shelf.Response.notFound('Not found.');
  }

  @override
  Future<RunnerSuite> load(
    String path,
    SuitePlatform platform,
    SuiteConfiguration suiteConfig,
    Object message,
  ) async {
    if (_closed) {
      throw StateError('Load called on a closed FlutterWebPlatform');
    }

    final String pathFromTest = _fileSystem.path.relative(
      path,
      from: _fileSystem.path.join(_root, 'test'),
    );
    final Uri suiteUrl = url.resolveUri(
      _fileSystem.path.toUri('${_fileSystem.path.withoutExtension(pathFromTest)}.html'),
    );
    final String relativePath = _fileSystem.path.relative(
      _fileSystem.path.normalize(path),
      from: _fileSystem.currentDirectory.path,
    );
    if (_logger.isVerbose) {
      _logger.printTrace('Loading test suite $relativePath.');
    }
    final PoolResource lockResource = await _suiteLock.request();
    var lockReleased = false;
    void releaseSuiteLock() {
      if (lockReleased) {
        return;
      }
      lockReleased = true;
      lockResource.release();
    }

    try {
      if (_closed) {
        throw StateError('Load called on a closed FlutterWebPlatform');
      }

      if (_browserLaunchFailure case (final ToolExit error, final StackTrace stackTrace)) {
        Error.throwWithStackTrace(error, stackTrace);
      }

      final Runtime browser = platform.runtime;
      try {
        _browserManager ??= await (_browserManagerFactory ?? _launchBrowser)(browser);
      } on Error {
        releaseSuiteLock();
        await _suiteLock.close();
        rethrow;
      } on ToolExit catch (error, stackTrace) {
        _browserLaunchFailure = (error, stackTrace);
        rethrow;
      }

      if (_closed) {
        unawaited(_browserManager!.close());
        throw StateError('Load called on a closed FlutterWebPlatform');
      }

      if (_logger.isVerbose) {
        _logger.printTrace('Running test suite $relativePath.');
      }

      Timer? watchdogTimer45s;
      Timer? watchdogTimer3m;
      Completer<Never>? timeoutCompleter;

      if (!_config.pauseAfterLoad) {
        timeoutCompleter = Completer<Never>();

        watchdogTimer45s = Timer(const Duration(seconds: 45), () async {
          try {
            if (_browserManager != null) {
              final String diagnostic = await _browserManager!.diagnoseHang();
              _logger.printStatus(diagnostic);
            }
          } on Object catch (e, st) {
            _logger.printTrace('Failed to diagnose hang during 45s warning: $e\n$st');
          }
        });

        watchdogTimer3m = Timer(const Duration(minutes: 3), () async {
          try {
            if (_browserManager != null) {
              final String diagnostic = await _browserManager!.diagnoseHang();
              _logger.printError(
                '[flutter_tools] Hard timeout of 3 minutes reached for test suite $relativePath.\n'
                '$diagnostic',
              );
            }
          } on Object catch (e, st) {
            _logger.printError('[flutter_tools] Failed to diagnose hang: $e\n$st');
          } finally {
            if (timeoutCompleter != null && !timeoutCompleter.isCompleted) {
              timeoutCompleter.completeWithToolExit(
                'Test suite $relativePath timed out after 3 minutes (stalled CanvasKit WASM fetch or unresponsive browser). '
                'Failing this suite so the remaining suites can run.',
              );
            }
          }
        });
      }

      void cancelWatchdogs() {
        watchdogTimer45s?.cancel();
        watchdogTimer3m?.cancel();
      }

      final cancelLoad = Completer<void>.sync();
      final RunnerSuite suite;
      try {
        final Future<RunnerSuite> loadFuture = _browserManager!.load(
          relativePath,
          suiteUrl,
          platform,
          suiteConfig,
          message,
          onDone: () {
            releaseSuiteLock();
            if (_logger.isVerbose) {
              _logger.printTrace('Test suite $relativePath finished.');
            }
          },
          cancel: cancelLoad.future,
        );

        if (!_config.pauseAfterLoad && timeoutCompleter != null) {
          suite = await Future.any<RunnerSuite>(<Future<RunnerSuite>>[
            loadFuture,
            timeoutCompleter.future,
          ]);
        } else {
          suite = await loadFuture;
        }
      } on Object {
        // A stalled iframe never closes its suite channel, so close it
        // explicitly here; the outer catch releases _suiteLock.
        cancelLoad.complete();
        rethrow;
      } finally {
        cancelWatchdogs();
      }

      if (_closed) {
        unawaited(suite.close());
        throw StateError('Load called on a closed FlutterWebPlatform');
      }

      return suite;
    } on Object {
      releaseSuiteLock();
      rethrow;
    }
  }

  /// Returns the [BrowserManager] for [browser], which should be a browser.
  ///
  /// If no browser manager is running yet, starts one.
  Future<BrowserManager> _launchBrowser(Runtime browser) async {
    if (_browserManager != null) {
      throw StateError('Another browser is currently running.');
    }

    final completer = Completer<WebSocketChannel>.sync();
    final String path = _webSocketHandler.create(
      webSocketHandler((WebSocketChannel webSocket, _) {
        completer.complete(webSocket);
      }),
    );
    final Uri webSocketUrl = url.replace(scheme: 'ws').resolve(path);
    final Uri hostUrl = url
        .resolve('static/index.html')
        .replace(
          queryParameters: <String, String>{
            'managerUrl': webSocketUrl.toString(),
            'debug': _config.pauseAfterLoad.toString(),
          },
        );

    _logger.printTrace('Serving tests at $hostUrl');

    final effectiveBrowserFlags = <String>[
      if (browser.isBlink) ...<String>[
        // Enforce high-DPI (3x) device scale factor and standard window size
        // to standardize rendering across platforms and match CI golden baselines.
        '--force-device-scale-factor=3',
        if (!_webBrowserFlags.any((String flag) => flag.startsWith('--window-size=')))
          '--window-size=800,600',
      ],
      ..._webBrowserFlags,
    ];

    final launchCancel = Completer<void>();
    _launchCancelCompleter = launchCancel;
    final Future<BrowserManager> launchFuture = BrowserManager.start(
      _browserLauncher,
      browser,
      hostUrl,
      completer.future,
      cancel: launchCancel.future,
      debug: _config.pauseAfterLoad,
      headless: _headless && !_config.pauseAfterLoad,
      logger: _logger,
      systemClock: _context.systemClock,
      webBrowserFlags: effectiveBrowserFlags,
    );
    _inFlightLaunch = launchFuture;
    try {
      final BrowserManager manager = await launchFuture;
      _browserManager = manager;
      return manager;
    } finally {
      if (identical(_inFlightLaunch, launchFuture)) {
        _inFlightLaunch = null;
        _launchCancelCompleter = null;
      }
    }
  }

  @override
  Future<void> closeEphemeral() async {
    if (_browserManager != null) {
      await _browserManager!.close();
    }
  }

  @override
  Future<void> close() => _closeMemo.runOnce(() async {
    final Completer<void>? launchCancel = _launchCancelCompleter;
    if (launchCancel != null && !launchCancel.isCompleted) {
      launchCancel.complete();
    }
    final Future<BrowserManager>? inFlightLaunch = _inFlightLaunch;
    await Future.wait<void>(<Future<void>>[
      if (inFlightLaunch != null)
        inFlightLaunch
            .then<void>((BrowserManager manager) => manager.close(), onError: (_) {})
            .timeout(kInFlightLaunchCloseTimeout, onTimeout: () {}),
      ?_browserManager?.close(),
      _server.close(),
      _testGoldenComparator.close(),
    ]);
  });
}

class OneOffHandler {
  /// A map from URL paths to handlers.
  final _handlers = <String, shelf.Handler>{};

  /// The counter of handlers that have been activated.
  var _counter = 0;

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
    final List<String> components = request.url.path.split('/');
    if (components.isEmpty) {
      return shelf.Response.notFound(null);
    }
    final String path = components.removeAt(0);
    final FutureOr<shelf.Response> Function(shelf.Request)? handler = _handlers.remove(path);
    if (handler == null) {
      return shelf.Response.notFound(null);
    }
    return handler(request.change(path: path));
  }
}

class BrowserManager {
  /// Creates a new BrowserManager that communicates with [_browser] over
  /// [webSocket].
  BrowserManager._(
    this._browser,
    this._runtime,
    WebSocketChannel webSocket,
    this._logger,
    this._systemClock, {
    WipConnection? wipConnection,
  }) : _wipConnection = wipConnection {
    if (wipConnection != null) {
      _networkTracker = CdpNetworkTracker(wipConnection, _logger, _systemClock);
      unawaited(_networkTracker!.enable());
    }

    unawaited(
      _browser.onExit.then((int exitCode) {
        final pidSuffix = _browser.pid != null ? ' (PID: ${_browser.pid})' : '';
        if (_unexpectedDisconnect) {
          if (exitCode != 0) {
            _logger.printError(
              '${_browser.name} browser process$pidSuffix '
              'exited with code $exitCode after disconnecting from the test host.',
            );
          }
        } else if (!_closed) {
          _logger.printError(
            '${_browser.name} browser process$pidSuffix '
            'exited unexpectedly with code $exitCode during test execution.',
          );
        }
      }),
    );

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

    // Whenever we get a message, no matter which child channel it's for, we know
    // the browser is still running code which means the user isn't debugging.
    _channel = MultiChannel<Object?>(
      webSocket.cast<String>().transform(jsonDocument).changeStream((Stream<Object?> stream) {
        return stream
            .handleError((Object error) {
              final formatException = error as FormatException;
              _logger.printWarning(
                'Received unexpected non-JSON message from browser WebSocket: ${formatException.source}',
              );
              _logger.printTrace('JSON decode error: $formatException');
            }, test: (error) => error is FormatException)
            .map((Object? message) {
              if (!_closed) {
                _timer.reset();
                _lastMessageTime = _systemClock.now();
              }
              for (final RunnerSuiteController controller in _controllers) {
                controller.setDebugging(false);
              }

              return message;
            });
      }),
    );

    _environment = _loadBrowserEnvironment();
    _channel.stream.listen(_onMessage, onDone: _onDisconnect);
  }

  /// Creates a manager for an already-running [browser] connected over
  /// [webSocket].
  @visibleForTesting
  factory BrowserManager.test(
    WebTestBrowser browser,
    Runtime runtime,
    WebSocketChannel webSocket,
    Logger logger,
    SystemClock systemClock,
  ) = BrowserManager._;

  /// The browser instance that this is connected to via [_channel].
  final WebTestBrowser _browser;
  final Runtime _runtime;
  final Logger _logger;
  final SystemClock _systemClock;
  final WipConnection? _wipConnection;
  CdpNetworkTracker? _networkTracker;
  DateTime? _lastMessageTime;

  /// The channel used to communicate with the browser.
  ///
  /// This is connected to a page running `static/host.dart`.
  late MultiChannel<Object?> _channel;

  /// The ID of the next suite to be loaded.
  ///
  /// This is used to ensure that the suites can be referred to consistently
  /// across the client and server.
  var _suiteID = 0;

  /// Whether the channel to the browser has closed.
  var _closed = false;

  /// Whether the browser disconnected before this manager started closing it.
  var _unexpectedDisconnect = false;

  /// The completer for [_BrowserEnvironment.displayPause].
  ///
  /// This will be `null` as long as the browser isn't displaying a pause
  /// screen.
  CancelableCompleter<void>? _pauseCompleter;

  /// The controller for [_BrowserEnvironment.onRestart].
  final _onRestartController = StreamController<void>.broadcast();

  /// The environment to attach to each suite.
  late Future<_BrowserEnvironment> _environment;

  /// Controllers for every suite in this browser.
  ///
  /// These are used to mark suites as debugging or not based on the browser's
  /// pings.
  final _controllers = <RunnerSuiteController>{};

  // A timer that's reset whenever we receive a message from the browser.
  //
  // Because the browser stops running code when the user is actively debugging,
  // this lets us detect whether they're debugging reasonably accurately.
  late RestartableTimer _timer;

  final _closeMemoizer = AsyncMemoizer<void>();

  /// Maximum time to wait for a launched browser to open its WebSocket back to
  /// the test host before terminating the browser and throwing a [ToolExit].
  @visibleForTesting
  static const kBrowserConnectTimeout = Duration(seconds: 60);

  static Future<WipConnection?> _connectChromiumWip(Chromium browser, Logger logger) async {
    try {
      final ChromeTab? tab = await browser.chromeConnection.getTab(
        (ChromeTab tab) => tab.url.contains('index.html'),
        retryFor: const Duration(seconds: 5),
      );
      if (tab == null) {
        return null;
      }
      final WipConnection connection = await tab.connect();
      await connection.runtime.enable();
      connection.runtime.onConsoleAPICalled.listen((ConsoleAPIEvent event) {
        logger.printStatus(
          '[BROWSER CONSOLE] [${event.type}]: '
          '${event.args.map((RemoteObject a) => a.value ?? a.description).join(" ")}',
        );
      });
      connection.runtime.onExceptionThrown.listen((ExceptionThrownEvent event) {
        logger.printStatus('[BROWSER EXCEPTION]: ${event.exceptionDetails}');
      });
      return connection;
    } on Object {
      return null;
    }
  }

  /// Starts the browser identified by [runtime] and has it connect to [url].
  ///
  /// [url] should serve a page that establishes a WebSocket connection with
  /// this process. That connection, once established, should be emitted via
  /// [future].
  ///
  /// When [debug] is `false`, waits at most [connectTimeout] for [future] to
  /// emit a connection before closing the browser and throwing a [ToolExit].
  /// When [debug] is `true` (used for `--start-paused`), the connect timeout is
  /// disabled.
  ///
  /// The browser will start in headless mode if [headless] is `true`.
  ///
  /// Add arbitrary browser flags via [webBrowserFlags]. If [cancel] completes
  /// before the connection is established, launch cancellation is forwarded to
  /// [browserLauncher], any launched browser is closed, and the returned future
  /// completes with a [StateError].
  ///
  /// Returns the browser manager, or throws an exception if
  /// a connection fails to be established.
  static Future<BrowserManager> start(
    WebTestBrowserLauncher browserLauncher,
    Runtime runtime,
    Uri url,
    Future<WebSocketChannel> future, {
    bool debug = false,
    bool headless = true,
    List<String> webBrowserFlags = const <String>[],
    Duration connectTimeout = kBrowserConnectTimeout,
    Future<void>? cancel,
    required Logger logger,
    required SystemClock systemClock,
  }) async {
    var canceled = false;
    if (cancel != null) {
      unawaited(
        cancel.then<void>((_) {
          canceled = true;
        }),
      );
    }
    // WARNING: Do not pass a reused `--user-data-dir` / profile directory here.
    // The cached test assets (see [_kStaticAssetCacheControl]) have no
    // validator, so an HTTP cache that survives this invocation can serve stale
    // compiled test code to a later run.
    final WebTestBrowser browser = await browserLauncher.launch(
      url.toString(),
      headless: headless,
      webBrowserFlags: webBrowserFlags,
      cancel: cancel,
    );

    Future<void> closeBrowserQuietly(String reason) async {
      try {
        await browser.close();
      } on Object catch (error, stackTrace) {
        logger.printTrace('Failed to close ${runtime.name} $reason: $error\n$stackTrace');
      }
    }

    if (canceled) {
      await closeBrowserQuietly('after launch cancel');
      throw StateError('${runtime.name} launch canceled because FlutterWebPlatform was closed.');
    }

    final Future<WipConnection?>? wipConnectionFuture = browser is Chromium
        ? _connectChromiumWip(browser, logger)
        : null;
    final completer = Completer<BrowserManager>();
    var stopped = false;

    Timer? connectTimer;
    Future<void> failStart(
      String reason,
      void Function() completeFailure, {
      void Function()? beforeClose,
    }) async {
      if (stopped || completer.isCompleted) {
        return;
      }
      stopped = true;
      connectTimer?.cancel();
      beforeClose?.call();
      try {
        await closeBrowserQuietly(reason);
      } finally {
        if (!completer.isCompleted) {
          completeFailure();
        }
      }
    }

    if (!debug) {
      connectTimer = Timer(connectTimeout, () async {
        await failStart(
          'after connect timeout',
          () => completer.completeWithToolExit(
            'Timed out waiting for ${runtime.name} to connect to the test host '
            'after ${connectTimeout.inSeconds} seconds.',
          ),
          beforeClose: () {
            final List<String> recentLogs = browser.recentLogs.toList();
            if (recentLogs.isNotEmpty) {
              logger.printError(
                'Last ${recentLogs.length} lines of ${runtime.name} output:\n'
                '${recentLogs.join('\n')}',
              );
            }
          },
        );
      });
    }

    if (cancel != null) {
      unawaited(
        cancel.then<void>(
          (_) => failStart(
            'after launch cancel',
            () => completer.completeError(
              StateError('${runtime.name} launch canceled because FlutterWebPlatform was closed.'),
            ),
          ),
        ),
      );
    }

    unawaited(
      browser.onExit.then<void>(
        (int? browserExitCode) => failStart(
          'after premature exit',
          () => completer.completeWithToolExit(
            '${runtime.name} exited with code $browserExitCode before connecting.',
          ),
        ),
        onError: (Object error, StackTrace stackTrace) =>
            failStart('after exit error', () => completer.completeError(error, stackTrace)),
      ),
    );
    unawaited(
      future.then(
        (WebSocketChannel webSocket) async {
          connectTimer?.cancel();
          if (stopped || completer.isCompleted) {
            unawaited(webSocket.sink.close());
            return;
          }
          // The test page can open its WebSocket before the CDP connection is
          // established. Wait for CDP (bounded) so hang diagnostics have it.
          final WipConnection? wipConnection = wipConnectionFuture != null
              ? await wipConnectionFuture.timeout(
                  const Duration(seconds: 10),
                  onTimeout: () => null,
                )
              : null;
          if (stopped || completer.isCompleted) {
            unawaited(webSocket.sink.close());
            return;
          }
          completer.complete(
            BrowserManager._(
              browser,
              runtime,
              webSocket,
              logger,
              systemClock,
              wipConnection: wipConnection,
            ),
          );
        },
        onError: (Object error, StackTrace stackTrace) =>
            failStart('after WebSocket error', () => completer.completeError(error, stackTrace)),
      ),
    );

    return completer.future;
  }

  /// Loads [_BrowserEnvironment].
  Future<_BrowserEnvironment> _loadBrowserEnvironment() async {
    return _BrowserEnvironment(this, null, _browser.remoteDebuggerUrl, _onRestartController.stream);
  }

  /// Tells the browser to load a test suite from the URL [url].
  ///
  /// [url] should be an HTML page with a reference to the JS-compiled test
  /// suite. [path] is the path of the original test suite file, which is used
  /// for reporting. [suiteConfig] is the configuration for the test suite.
  Future<RunnerSuite> load(
    String path,
    Uri url,
    SuitePlatform platform,
    SuiteConfiguration suiteConfig,
    Object message, {
    required void Function() onDone,
    required Future<void> cancel,
  }) async {
    final int suiteID = _suiteID++;
    url = url.replace(
      fragment: Uri.encodeFull(
        jsonEncode(<String, Object>{
          'metadata': suiteConfig.metadata.serialize(),
          'browser': _runtime.identifier,
          // Give each suite load a unique fragment URL so host.dart's window
          // message listener does not collide if the same file is reloaded
          // after a pre-'port' stall.
          'id': suiteID,
        }),
      ),
    );

    RunnerSuiteController? controller;
    var iframeClosed = false;
    void closeIframe() {
      if (_closed || iframeClosed) {
        return;
      }
      iframeClosed = true;
      _controllers.remove(controller);
      _channel.sink.add(<String, Object>{'command': 'closeSuite', 'id': suiteID});
    }

    // The virtual channel will be closed when the suite is closed, in which
    // case we should unload the iframe.
    final VirtualChannel<Object?> virtualChannel = _channel.virtualChannel();
    final int suiteChannelID = virtualChannel.id;
    final StreamChannel<Object?> suiteChannel = virtualChannel.transformStream(
      StreamTransformer<Object?, Object?>.fromHandlers(
        handleDone: (EventSink<Object?> sink) {
          closeIframe();
          sink.close();
          onDone();
        },
      ),
    );

    _channel.sink.add(<String, Object>{
      'command': 'loadSuite',
      'url': url.toString(),
      'id': suiteID,
      'channel': suiteChannelID,
    });

    void closeSuiteChannel() {
      closeIframe();
      if (!_closed) {
        unawaited(suiteChannel.sink.close());
      }
    }

    unawaited(cancel.then((_) => closeSuiteChannel()));

    try {
      final _BrowserEnvironment environment = await _environment;
      if (_closed || iframeClosed) {
        throw StateError('Suite load canceled for $path.');
      }
      controller = deserializeSuite(
        path,
        platform,
        suiteConfig,
        environment,
        suiteChannel,
        message,
      );

      _controllers.add(controller);
      return await controller.suite;
      // Not limiting to catching Exception because the exception is rethrown.
    } catch (_) {
      closeSuiteChannel();
      rethrow;
    }
  }

  /// An implementation of [Environment.displayPause].
  CancelableOperation<void> _displayPause() {
    if (_pauseCompleter != null) {
      return _pauseCompleter!.operation;
    }
    _pauseCompleter = CancelableCompleter<void>(
      onCancel: () {
        _channel.sink.add(<String, String>{'command': 'resume'});
        _pauseCompleter = null;
      },
    );
    _pauseCompleter!.operation.value.whenComplete(() {
      _pauseCompleter = null;
    });
    _channel.sink.add(<String, String>{'command': 'displayPause'});

    return _pauseCompleter!.operation;
  }

  /// The callback for handling messages received from the host page.
  void _onMessage(Object? message) {
    switch (message) {
      case {'command': 'ping'}:
        break;
      case {'command': 'restart'}:
        _onRestartController.add(null);
      case {'command': 'resume'}:
        if (_pauseCompleter != null) {
          _pauseCompleter!.complete();
        }
      default:
        // Unreachable.
        assert(false, 'Unexpected message from browser host page: $message');
    }
  }

  /// Diagnoses potential test suite timeouts or browser hangs.
  Future<String> diagnoseHang() async {
    final report = StringBuffer();
    report.writeln('[flutter_tools] --- ${_browser.name} Web Test Timeout Diagnostic ---');

    final DateTime now = _systemClock.now();
    final Duration? timeSinceLastPing = _lastMessageTime != null
        ? now.difference(_lastMessageTime!)
        : null;

    final bool isWsAlive =
        timeSinceLastPing != null && timeSinceLastPing < const Duration(seconds: 5);
    if (timeSinceLastPing != null) {
      report.writeln(
        '  WebSocket Traffic: ${isWsAlive ? "Active" : "Inactive"} (Last message received ${timeSinceLastPing.inSeconds}s ago)',
      );
    } else {
      report.writeln('  WebSocket Traffic: Inactive (No WebSocket messages received)');
    }

    var isCdpResponsive = false;
    final WipConnection? wipConnection = _wipConnection;
    if (wipConnection != null) {
      try {
        final WipResponse response = await wipConnection
            .sendCommand('Runtime.evaluate', <String, Object?>{'expression': '1 + 1'})
            .timeout(const Duration(seconds: 2));
        if (response.result case {'result': {'value': 2}}) {
          isCdpResponsive = true;
        }
      } on Object {
        // CDP timed out or the connection is gone; isCdpResponsive stays false.
      }
      report.writeln(
        '  ${_browser.name} Host CDP Responsiveness: ${isCdpResponsive ? "Responsive" : "Unresponsive / Timed out"}',
      );
    } else {
      report.writeln('  ${_browser.name} Host CDP Responsiveness: CDP connection unavailable.');
    }

    final List<String> pendingAssetRequests = _networkTracker?.getStalledRequests() ?? <String>[];

    if (wipConnection == null) {
      if (isWsAlive) {
        report.writeln('  Diagnosis: [Iframe Execution Stalled (CDP Unavailable)]');
        report.writeln(
          '    ${_browser.name} host WebSocket is active, but CDP is unavailable to distinguish stalled asset fetches from stalled JS execution.',
        );
      } else {
        report.writeln('  Diagnosis: [Browser Process Unresponsive / Crash (CDP Unavailable)]');
        report.writeln(
          '    ${_browser.name} host WebSocket is inactive and CDP is unavailable; the browser process or main thread may be unresponsive or frozen.',
        );
      }
    } else if (isCdpResponsive) {
      if (pendingAssetRequests.isNotEmpty) {
        report.writeln('  Diagnosis: [Iframe WASM/Asset Fetch Stalled]');
        report.writeln(
          '    ${_browser.name} host process is healthy, but asset request(s) are pending in the browser:',
        );
        for (final req in pendingAssetRequests) {
          report.writeln('      - $req');
        }
      } else {
        report.writeln('  Diagnosis: [Iframe JS Execution Stalled]');
        report.writeln(
          '    ${_browser.name} host process is healthy and no network requests are pending, but the test iframe JS execution stalled.',
        );
      }
    } else {
      report.writeln('  Diagnosis: [Browser Process Freeze / Crash]');
      report.writeln(
        '    ${_browser.name} process or main renderer thread is unresponsive or frozen.',
      );
    }
    report.write('[flutter_tools] ---------------------------------------------');

    return report.toString();
  }

  /// Handles the browser closing its end of the channel.
  ///
  /// Report an unexpected disconnect before cleanup starts. Keep reporting the
  /// process exit code after cleanup starts, because the exit notification can
  /// arrive after the connection closes. This does not imply that the process
  /// crashed: cleanup may have closed a browser whose page or renderer died.
  Future<void> _onDisconnect() {
    if (!_closed) {
      _unexpectedDisconnect = true;
      _logger.printError(
        'The ${_runtime.name} browser closed its connection to the test host '
        'unexpectedly, so any unfinished test suites are reported as '
        '"did not complete". The browser process, page, or renderer may have '
        'crashed or been terminated, for example after running out of memory.',
      );
    }
    return close();
  }

  /// Closes the manager and releases any resources it owns, including closing
  /// the browser.
  Future<void> close() {
    return _closeMemoizer.runOnce(() {
      _closed = true;
      _timer.cancel();
      unawaited(_networkTracker?.dispose());
      if (_pauseCompleter != null) {
        _pauseCompleter!.complete();
      }
      _pauseCompleter = null;
      _controllers.clear();
      return _browser.close();
    });
  }
}

/// Tracks active network requests via Chrome DevTools Protocol to identify pending or stalled asset fetches.
class CdpNetworkTracker {
  /// Creates a [CdpNetworkTracker] using the provided [connection].
  CdpNetworkTracker(this.connection, this._logger, this._systemClock);

  /// The connection to the Chrome DevTools Protocol.
  final WipConnection connection;
  final Logger _logger;
  final SystemClock _systemClock;
  final Map<String, _PendingRequestInfo> _pendingRequests = <String, _PendingRequestInfo>{};
  StreamSubscription<WipEvent>? _subscription;
  bool _disposed = false;

  Future<void> enable() async {
    try {
      await connection.sendCommand('Network.enable');
      if (_disposed) {
        return;
      }
      _subscription = connection.onNotification.listen((WipEvent event) {
        switch (event) {
          case WipEvent(
            method: 'Network.requestWillBeSent',
            params: {'requestId': final String requestId, 'request': {'url': final String url}},
          ):
            _pendingRequests[requestId] = _PendingRequestInfo(
              url: url,
              startTime: _systemClock.now(),
            );
          case WipEvent(
            method: 'Network.loadingFinished' || 'Network.loadingFailed',
            params: {'requestId': final String requestId},
          ):
            _pendingRequests.remove(requestId);
        }
      });
    } on Object catch (e) {
      // Network tracking is best-effort diagnostics; never fail the test run over it.
      _logger.printWarning('Failed to enable CDP network tracking for hang diagnostics: $e');
    }
  }

  List<String> getStalledRequests({Duration threshold = const Duration(seconds: 5)}) {
    final DateTime now = _systemClock.now();
    return _pendingRequests.values
        .where((_PendingRequestInfo r) => now.difference(r.startTime) >= threshold)
        .map(
          (_PendingRequestInfo r) =>
              '${r.url} (pending for ${now.difference(r.startTime).inSeconds}s)',
        )
        .toList();
  }

  Future<void> dispose() async {
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
  }
}

class _PendingRequestInfo {
  _PendingRequestInfo({required this.url, required this.startTime});
  final String url;
  final DateTime startTime;
}

/// An implementation of [Environment] for the browser.
///
/// All methods forward directly to [BrowserManager].
class _BrowserEnvironment implements Environment {
  _BrowserEnvironment(this._manager, this.observatoryUrl, this.remoteDebuggerUrl, this.onRestart);

  final BrowserManager _manager;

  @override
  final supportsDebugging = true;

  // TODO(bkonyi): update package:test_core to no longer reference Observatory.
  @override
  final Uri? observatoryUrl;

  @override
  final Uri? remoteDebuggerUrl;

  @override
  final Stream<void> onRestart;

  @override
  CancelableOperation<void> displayPause() => _manager._displayPause();
}
