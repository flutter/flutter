// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dtd/dtd.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config_types.dart';
import 'package:process/process.dart';
import 'package:uuid/uuid.dart';

import '../artifacts.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/utils.dart';
import '../convert.dart';
import '../dart/analysis.dart';
import '../dart/package_map.dart';
import '../project.dart';
import 'analytics.dart';
import 'dtd_types.dart';
import 'persistent_preferences.dart';
import 'utils.dart';

typedef DtdService = (String, DTDServiceCallback);

/// Provides services, streams, and RPC invocations to interact with the Widget Preview Scaffold.
class WidgetPreviewDtdServices {
  WidgetPreviewDtdServices({
    required this.addUuidToServiceName,
    required this.dtdLauncher,
    required this.fs,
    required this.logger,
    required this.lspPreviewsProvider,
    required this.onHotRestartPreviewerRequest,
    required this.onSyncPreviews,
    required this.previewAnalytics,
    required this.project,
    required this.projectRootPath,
    required this.shutdownHooks,
    required this.webPreviewUriProvider,
    @visibleForTesting this._dtd,
    Future<DartToolingDaemon> Function(Uri dtdWsUri)? dtdConnector,
    this.onActivity,
    this.onShutdownRequest,
    this.registerServices = true,
  }) : _connectToDtd = dtdConnector ?? DartToolingDaemon.connect {
    shutdownHooks.addShutdownHook(dispose);
  }

  /// Closes the DTD connection and terminates any launched DTD process.
  Future<void> dispose() async {
    final DartToolingDaemon? dtd = _dtd;
    _dtd = null;
    _dtdUri = null;
    try {
      await dtd?.close();
    } finally {
      await dtdLauncher.dispose();
    }
  }

  /// The name of the widget preview service, without a UUID.
  static const kWidgetPreviewServiceRoot = 'widget-preview';

  /// The actual name of the registered widget preview service.
  late final String widgetPreviewService = _withUuid(kWidgetPreviewServiceRoot);

  /// The name of the widget preview scaffold service, without a UUID.
  static const kWidgetPreviewScaffoldServiceRoot = 'PreviewScaffold';

  /// The actual name of the registered widget preview scaffold service.
  late final String widgetPreviewScaffoldService = _withUuid(kWidgetPreviewScaffoldServiceRoot);

  /// The name of the widget preview stream, without a UUID.
  static const kWidgetPreviewScaffoldStreamRoot = 'WidgetPreviewScaffold';

  /// The actual name of the widget preview stream.
  late final String widgetPreviewScaffoldStream = _withUuid(kWidgetPreviewScaffoldStreamRoot);

  /// The unique identifier added to registered service and stream names if [addUuidToServiceName]
  /// is true.
  late final String serviceUuid = const Uuid().v4();

  /// Adds a unique identifier to the service and stream registered by the widget previewer to
  /// avoid conflicts with other widget previewer instances connected to DTD.
  ///
  /// If false, no UUID is added to the registered service and stream names.
  final bool addUuidToServiceName;

  /// The name of the language server protocol stream written to by the analysis server.
  static const kLspStream = 'Lsp';

  /// The event kind posted to [kLspStream] once all LSP services have been registered with DTD.
  @visibleForTesting
  static const kLspInitializedEvent = 'initialized';

  @visibleForTesting
  static const kGetFlutterWidgetPreviewsMethod = 'dart/workspace/getFlutterWidgetPreviews';

  @visibleForTesting
  static const kGetFlutterWidgetPreviewsForFileMethod =
      'dart/textDocument/getFlutterWidgetPreviews';

  @visibleForTesting
  static const kWorkspaceAnalysisCompleteMethod = 'dart/workspace/analysis/complete';

  /// The set of LSP service methods required by the widget previewer.
  @visibleForTesting
  static const kRequiredLspServices = <String>{
    kGetFlutterWidgetPreviewsMethod,
    kGetFlutterWidgetPreviewsForFileMethod,
    kWorkspaceAnalysisCompleteMethod,
  };

  /// RPC method invoked to gracefully shut down a running widget preview daemon.
  static const kShutdown = 'shutdown';
  // WARNING: Keep these constants and services in sync with those defined in the widget preview
  // scaffold's dtd_services.dart.
  //
  // START KEEP SYNCED

  static const kIsWindows = 'isWindows';
  static const kHotRestartPreviewer = 'hotRestartPreviewer';
  static const kResolveUri = 'resolveUri';
  static const kSetPreference = 'setPreference';
  static const kGetPreference = 'getPreference';
  static const kGetDevToolsUri = 'getDevToolsUri';
  static const kGetServiceInfo = 'getServiceInfo';
  static const kSyncPreviews = 'syncPreviews';
  static const kListPreviews = 'listPreviews';
  static const kGetPreviews = 'getPreviews';
  static const kCapturePreview = 'capturePreview';

  static const kWidgetPreviewConnectedEvent = 'Connected';
  static const kPreviewReloadedEvent = 'PreviewReloaded';
  static const kFullRestart = 'fullRestart';
  static const kFileUri = 'fileUri';

  /// Error code for [RpcException] thrown when a requested preview ID or name
  /// does not match any registered preview.
  static const kPreviewNotFoundErrorCode = 101;

  /// Error code for [RpcException] thrown when a shorthand preview name
  /// matches more than one registered preview.
  static const kAmbiguousPreviewNameErrorCode = 102;

  /// Error code for [RpcException] thrown when preview capture is unavailable
  /// (for example when the scaffold is not mounted or disposed).
  static const kCaptureUnavailableErrorCode = 103;

  /// Error code for [RpcException] thrown when waiting for a staged preview
  /// frame to render times out.
  static const kCaptureTimeoutErrorCode = 104;

  /// Error code for RpcException thrown when attempting to load a key from
  /// persistent preferences that doesn't have an entry.
  static const kNoValueForKey = 200;

  /// The list of DTD service methods registered by the tool.
  late final services = <DtdService>[
    _withActivity(kHotRestartPreviewer, _hotRestart),
    _withActivity(kIsWindows, _isWindows),
    _withActivity(kResolveUri, _resolveUri),
    _withActivity(kSetPreference, _setPreference),
    _withActivity(kGetPreference, _getPreference),
    _withActivity(kGetDevToolsUri, _getDevToolsUri),
    _withActivity(kGetServiceInfo, _getServiceInfo),
    _withActivity(kSyncPreviews, _syncPreviews),
    _withActivity(kListPreviews, _listPreviews),
    (kShutdown, _shutdown),
  ];

  // END KEEP SYNCED

  DtdService _withActivity(String method, DTDServiceCallback callback) => (
    method,
    (Parameters params) {
      onActivity?.call();
      return callback(params);
    },
  );

  static const kSync = 'sync';
  static const kTimeoutMs = 'timeoutMs';
  static const kDefaultSyncTimeoutMs = 30_000;
  static const _kDefaultPreviewGroup = 'Default';
  static const _kInvalidPreviewsGroup = 'Invalid Previews';

  @visibleForTesting
  late final preferences = PersistentPreferences(fs: fs);

  final WidgetPreviewAnalytics previewAnalytics;
  final FileSystem fs;
  final Logger logger;
  final ShutdownHooks shutdownHooks;
  final DtdLauncher dtdLauncher;

  /// Invoked when the [kHotRestartPreviewer] service method is invoked by the widget preview
  /// scaffold.
  final VoidCallback onHotRestartPreviewerRequest;

  /// Invoked when any widget preview DTD RPC method runs so idle timers reset.
  final VoidCallback? onActivity;

  /// Invoked when the [kShutdown] service method is invoked.
  final VoidCallback? onShutdownRequest;

  /// Invoked when the [kSyncPreviews] service method is invoked.
  final Future<SyncPreviewsResponse> Function({required Duration timeout}) onSyncPreviews;

  /// Provides the most recently discovered LSP workspace previews for fallback
  /// when the scaffold is disconnected or failed compilation.
  final FlutterWidgetPreviews? Function() lspPreviewsProvider;

  /// Returns the URI of the running web preview application, if available.
  final Uri? Function() webPreviewUriProvider;

  /// Absolute path to the root directory of the previewed Flutter project.
  final String projectRootPath;

  /// The widget_preview_scaffold project.
  final FlutterProject project;

  /// Whether the widget preview scaffold has connected to DTD.
  bool get scaffoldConnected => _scaffoldConnected;
  bool _scaffoldConnected = false;
  Completer<void>? _scaffoldConnectedCompleter;

  /// Resets [scaffoldConnected] to `false` before a full restart so callers
  /// awaiting [waitForScaffoldConnected] wait for the fresh connection event.
  void markScaffoldDisconnected() {
    _scaffoldConnected = false;
  }

  /// Marks [scaffoldConnected] as `true` and completes any pending
  /// [waitForScaffoldConnected] futures.
  void markScaffoldConnected() {
    _scaffoldConnected = true;
    if (_scaffoldConnectedCompleter case final Completer<void> completer
        when !completer.isCompleted) {
      completer.complete();
    }
    _scaffoldConnectedCompleter = null;
  }

  /// Posts [kPreviewReloadedEvent] on [widgetPreviewScaffoldStream] once a
  /// reload or hot restart succeeds.
  Future<void> postPreviewReloaded({required bool fullRestart}) async {
    final DartToolingDaemon? dtd = _dtd;
    if (dtd == null) {
      return;
    }
    try {
      await dtd.postEvent(widgetPreviewScaffoldStream, kPreviewReloadedEvent, <String, Object?>{
        kFullRestart: fullRestart,
      });
    } on Object catch (e) {
      // package:dtd throws StateError when the underlying JSON-RPC peer has already closed.
      if (e is! RpcException && e is! StateError) {
        rethrow;
      }
      logger.printTrace('Failed to post $kPreviewReloadedEvent event: $e');
    }
  }

  /// Waits until the widget preview scaffold has posted
  /// [kWidgetPreviewConnectedEvent] on [widgetPreviewScaffoldStream].
  Future<void> waitForScaffoldConnected({required Duration timeout}) async {
    if (_scaffoldConnected) {
      return;
    }
    final Completer<void> completer = _scaffoldConnectedCompleter ??= Completer<void>();
    await completer.future.timeout(timeout);
  }

  PackageConfig? _packageConfig;

  DartToolingDaemon? _dtd;
  final Future<DartToolingDaemon> Function(Uri dtdWsUri) _connectToDtd;

  /// Whether [connect] registers the widget preview DTD services and stream subscriptions.
  final bool registerServices;

  @visibleForTesting
  Future<Uri> get devToolsServerAddress => _devToolsServerAddress.future;
  final _devToolsServerAddress = Completer<Uri>();

  /// The [Uri] pointing to the currently connected DTD instance.
  ///
  /// Returns `null` if there is no DTD connection.
  Uri? get dtdUri => _dtdUri;
  Uri? _dtdUri;

  bool _allLspServicesRegistered = false;

  /// Starts DTD in a child process before invoking [connect] with a [Uri] pointing to the new
  /// DTD instance.
  Future<void> launchAndConnect({required AnalysisServer analysisServer}) async {
    final Uri dtdUri = await dtdLauncher.launch();
    logger.printTrace('Connecting to DTD');
    await analysisServer.connectToDtd(dtdUri: dtdUri);
    logger.printTrace('Connected to DTD');
    // Connect to the new DTD instance.
    await connect(dtdWsUri: dtdUri);
  }

  /// Connects to an existing DTD instance and registers any relevant services
  /// unless service registration was disabled in the constructor.
  Future<void> connect({required Uri dtdWsUri}) async {
    final DartToolingDaemon? previousDtd = _dtd;
    _dtd = null;
    _dtdUri = null;
    await previousDtd?.close();
    _dtd = await _connectToDtd(dtdWsUri);
    _dtdUri = dtdWsUri;

    _allLspServicesRegistered = false;
    final RegisteredServicesResponse registeredServices = await _dtd!.getRegisteredServices();
    _allLspServicesRegistered = _areRequiredLspServicesRegistered(registeredServices);

    if (registerServices) {
      await _registerServices();
      logger.printTrace('Connected to DTD and registered services.');
    } else {
      logger.printTrace('Connected to DTD.');
    }
  }

  Future<FlutterWidgetPreviews> getFlutterWidgetPreviews() async {
    final DTDResponse result = await _callLspService(kGetFlutterWidgetPreviewsMethod);
    return FlutterWidgetPreviews.fromJson(result.result['result']! as Map<String, Object?>);
  }

  Future<FlutterWidgetPreviews> getFlutterWidgetPreviewsForFile({required String filePath}) async {
    final DTDResponse result = await _callLspService(
      kGetFlutterWidgetPreviewsForFileMethod,
      params: <String, Object?>{'uri': Uri.file(filePath).toString()},
    );
    return FlutterWidgetPreviews.fromJson(result.result['result']! as Map<String, Object?>);
  }

  /// Returns a [Future] that completes when the analysis server connected to DTD
  /// has completed any in-progress initialization or analysis.
  ///
  /// This method will wait for [delay] before calling the server. If not
  /// provided, defaults to 100ms.
  Future<void> waitForAnalysis({Duration delay = const Duration(milliseconds: 100)}) async {
    await _waitForLspService();
    await Future<void>.delayed(delay);
    await _callLspService(kWorkspaceAnalysisCompleteMethod);
  }

  Future<DTDResponse> _callLspService(String methodName, {Map<String, Object?>? params}) async {
    await _waitForLspService();
    return _dtd!.call(kLspStream, methodName, params: params);
  }

  Future<void>? _waitForLspServiceFuture;

  Future<void> _waitForLspService() async {
    if (_allLspServicesRegistered) {
      return;
    }
    final Future<void>? future = _waitForLspServiceFuture;
    if (future != null) {
      return future;
    }
    _waitForLspServiceFuture = _waitForLspServiceHelper();
    try {
      await _waitForLspServiceFuture;
    } finally {
      _waitForLspServiceFuture = null;
    }
  }

  bool _areRequiredLspServicesRegistered(RegisteredServicesResponse registeredServices) {
    return registeredServices.clientServices.any(
      (service) =>
          service.name == kLspStream && kRequiredLspServices.every(service.methods.containsKey),
    );
  }

  Future<void> _waitForLspServiceHelper() async {
    final lspInitializedCompleter = Completer<void>();

    final StreamSubscription<DTDEvent> lspSubscription = _dtd!.onEvent(kLspStream).listen((
      DTDEvent event,
    ) {
      if (lspInitializedCompleter.isCompleted) {
        return;
      }
      if (event.kind == kLspInitializedEvent) {
        _allLspServicesRegistered = true;
        lspInitializedCompleter.complete();
      }
    });
    try {
      await _dtd!.safeStreamListen(kLspStream);
      final RegisteredServicesResponse registeredServices = await _dtd!.getRegisteredServices();
      if (_areRequiredLspServicesRegistered(registeredServices)) {
        _allLspServicesRegistered = true;
        if (!lspInitializedCompleter.isCompleted) {
          lspInitializedCompleter.complete();
        }
      } else {
        logger.printTrace('Waiting for analysis server to register Lsp service with DTD...');
        await lspInitializedCompleter.future.timeout(const Duration(seconds: 30));
      }
    } on TimeoutException {
      logger.printWarning('Timed out waiting for the Lsp service to be registered with DTD.');
      rethrow;
    } finally {
      await lspSubscription.cancel();
    }
  }

  /// Set the DevTools server URI to be used to embed the widget inspector within the
  /// widget previewer.
  ///
  /// This must be called, otherwise the widget previewer will hang waiting for a DevTools URI.
  void setDevToolsServerAddress({required Uri devToolsServerAddress, required Uri applicationUri}) {
    if (_devToolsServerAddress.isCompleted) {
      throw StateError('DevTools server address has already been set.');
    }
    _devToolsServerAddress.complete(
      devToolsServerAddress.replace(
        pathSegments: [
          ...devToolsServerAddress.pathSegments.whereNot((s) => s.isEmpty),
          'inspector',
        ],
        queryParameters: {
          ...devToolsServerAddress.queryParameters,
          'embedMode': 'one',
          'uri': applicationUri.toString(),
        },
      ),
    );
  }

  String _withUuid(String name) => addUuidToServiceName ? '$name-$serviceUuid' : name;

  Future<void> _registerServices() async {
    final DartToolingDaemon dtd = _dtd!;
    dtd.onEvent(widgetPreviewScaffoldStream).listen((DTDEvent event) {
      if (event.kind == kWidgetPreviewConnectedEvent) {
        markScaffoldConnected();
        previewAnalytics.reportPreviewerConnected();
      }
    });
    await Future.wait(<Future<void>>[
      dtd.safeStreamListen(widgetPreviewScaffoldStream),
      for (final (String method, DTDServiceCallback callback) in services)
        dtd
            .registerService(widgetPreviewService, method, callback)
            .then((_) => logger.printTrace('Registered DTD method: $method')),
    ]);
  }

  Future<Map<String, Object?>> _hotRestart(Parameters params) async {
    onHotRestartPreviewerRequest();
    return const Success().toJson();
  }

  Future<Map<String, Object?>> _isWindows(Parameters _) async {
    return BoolResponse(const LocalPlatform().isWindows).toJson();
  }

  Future<Map<String, Object?>> _resolveUri(Parameters params) async {
    _packageConfig ??= await loadPackageConfigWithLogging(project.packageConfig, logger: logger);
    final Uri? result = _packageConfig!.resolve(Uri.parse(params.asMap['uri'] as String));
    return StringResponse(result.toString()).toJson();
  }

  Future<Map<String, Object?>> _setPreference(Parameters params) async {
    final String key = params['key'].asString;
    final Object? value = params['value'].value;
    preferences[key] = value;
    return const Success().toJson();
  }

  Future<Map<String, Object?>> _getPreference(Parameters params) async {
    final String key = params['key'].asString;
    final Object? value = preferences[key];
    if (value == null) {
      throw RpcException(kNoValueForKey, 'No entry for $key in preferences.');
    }
    return switch (value) {
      final String s => StringResponse(s).toJson(),
      final bool b => BoolResponse(b).toJson(),
      _ => throw UnimplementedError('Unexpected preference value: ${value.runtimeType}'),
    };
  }

  Future<Map<String, Object?>> _getDevToolsUri(Parameters _) async {
    return StringResponse((await _devToolsServerAddress.future).toString()).toJson();
  }

  Future<Map<String, Object?>> _shutdown(Parameters _) async {
    onShutdownRequest?.call();
    return const Success().toJson();
  }

  Future<Map<String, Object?>> _getServiceInfo(Parameters _) async {
    final Uri? uri = webPreviewUriProvider();
    return PreviewServiceInfo(
      dtdUri: _dtdUri!.toString(),
      previewService: widgetPreviewService,
      projectRoot: projectRootPath,
      scaffoldConnected: scaffoldConnected,
      scaffoldService: widgetPreviewScaffoldService,
      scaffoldStream: widgetPreviewScaffoldStream,
      webPreviewUri: uri?.toString(),
    ).toJson();
  }

  static Parameter? _optionalParam(Parameters params, String key) =>
      params.value == null || params[key].valueOr(null) == null ? null : params[key];

  static int _parseTimeoutMs(Parameters params) {
    final int timeoutMs = _optionalParam(params, kTimeoutMs)?.asInt ?? kDefaultSyncTimeoutMs;
    if (timeoutMs < 0) {
      throw RpcException.invalidParams('$kTimeoutMs must be non-negative, got: $timeoutMs');
    }
    return timeoutMs;
  }

  Future<Map<String, Object?>> _syncPreviews(Parameters params) async {
    final int timeoutMs = _parseTimeoutMs(params);
    return (await onSyncPreviews(timeout: Duration(milliseconds: timeoutMs))).toJson();
  }

  Future<Map<String, Object?>> _listPreviews(Parameters params) async {
    final String? fileUri = _optionalParam(params, kFileUri)?.asString;
    final bool sync = _optionalParam(params, kSync)?.asBool ?? true;
    final int timeoutMs = _parseTimeoutMs(params);
    final SyncPreviewsResponse? syncResponse = sync
        ? await onSyncPreviews(timeout: Duration(milliseconds: timeoutMs))
        : null;

    final bool canQueryScaffold =
        (syncResponse == null || syncResponse.compileSuccess) && scaffoldConnected && _dtd != null;
    if (canQueryScaffold) {
      String? normalizedFileUri = (fileUri != null && fileUri.isNotEmpty) ? fileUri : null;
      if (normalizedFileUri != null) {
        final String? rawPath = _tryExtractFilePath(normalizedFileUri);
        if (rawPath != null) {
          normalizedFileUri = fs.path.toUri(resolveSymlinksAndCanonicalize(fs, rawPath)).toString();
        }
      }
      try {
        final DTDResponse response = await _dtd!.call(
          widgetPreviewScaffoldService,
          kGetPreviews,
          params: <String, Object?>{kFileUri: ?normalizedFileUri},
        );
        return PreviewListResponse.fromDTDResponse(response).toJson();
      } on RpcException catch (e) {
        if (e.code != RpcErrorCodes.kMethodNotFound &&
            e.code != RpcErrorCodes.kServiceDisappeared) {
          rethrow;
        }
      }
    }

    final FlutterWidgetPreviews? lspPreviews = lspPreviewsProvider();
    if (lspPreviews == null) {
      return const PreviewListResponse(previews: <PreviewEntry>[]).toJson();
    }
    return PreviewListResponse(previews: buildFallbackPreviewEntries(lspPreviews, fileUri: fileUri))
        .toJson();
  }

  /// Builds [PreviewEntry] metadata from LSP workspace preview declarations,
  /// optionally filtered to [fileUri].
  List<PreviewEntry> buildFallbackPreviewEntries(
    FlutterWidgetPreviews lspPreviews, {
    String? fileUri,
  }) {
    final List<FlutterWidgetPreviewDetails> sortedPreviews = lspPreviews.previews.toList()
      ..sort(
        (FlutterWidgetPreviewDetails a, FlutterWidgetPreviewDetails b) =>
            a.scriptUri.toString().compareTo(b.scriptUri.toString()),
      );
    final entries = <PreviewEntry>[];
    for (final details in sortedPreviews) {
      final String? packageName = details.packageName;
      if (packageName == null) {
        continue;
      }
      final libraryUri = details.libraryUri.toString();
      final scriptUri = details.scriptUri.toString();
      if (fileUri != null &&
          fileUri.isNotEmpty &&
          !_matchesPreviewFileUri(fileUri: fileUri, libraryUri: libraryUri, scriptUri: scriptUri)) {
        continue;
      }
      final bool hasError = details.hasError || details.dependencyHasErrors;
      final String? errorMessage = hasError
          ? (details.dependencyHasErrors
                ? 'Dependency of $libraryUri has errors!'
                : '$libraryUri has errors!')
          : null;
      entries.add(
        PreviewEntry(
          column: details.position.character,
          errorMessage: errorMessage,
          functionName: details.functionName,
          group: hasError ? _kInvalidPreviewsGroup : _kDefaultPreviewGroup,
          hasError: hasError,
          id: '$libraryUri::${details.functionName}',
          libraryUri: libraryUri,
          line: details.position.line,
          packageName: packageName,
          scriptUri: scriptUri,
        ),
      );
    }
    return entries;
  }

  bool _matchesPreviewFileUri({
    required String fileUri,
    required String libraryUri,
    required String scriptUri,
  }) {
    if (libraryUri == fileUri || scriptUri == fileUri) {
      return true;
    }
    final String? scriptPath = _tryExtractFilePath(scriptUri);
    final String? filterPath = _tryExtractFilePath(fileUri);
    return scriptPath != null &&
        filterPath != null &&
        fs.path.equals(
          resolveSymlinksAndCanonicalize(fs, scriptPath),
          resolveSymlinksAndCanonicalize(fs, filterPath),
        );
  }

  String? _tryExtractFilePath(String uriOrPath) {
    final Uri? parsed = Uri.tryParse(uriOrPath);
    if (parsed != null && parsed.isScheme('file')) {
      return fs.path.fromUri(parsed);
    }
    if (!uriOrPath.startsWith('package:') && !uriOrPath.startsWith('dart:')) {
      return uriOrPath;
    }
    return null;
  }
}

/// Manages the lifecycle of a Dart Tooling Daemon (DTD) instance.
class DtdLauncher {
  DtdLauncher({required this.logger, required this.artifacts, required this.processManager});

  /// Starts a new DTD instance and returns the web socket URI it's available on.
  Future<Uri> launch() async {
    if (_dtdProcess != null) {
      throw StateError('Attempted to launch DTD twice.');
    }

    // Start DTD.
    _dtdProcess = await processManager.start(<Object>[
      artifacts.getArtifactPath(Artifact.engineDartBinary),
      'tooling-daemon',
      '--machine',
    ]);

    // Wait for the DTD connection information.
    final dtdUri = Completer<Uri>();
    late final StreamSubscription<String> sub;
    sub = _dtdProcess!.stdout.transformWithCallSite(utf8.decoder).listen((String data) async {
      await sub.cancel();
      final jsonData = json.decode(data) as Map<String, Object?>;
      if (jsonData case {'tooling_daemon_details': {'uri': final String dtdUriString}}) {
        dtdUri.complete(Uri.parse(dtdUriString));
      } else {
        throwToolExit('Unable to start the Dart Tooling Daemon.');
      }
    });
    return dtdUri.future;
  }

  /// Kills the spawned DTD instance.
  Future<void> dispose() async {
    _dtdProcess?.kill();
    _dtdProcess = null;
  }

  final Logger logger;
  final Artifacts artifacts;
  final ProcessManager processManager;

  Process? _dtdProcess;
}

extension on DartToolingDaemon {
  /// A [streamListen] implementation that ignores already subscribed exceptions.
  Future<void> safeStreamListen(String streamId) async {
    try {
      await streamListen(streamId);
    } on RpcException catch (e) {
      if (e.code != RpcErrorCodes.kStreamAlreadySubscribed) {
        rethrow;
      }
    }
  }
}
