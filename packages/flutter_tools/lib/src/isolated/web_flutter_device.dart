// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:dds/dds.dart';
import 'package:dwds/dwds.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:vm_service/vm_service.dart' as vmservice;
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../application_package.dart';
import '../asset.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/template.dart';
import '../base/utils.dart';
import '../build_info.dart';
import '../cache.dart';
import '../compile.dart';
import '../convert.dart';
import '../dart/language_version.dart';
import '../dart/package_map.dart';
import '../devfs.dart';
import '../device.dart';
import '../flutter_plugins.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../run_cold.dart';
import '../run_hot.dart';
import '../version.dart';
import '../vmservice.dart';
import '../web/chrome.dart';
import '../web/compile.dart';
import '../web/devfs_config.dart';
import '../web/file_generators/main_dart.dart' as main_dart;
import '../web/web_debug_config.dart';
import '../web/web_device.dart';
import 'devfs_web.dart';
import 'web_expression_compiler.dart';

/// Error message reported when the tool cannot establish a debug connection to
/// the running web application instance.
const kExitMessage =
    'Failed to establish connection with the application '
    'instance in Chrome.\nThis can happen if the websocket connection used by the '
    'web tooling is unable to correctly establish a connection, for example due to a firewall.';

/// A [FlutterDevice] that serves and controls a Flutter web application via
/// [WebDevFS], DWDS, and optionally the Chrome DevTools Protocol.
class WebFlutterDevice extends FlutterDevice {
  /// Creates a web-backed [FlutterDevice] for [device].
  ///
  /// Uses [_webConfig] as the single source of truth for web compiler, dev
  /// server, and Wasm configuration. Injects [_templateRenderer] for generating
  /// web plugin registrants without coupling this library to a concrete
  /// template engine, and forwards optional [_urlTunneller] and [_platformArgs]
  /// to [WebDevFS] and [Device.startApp].
  WebFlutterDevice(
    super.device, {
    required super.buildInfo,
    required FlutterDeviceFactoryContext super.context,
    required super.developmentShaderCompiler,
    required this._flutterProject,
    required super.generator,
    required super.targetPlatform,
    required this._templateRenderer,
    this._platformArgs = const <String, Object?>{},
    this._urlTunneller,
    super.userIdentifier,
    this._webConfig = const WebDebugConfig(),
  });

  static const _kNoLaunchChromeArg = 'no-launch-chrome';
  static const _kUriArg = 'uri';
  static const _kHttpScheme = 'http';
  static const _kHttpsScheme = 'https';
  static const _kChromeExtensionPrefix = 'chrome-extension';
  static const _kPageReloadMethod = 'Page.reload';
  static const _kIgnoreCacheParam = 'ignoreCache';
  static const _kWebEntrypointFileName = 'web_entrypoint.dart';
  static const _kWebPluginRegistrantFileName = 'web_plugin_registrant.dart';
  static const _kOrgDartlangAppScheme = 'org-dartlang-app';
  static const _kMainDillPath = 'main.dart.dill';
  static const _kIncrementalDillPath = 'main.dart.incremental.dill';
  static const _kHotReloadMethod = 'reloadSources';
  static const _kHotRestartMethod = 'hotRestart';
  static const _kPauseIsolatesOnStartFlag = 'pause_isolates_on_start';
  static const _kWsPathSuffix = '/ws';
  static const _kRunCommandName = 'run';
  static const _kWebIncrementalRestartVariable = 'web-incremental-restart';
  static const _kDwdsScreenshotMethod = 'ext.dwds.screenshot';
  static const _kScreenshotDataKey = 'data';

  final FlutterProject _flutterProject;
  final Map<String, Object?> _platformArgs;
  final TemplateRenderer _templateRenderer;
  final UrlTunneller? _urlTunneller;
  final WebDebugConfig _webConfig;

  @override
  @protected
  FlutterDeviceFactoryContext get context => super.context as FlutterDeviceFactoryContext;

  late final Analytics _analytics;
  late final Uri _launchUrl;
  WipConnection? _wipConnection;
  Future<ConnectionResult?>? _connectDebug;
  Completer<void>? _attachingCompleter;
  Directory? _generatedEntrypointDirectory;
  StreamSubscription<vmservice.Event>? _serviceSub;
  StreamSubscription<vmservice.Event>? _resumeSub;
  final _registeredMethodsForService = <String, String>{};
  var _resetCompilerOnNextUpdate = false;
  var _disposed = false;

  FileSystem get _fs => context.fs;
  Logger get _logger => context.logger;

  ChromiumLauncher? get _chromiumLauncher {
    final Device? targetDevice = device;
    return targetDevice is ChromiumDevice ? targetDevice.chromeLauncher : null;
  }

  /// Whether the tool launches (and therefore owns a DevTools protocol
  /// connection to) a Chromium instance for this run.
  bool get _toolLaunchesChromium =>
      device is ChromiumDevice && _platformArgs[_kNoLaunchChromeArg] != true;

  /// Whether DWDS connects via WebSocket rather than the Chrome DevTools
  /// protocol.
  @visibleForTesting
  bool get useDwdsWebSocketConnection => !_toolLaunchesChromium;

  @override
  bool get defersServiceProtocolConnection => true;

  @override
  bool get alwaysReloadSources => true;

  @override
  String get hotRestartTimingVariableName => _kWebIncrementalRestartVariable;

  /// Cold web builds (profile, release, and Wasm) support rebuild-and-reload
  /// restarts even when [hotMode] is `false`; debug JS builds defer to
  /// [FlutterDevice.supportsRestart] so `--no-hot` stays honored.
  @override
  bool supportsRestart({required bool hotMode}) =>
      !usesHotRunner(hotMode: hotMode) || super.supportsRestart(hotMode: hotMode);

  @override
  bool get supportsPerformanceOverlay => false;

  @override
  bool get supportsVmServiceScreenshot => true;

  @override
  Future<Uint8List?> takeVmServiceScreenshot() async {
    final vmservice.Response? response = await vmService?.callMethodWrapper(_kDwdsScreenshotMethod);
    if (response?.json case {_kScreenshotDataKey: final String data}) {
      return base64.decode(data);
    }
    return null;
  }

  /// Wasm web builds are ahead-of-time compiled and do not expose a Dart VM
  /// debug runtime.
  @override
  bool get supportsDebugRuntime => !_webConfig.useWasm;

  @override
  bool get supportsProfileServiceProtocol => false;

  @override
  bool get usesSharedDartPluginRegistry => false;

  /// Shaders cannot be evicted during web hot reload because
  /// `ext.ui.window.reinitializeShader` is unsupported by the web engine
  /// (https://github.com/flutter/flutter/issues/137265).
  @override
  bool get supportsShaderReload => false;

  /// DWDS does not implement `getIsolatePauseEvent` yet
  /// (https://github.com/dart-lang/webdev/issues/2894), so hot reload skips the
  /// pre-reassemble pause-event lookup.
  @override
  bool get supportsIsolatePauseEventLookup => false;

  /// Debug JS web builds always use [HotRunner] (even when `--no-hot` disables
  /// hot reload), while Wasm, profile, and release builds use [ColdRunner].
  @override
  bool usesHotRunner({required bool hotMode}) => buildInfo.isDebug && !_webConfig.useWasm;

  /// DevTools are only supported for debug JS web builds and are served by DWDS
  /// rather than `device.dds`.
  @override
  bool launchDevToolsInBrowser() => buildInfo.isDebug && !_webConfig.useWasm;

  @override
  List<String> extraFrontEndOptionsForCache(BuildInfo buildInfo) => ddcFrontEndOptions(buildInfo);

  @override
  Future<void> invokeExtensionRpcOnFirstView(
    String method, {
    required Map<String, Object?> params,
  }) async {
    await vmService!.callMethodWrapper(method, args: params);
  }

  @override
  Future<void> confirmAssetDirectory(List<FlutterView> views) async {}

  @override
  Future<void> prepareHotLaunch({required HotRunner hotRunner}) async {
    _analytics = hotRunner.analytics;
    await _prepareLaunch(
      applicationPackageFactory: hotRunner.applicationPackageFactory,
      target: hotRunner.target,
    );

    final ExpressionCompiler? expressionCompiler = _webConfig.enableExpressionEvaluation
        ? WebExpressionCompiler(generator!, fileSystem: _fs)
        : null;

    _launchUrl = await _createAndStartWebDevFS(
      enableDwds: hotRunner.supportsServiceProtocol,
      expressionCompiler: expressionCompiler,
      runner: hotRunner,
    );
    _resetCompilerOnNextUpdate = true;
  }

  @override
  Future<int> runHot({required HotRunner hotRunner, String? route}) async {
    final webDevFS = devFS! as WebDevFS;
    final bool useDebugExtension =
        device is WebServerDevice && hotRunner.debuggingOptions.startPaused;
    // Subscribe to connected apps before marking the server ready so early
    // browser connections are not dropped.
    _connectDebug = hotRunner.supportsServiceProtocol ? webDevFS.connect(useDebugExtension) : null;
    webDevFS.markReady();

    return _startBrowserAndConnectTab(
      debuggingOptions: hotRunner.debuggingOptions,
      route: route,
      target: hotRunner.target,
      url: _launchUrl,
    );
  }

  @override
  void attachDeferredConnection({
    required HotRunner hotRunner,
    required void Function(DebugConnectionInfo) onConnected,
    required void Function() onDisconnected,
    ReloadSources? reloadSources,
  }) {
    if (!hotRunner.supportsServiceProtocol) {
      onConnected(DebugConnectionInfo());
      return;
    }
    final FlutterDeviceFactoryContext(:FlutterVersion flutterVersion, :Logger logger) = context;
    final DebuggingOptions debuggingOptions = hotRunner.debuggingOptions;
    assert(_connectDebug != null);
    unawaited(
      _connectDebug!.then((ConnectionResult? connectionResult) async {
        if (_disposed || connectionResult == null) {
          return;
        }
        final attaching = Completer<void>();
        _attachingCompleter = attaching;
        try {
          final DebugConnection debugConnection = connectionResult.debugConnection!;
          unawaited(
            debugConnection.onDone.whenComplete(() {
              if (!_disposed) {
                onDisconnected();
              }
            }),
          );

          final Uri websocketUri = Uri.parse(debugConnection.uri);
          final service = FlutterVmService(
            connectionResult.vmService,
            wsAddress: websocketUri,
            httpAddress: _httpUriFromWebsocketUri(websocketUri),
          );
          final Device targetDevice = device!;

          // Start echoing and bind the VM Service to WebDeviceLogReader before
          // subscribing to Service and Isolate streams to preserve the expected
          // streamListen order (Stdout, Stderr, Service, Isolate, Extension).
          final setupSteps = <Future<void> Function()>[
            if (debuggingOptions.startPaused && debuggingOptions.debuggingEnabled)
              () async {
                try {
                  final vmservice.Response result = await service.service.setFlag(
                    _kPauseIsolatesOnStartFlag,
                    'true',
                  );
                  if (result is! vmservice.Success) {
                    logger.printError('setFlag failure: $result');
                  }
                } on Exception catch (e) {
                  logger.printError(
                    'Failed to set $_kPauseIsolatesOnStartFlag=true, proceeding. '
                    'Error: $e',
                  );
                }
              },
            () => startEchoingDeviceLog(debuggingOptions),
            () async {
              final DeviceLogReader logReader = await targetDevice.getLogReader(app: package);
              await logReader.provideVmService(service);
            },
            () async {
              _serviceSub = service.service.onServiceEvent.listen(_onServiceEvent);
            },
            for (final streamId in <String>[
              vmservice.EventStreams.kService,
              vmservice.EventStreams.kIsolate,
            ])
              () async {
                try {
                  await service.service.streamListen(streamId);
                } on vmservice.RPCError {
                  // Safe to ignore if already subscribed.
                }
              },
            () => setUpVmService(
              reloadSources: reloadSources,
              device: targetDevice,
              flutterProject: _flutterProject,
              flutterVersion: flutterVersion,
              printStructuredErrorLogMethod: hotRunner.printStructuredErrorLog,
              vmService: service.service,
            ),
          ];

          for (final step in setupSteps) {
            if (_disposed) {
              return;
            }
            await step();
          }
          if (_disposed) {
            return;
          }

          vmService = service;
          if (targetDevice is WebDevice && debugConnection.devToolsUri != null) {
            targetDevice.devToolsUri = Uri.parse(debugConnection.devToolsUri!);
          }

          if (!debuggingOptions.startPaused) {
            connectionResult.appConnection!.runMain();
          } else {
            _resumeSub = service.service.onDebugEvent.listen((vmservice.Event event) {
              if (event.kind == vmservice.EventKind.kResume) {
                connectionResult.appConnection!.runMain();
                unawaited(_resumeSub?.cancel());
                _resumeSub = null;
              }
            });
          }

          logger.printStatus('Debug service listening on $websocketUri');
          onConnected(
            DebugConnectionInfo(
              wsUri: websocketUri,
              devToolsUri: debugConnection.devToolsUri?.toUri(),
              dtdUri: debugConnection.dtdUri?.toUri(),
            ),
          );
        } finally {
          if (_disposed) {
            await _cancelSubscriptions();
          }
          if (identical(_attachingCompleter, attaching)) {
            _attachingCompleter = null;
            attaching.complete();
          }
        }
      }),
    );
  }

  @override
  Never handleConnectionException(Exception error, StackTrace stackTrace) {
    if (error is WebSocketException ||
        error is ChromeDebugException ||
        error is AppConnectionException ||
        error is SocketException ||
        error is HttpException) {
      _logger.printError(error.toString(), stackTrace: stackTrace);
      throwToolExit(kExitMessage);
    }
    if (error is TimeoutException) {
      _logger.printError(
        'Failed to establish connection with the web debug service: $error',
        stackTrace: stackTrace,
      );
      throwToolExit('Failed to connect to the web debug service.');
    }
    if (error is DartDevelopmentServiceException) {
      if (error.errorCode != DartDevelopmentServiceException.failedToStartError) {
        _logger.printError(error.message, stackTrace: stackTrace);
      }
      throwToolExit(kExitMessage);
    }
    Error.throwWithStackTrace(error, stackTrace);
  }

  @override
  Future<UpdateFSReport> updateDevFS({
    required String dillOutputPath,
    required List<Uri> invalidatedFiles,
    required Uri mainUri,
    required PackageConfig packageConfig,
    required String pathToReload,
    AssetBundle? bundle,
    bool bundleDirty = false,
    bool bundleFirstUpload = false,
    bool fullRestart = false,
    String? target,
  }) async {
    final bool resetCompiler = _resetCompilerOnNextUpdate;
    _resetCompilerOnNextUpdate = false;
    final Status devFSStatus = _logger.startProgress(
      'Waiting for connection from debug service on ${device!.displayName}...',
    );
    final UpdateFSReport report;
    try {
      report = await devFS!.update(
        mainUri: await _generateEntrypoint(mainUri, packageConfig),
        target: target,
        bundle: bundle,
        bundleFirstUpload: bundleFirstUpload,
        generator: generator!,
        fullRestart: fullRestart,
        resetCompiler: resetCompiler,
        dillOutputPath: dillOutputPath,
        pathToReload: resetCompiler ? _kMainDillPath : _kIncrementalDillPath,
        invalidatedFiles: invalidatedFiles,
        packageConfig: packageConfig,
        trackWidgetCreation: buildInfo.trackWidgetCreation,
        shaderCompiler: developmentShaderCompiler,
      );
    } finally {
      devFSStatus.stop();
    }
    if (resetCompiler) {
      sendDdcCompileAnalytics(
        deprecatedJsInterop: buildInfo.deprecatedJsInterop,
        command: _kRunCommandName,
        succeeded: report.success,
        analytics: _analytics,
      );
    }
    _logger.printTrace('Synced ${getSizeAsPlatformMB(report.syncedBytes)}.');
    return report;
  }

  /// Rebuilds and reloads the browser page for cold web runs (profile, release,
  /// and Wasm), or invokes DWDS's registered `hotRestart` service method for
  /// debug JS runs (returning `false` when no browser client is connected).
  @override
  Future<bool?> performRestart({required ResidentRunner runner}) async {
    if (!usesHotRunner(hotMode: runner.hotMode)) {
      await _buildWeb(runner);
      final WipConnection? wipConnection = _wipConnection;
      if (wipConnection != null) {
        await wipConnection.sendCommand(_kPageReloadMethod, <String, Object>{
          _kIgnoreCacheParam: !buildInfo.isDebug,
        });
      } else {
        _logger.printStatus('Recompile complete. Page requires refresh.');
      }
      return true;
    }
    if (_attachingCompleter case final attaching?) {
      await attaching.future;
    }
    final FlutterVmService? service = vmService;
    if (service == null) {
      return false;
    }
    final String hotRestartMethod =
        _registeredMethodsForService[_kHotRestartMethod] ?? _kHotRestartMethod;
    try {
      await service.service.callMethod(hotRestartMethod);
    } on vmservice.RPCError catch (e) {
      // DWDS throws kIsolateCannotReload (or kServerError due to
      // https://github.com/dart-lang/sdk/issues/61757) when no browser
      // clients are connected during a hot restart.
      if (e.callingMethod == hotRestartMethod &&
          (e.code == vmservice.RPCErrorKind.kIsolateCannotReload.code ||
              e.code == vmservice.RPCErrorKind.kServerError.code)) {
        return false;
      }
      rethrow;
    }
    return true;
  }

  /// Reloads the web isolate via DWDS `reloadSources` without a `rootLibUri`,
  /// returning `null` when no browser client or isolate is connected.
  @override
  Future<List<Future<vmservice.ReloadReport>>?> reloadDeviceSources(
    String entryPath, {
    bool? pause = false,
  }) async {
    if (_attachingCompleter case final attaching?) {
      await attaching.future;
    }
    final FlutterVmService? service = vmService;
    if (service == null) {
      return null;
    }
    final vmservice.VM vm = await service.service.getVM();
    if (vm.isolates == null || vm.isolates!.isEmpty) {
      _logger.printTrace('No isolates available for hot reload');
      return null;
    }
    final vmservice.ReloadReport reloadReport;
    try {
      reloadReport = await service.service.reloadSources(vm.isolates!.first.id!);
    } on vmservice.RPCError catch (e) {
      if (e.callingMethod == _kHotReloadMethod &&
          e.code == vmservice.RPCErrorKind.kIsolateCannotReload.code) {
        return null;
      }
      rethrow;
    }
    return <Future<vmservice.ReloadReport>>[Future<vmservice.ReloadReport>.value(reloadReport)];
  }

  @override
  Future<int> runCold({required ColdRunner coldRunner, String? route}) async {
    await _prepareLaunch(
      applicationPackageFactory: coldRunner.applicationPackageFactory,
      target: coldRunner.target,
    );

    try {
      final Uri url = await _createAndStartWebDevFS(
        enableDwds: false,
        expressionCompiler: null,
        runner: coldRunner,
      );

      await _buildWeb(coldRunner);

      (devFS! as WebDevFS).markReady();
      return await _startBrowserAndConnectTab(
        debuggingOptions: coldRunner.debuggingOptions,
        route: route,
        target: coldRunner.target,
        url: url,
      );
    } on ToolExit {
      rethrow;
    } on Exception catch (error, stackTrace) {
      handleConnectionException(error, stackTrace);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _attachingCompleter?.complete();
    _attachingCompleter = null;
    final Future<void>? wipClose = _wipConnection?.close();
    _wipConnection = null;
    final Directory? entrypointDirectory = _generatedEntrypointDirectory;
    _generatedEntrypointDirectory = null;
    if (entrypointDirectory != null) {
      try {
        entrypointDirectory.deleteSync(recursive: true);
      } on FileSystemException {
        _logger.printTrace('Failed to clean up temp directory: ${entrypointDirectory.path}');
      }
    }
    await Future.wait(<Future<void>>[_cancelSubscriptions(), ?wipClose, super.dispose()]);
  }

  /// Cancels device log and VM Service subscriptions for both [dispose] and
  /// mid-attach disposal bailouts in [attachDeferredConnection].
  Future<void> _cancelSubscriptions() async {
    final Future<void>? serviceCancel = _serviceSub?.cancel();
    final Future<void>? resumeCancel = _resumeSub?.cancel();
    _serviceSub = null;
    _resumeSub = null;
    _registeredMethodsForService.clear();
    await Future.wait(<Future<void>>[stopEchoingDeviceLog(), ?serviceCancel, ?resumeCancel]);
  }

  void _onServiceEvent(vmservice.Event e) {
    if (e.kind == vmservice.EventKind.kServiceRegistered) {
      _registeredMethodsForService[e.service!] = e.method!;
    }
    if (e.kind == vmservice.EventKind.kServiceUnregistered) {
      _registeredMethodsForService.remove(e.service);
    }
  }

  Future<void> _prepareLaunch({
    required ApplicationPackageFactory applicationPackageFactory,
    required String target,
  }) async {
    final FlutterDeviceFactoryContext(:FileSystem fs, :Logger logger) = context;
    package = await applicationPackageFactory.getPackageForPlatform(
      TargetPlatform.web_javascript,
      buildInfo: buildInfo,
    );
    if (package == null) {
      logger.printStatus('This application is not configured to build on the web.');
      logger.printStatus('To add web support to a project, run `flutter create .`.');
    }
    logger.printStatus(
      'Launching ${getDisplayPath(target, fs)} '
      'on ${device!.displayName} in ${buildInfo.mode.friendlyName} mode...',
    );
  }

  Future<Uri> _createAndStartWebDevFS({
    required bool enableDwds,
    required ExpressionCompiler? expressionCompiler,
    required ResidentRunner runner,
  }) async {
    final DebuggingOptions debuggingOptions = runner.debuggingOptions;
    final WebDevServerConfig serverConfig =
        _webConfig.devServerConfig ?? const WebDevServerConfig();
    validatePort(serverConfig.port);

    developmentShaderCompiler.configureCompiler(TargetPlatform.web_javascript);

    devFS ??= WebDevFS(
      packagesFilePath: runner.packagesFilePath,
      urlTunneller: _urlTunneller,
      buildInfo: buildInfo,
      enableDwds: enableDwds,
      ddsConfig: DartDevelopmentServiceConfiguration(
        enable: debuggingOptions.enableDds,
        port: debuggingOptions.ddsPort,
        serveDevTools: debuggingOptions.enableDevTools,
        devToolsServerAddress: debuggingOptions.devToolsServerAddress,
      ),
      entrypoint: _fs.file(runner.mainPath).uri,
      expressionCompiler: expressionCompiler,
      chromiumLauncher: _chromiumLauncher,
      useLocalCanvasKit: buildInfo.useLocalCanvasKit,
      rootDirectory: _fs.directory(runner.projectRootPath),
      useDwdsWebSocketConnection: useDwdsWebSocketConnection,
      context: context,
      webConfig: _webConfig,
    );
    Uri url = await devFS!.create();
    if (serverConfig.https?.certKeyPath != null && serverConfig.https?.certPath != null) {
      url = url.replace(scheme: _kHttpsScheme);
    }
    return url;
  }

  Future<int> _startBrowserAndConnectTab({
    required DebuggingOptions debuggingOptions,
    required String? route,
    required String target,
    required Uri url,
  }) async {
    final Device targetDevice = device!;
    final LaunchResult result = await targetDevice.startApp(
      package,
      mainPath: target,
      route: route,
      debuggingOptions: debuggingOptions,
      platformArgs: <String, Object?>{..._platformArgs, _kUriArg: url.toString()},
    );
    if (!result.started) {
      _logger.printError('Error running application on ${targetDevice.displayName}.');
      return 1;
    }

    final ChromiumLauncher? launcher = _chromiumLauncher;
    if (launcher != null && _toolLaunchesChromium) {
      final Chromium chrome = await launcher.connectedInstance;
      final ChromeTab? chromeTab = await getChromeTabGuarded(
        chrome.chromeConnection,
        (ChromeTab chromeTab) => !chromeTab.url.startsWith(_kChromeExtensionPrefix),
        retryFor: const Duration(seconds: 5),
        onIoError: (Object error, StackTrace stackTrace) {
          _logger.printError(error.toString(), stackTrace: stackTrace);
        },
      );
      if (chromeTab == null) {
        throwToolExit('Failed to connect to Chrome instance.');
      }
      _wipConnection = await chromeTab.connect();
    }
    return 0;
  }

  // Keep this in sync with build_system/targets/web.dart.
  Future<Uri> _generateEntrypoint(Uri mainUri, PackageConfig packageConfig) async {
    final Directory? existingDirectory = _generatedEntrypointDirectory;
    if (existingDirectory != null) {
      return existingDirectory.childFile(_kWebEntrypointFileName).absolute.uri;
    }
    final FlutterDeviceFactoryContext(:Cache cache, :FileSystem fs, :Logger logger) = context;
    final Directory entrypointDirectory = fs.systemTempDirectory.createTempSync('flutter_tools.');
    _generatedEntrypointDirectory = entrypointDirectory;
    final File result = entrypointDirectory.childFile(_kWebEntrypointFileName);

    await injectBuildTimePluginFilesForWebPlatform(
      _flutterProject,
      destination: entrypointDirectory,
      logger: logger,
      templateRenderer: _templateRenderer,
    );

    Uri? importedEntrypoint = packageConfig.toPackageUriForWorkspace(mainUri);
    // Special handling for entrypoints that are not under lib, such as test scripts.
    if (importedEntrypoint == null) {
      final String parent = fs.file(mainUri).parent.path;
      generator!
        ..addFileSystemRoot(parent)
        ..addFileSystemRoot(fs.directory('test').absolute.path);
      importedEntrypoint = Uri(
        scheme: _kOrgDartlangAppScheme,
        host: '',
        path: '/${mainUri.pathSegments.last}',
      );
    }
    final LanguageVersion languageVersion = determineLanguageVersion(
      fs.file(mainUri),
      packageConfig[_flutterProject.manifest.appName],
      cache.flutterRoot,
    );

    final String entrypoint = main_dart.generateMainDartFile(
      importedEntrypoint.toString(),
      languageVersion: languageVersion,
      pluginRegistrantEntrypoint: _kWebPluginRegistrantFileName,
    );

    result.writeAsStringSync(entrypoint);
    return result.absolute.uri;
  }

  Future<void> _buildWeb(ResidentRunner runner) async {
    final WebCompilerConfig compilerConfig = _webConfig.useWasm
        ? WasmCompilerConfig(renderer: _webConfig.renderer)
        : JsCompilerConfig.run(
            nativeNullAssertions: _webConfig.nativeNullAssertions,
            renderer: _webConfig.renderer,
            deprecatedJsInterop: buildInfo.deprecatedJsInterop,
          );
    final webBuilder = WebBuilder(
      analytics: runner.analytics,
      buildSystem: runner.buildSystem,
      buildTargets: runner.buildTargets,
      featureFlags: runner.featureFlags,
      toolContext: context.toolContext,
    );
    await webBuilder.buildWeb(
      _flutterProject,
      runner.target,
      buildInfo,
      compilerConfigs: <WebCompilerConfig>[compilerConfig],
      webDefines: _webConfig.webDefines,
    );
  }
}

Uri _httpUriFromWebsocketUri(Uri websocketUri) {
  String path = websocketUri.path;
  if (path.endsWith(WebFlutterDevice._kWsPathSuffix)) {
    path = path.substring(0, path.length - WebFlutterDevice._kWsPathSuffix.length);
  }
  return websocketUri.replace(scheme: WebFlutterDevice._kHttpScheme, path: path);
}
