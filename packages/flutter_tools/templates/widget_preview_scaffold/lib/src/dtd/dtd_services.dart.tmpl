// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Brightness;

import 'package:dtd/dtd.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_cleanup_stub.dart'
    if (dart.library.js_interop) 'package:widget_preview_scaffold/src/dtd/dtd_cleanup_web.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_connection_info.dart';
import 'package:widget_preview_scaffold/src/dtd/editor_service.dart';
import 'package:widget_preview_scaffold/src/dtd/utils.dart';
import 'package:widget_preview_scaffold/src/utils/url/url.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';

/// Provides services, streams, and RPC invocations to interact with Flutter developer tooling.
class WidgetPreviewScaffoldDtdServices with DtdEditorService {
  WidgetPreviewScaffoldDtdServices({
    this.onInPlaceHotReload,
    @visibleForTesting this.onRegistrationRetry,
  });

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

  // END KEEP SYNCED

  static const kBrightness = 'brightness';
  static const kHeight = 'height';
  static const kIncludeImage = 'includeImage';
  static const kPixelRatio = 'pixelRatio';
  static const kPreviewId = 'previewId';
  static const kPumpMs = 'pumpMs';
  static const kTextScaleFactor = 'textScaleFactor';
  static const kWidth = 'width';

  static const _kServiceRegistrationMaxAttempts = 20;
  static const _kServiceRegistrationRetryDelay = Duration(milliseconds: 50);
  static const _kMaxReconnectDelaySeconds = 10;
  static const _kMaxReconnectExponent = 4;

  /// Callback invoked when [kGetPreviews] is requested over DTD.
  PreviewListResponse Function({String? fileUri})? onGetPreviews;

  /// Callback invoked when [kCapturePreview] is requested over DTD.
  Future<CapturePreviewResponse> Function(PreviewCaptureRequest request)?
  onCapturePreview;

  /// Test hook invoked before each [RpcErrorCodes.kServiceAlreadyRegistered] retry delay.
  @visibleForTesting
  final void Function()? onRegistrationRetry;

  /// Callback invoked after changed DDC modules have been hot-reloaded in-place
  /// in viewer-only mode.
  FutureOr<void> Function()? onInPlaceHotReload;

  StreamSubscription<DTDEvent>? _scaffoldStreamSubscription;
  Future<void>? _activeViewerReload;
  Uri? _viewerDtdWsUri;
  int? _liveRevision;
  Timer? _reconnectTimer;
  var _reconnectAttempt = 0;
  var _connectingViewer = false;
  var _disposed = false;
  var _editorServiceInitialized = false;
  var _needsViewerCatchUp = false;

  /// Connects to the Dart Tooling Daemon (DTD) specified by the Flutter tool.
  ///
  /// When [readOnly] is `true` (or the current URL fragment sets `embed=1`), the
  /// scaffold connects as a viewer-only client without registering scaffold RPCs
  /// or posting [kWidgetPreviewConnectedEvent], and reloads in-place (falling
  /// back to a page reload) when [kPreviewReloadedEvent] arrives on
  /// [kWidgetPreviewScaffoldStream].
  Future<void> connect({Uri? dtdUri, bool readOnly = false}) async {
    if (_disposed) {
      return;
    }
    final EmbedPreviewParams embedParams = EmbedPreviewParams.fromCurrentUrl();
    final bool isViewerOnly = readOnly || embedParams.isEmbed;
    final Uri? proxyUri = embedParams.isEmbed
        ? embedParams.resolveDtdProxyUri(getBaseUri())
        : null;
    final Uri dtdWsUri = dtdUri ?? proxyUri ?? Uri.parse(kWidgetPreviewDtdUri);
    if (isViewerOnly) {
      if (dtdWsUri.toString().isEmpty) {
        return;
      }
      await _connectViewer(dtdWsUri);
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final DartToolingDaemon? previousDtd = _dtd;
    _dtd = null;
    await previousDtd?.close();
    if (_disposed) {
      return;
    }
    // On web, DDC hot restart resets Dart statics without closing the previous
    // isolate's browser WebSocket, leaving the scaffold service registered on
    // DTD. Close any stale browser connection before opening a new one.
    closeStaleDtdConnection();
    final DartToolingDaemon connectedDtd = await DartToolingDaemon.connect(
      dtdWsUri,
    );
    if (_disposed) {
      await connectedDtd.close();
      return;
    }
    _dtd = connectedDtd;
    registerDtdConnectionCleanup(() {
      unawaited(connectedDtd.close());
    });
    await _determineIfWindows();
    if (_disposed) {
      return;
    }
    // Hot restarts triggered by the fallback in
    // https://github.com/flutter/flutter/pull/198254 reset Dart statics without
    // closing the previous isolate's browser WebSocket, and DTD unregisters its
    // services asynchronously inside the DTD server after closeStaleDtdConnection()
    // closes that WebSocket; retry briefly when racing that server-side
    // teardown, which the scaffold cannot await directly.
    var registeredScaffoldService = false;
    for (
      var attempt = 1;
      attempt <= _kServiceRegistrationMaxAttempts;
      attempt++
    ) {
      if (_disposed) {
        return;
      }
      try {
        await connectedDtd.registerService(
          kWidgetPreviewScaffoldService,
          kGetPreviews,
          _getPreviews,
        );
        registeredScaffoldService = true;
        break;
      } on RpcException catch (e) {
        if (_disposed) {
          return;
        }
        if (e.code != RpcErrorCodes.kServiceAlreadyRegistered) {
          rethrow;
        }
        if (attempt == _kServiceRegistrationMaxAttempts) {
          // Another live scaffold (for example a second browser tab) holds
          // the service; leave ownership with it and continue initializing.
          break;
        }
        onRegistrationRetry?.call();
        await Future<void>.delayed(_kServiceRegistrationRetryDelay);
      }
    }
    if (_disposed) {
      return;
    }
    if (registeredScaffoldService) {
      await connectedDtd.registerService(
        kWidgetPreviewScaffoldService,
        kCapturePreview,
        _capturePreview,
      );
      if (_disposed) {
        return;
      }
      unawaited(
        connectedDtd.postEvent(
          kWidgetPreviewScaffoldStream,
          kWidgetPreviewConnectedEvent,
          const <String, Object?>{},
        ),
      );
    }
    _editorServiceInitialized = true;
    await initializeEditorService(this);
  }

  /// Reconnects the viewer-only DTD socket if disconnected and catches up to
  /// the latest live server revision in-place (falling back to a full page
  /// reload if the daemon restarted or in-place reload fails).
  Future<void> syncViewerReload() async {
    if (_disposed) {
      return;
    }
    _liveRevision ??= initialLiveRevision;
    if (_viewerDtdWsUri case final Uri dtdWsUri
        when !_connectingViewer && (_dtd?.isClosed ?? true)) {
      _reconnectAttempt = 0;
      _needsViewerCatchUp = false;
      unawaited(_connectViewer(dtdWsUri));
    }
    await _enqueueViewerReload(fullRestart: false, onlyIfChanged: true);
  }

  Future<void> _connectViewer(Uri dtdWsUri) async {
    _viewerDtdWsUri = dtdWsUri;
    if (_disposed || _connectingViewer) {
      return;
    }
    _connectingViewer = true;
    try {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      final DartToolingDaemon? previousDtd = _dtd;
      _dtd = null;
      await previousDtd?.close();
      if (_disposed) {
        return;
      }
      _liveRevision ??= initialLiveRevision;
      final DartToolingDaemon connectedDtd;
      try {
        connectedDtd = await DartToolingDaemon.connect(dtdWsUri);
      } on Exception {
        if (!_disposed) {
          _scheduleViewerReconnect(dtdWsUri);
        }
        return;
      }
      if (_disposed) {
        await connectedDtd.close();
        return;
      }
      _dtd = connectedDtd;
      Object? subscribeError;
      try {
        await _subscribeToScaffoldReloadEvents(connectedDtd);
      } on Exception catch (e) {
        subscribeError = e;
      } on StateError catch (e) {
        subscribeError = e;
      }
      if (subscribeError != null) {
        if (identical(_dtd, connectedDtd)) {
          _dtd = null;
        }
        await connectedDtd.close();
        if (_disposed) {
          return;
        }
        if (subscribeError case RpcException(
          code: RpcErrorCodes.kMethodNotFound,
        )) {
          // The server rejected our compiled scaffold stream UUID, which
          // indicates the preview daemon restarted with a new stream ID.
          reloadWindow();
          return;
        }
        _scheduleViewerReconnect(dtdWsUri);
        return;
      }
      if (_disposed) {
        return;
      }
      _reconnectAttempt = 0;
      final bool shouldCatchUp = _needsViewerCatchUp;
      _needsViewerCatchUp = false;
      unawaited(_watchViewerConnection(connectedDtd, dtdWsUri));
      if (shouldCatchUp) {
        unawaited(
          _enqueueViewerReload(fullRestart: false, onlyIfChanged: true),
        );
      }
    } finally {
      _connectingViewer = false;
    }
  }

  Future<void> _watchViewerConnection(
    DartToolingDaemon connectedDtd,
    Uri dtdWsUri,
  ) async {
    try {
      await connectedDtd.done;
    } on Object {
      // Fall through to schedule reconnect if this socket is still active.
    }
    if (!_disposed && identical(_dtd, connectedDtd)) {
      _scheduleViewerReconnect(dtdWsUri);
    }
  }

  /// Whether a viewer-only reconnect timer is currently scheduled.
  @visibleForTesting
  bool get hasScheduledReconnect => _reconnectTimer != null;

  void _scheduleViewerReconnect(Uri dtdWsUri) {
    if (_disposed || _reconnectTimer != null) {
      return;
    }
    _needsViewerCatchUp = true;
    final int delaySeconds = math.min(
      1 << _reconnectAttempt,
      _kMaxReconnectDelaySeconds,
    );
    _reconnectAttempt = math.min(_reconnectAttempt + 1, _kMaxReconnectExponent);
    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
      _reconnectTimer = null;
      if (_disposed) {
        return;
      }
      await _connectViewer(dtdWsUri);
    });
  }

  Future<void> _subscribeToScaffoldReloadEvents(
    DartToolingDaemon connectedDtd,
  ) async {
    await _scaffoldStreamSubscription?.cancel();
    _scaffoldStreamSubscription = null;
    if (_disposed || !identical(_dtd, connectedDtd)) {
      return;
    }
    _scaffoldStreamSubscription = connectedDtd
        .onEvent(kWidgetPreviewScaffoldStream)
        .listen((DTDEvent event) {
          if (event.kind == kPreviewReloadedEvent) {
            unawaited(
              _enqueueViewerReload(
                fullRestart: event.data[kFullRestart] == true,
              ),
            );
          }
        });
    await connectedDtd.safeStreamListen(kWidgetPreviewScaffoldStream);
  }

  Future<void> _enqueueViewerReload({
    required bool fullRestart,
    bool onlyIfChanged = false,
  }) {
    final Future<void> previous = _activeViewerReload ?? Future<void>.value();
    final Future<void> current = () async {
      try {
        await previous;
      } on Object {
        // Continue processing newer reload events even if a prior reload failed.
      }
      if (_disposed) {
        return;
      }
      await _handleViewerReloadEvent(
        fullRestart: fullRestart,
        onlyIfChanged: onlyIfChanged,
      );
    }();
    _activeViewerReload = current;
    return current;
  }

  Future<void> _handleViewerReloadEvent({
    required bool fullRestart,
    bool onlyIfChanged = false,
  }) async {
    final int? sinceRevision = _liveRevision;
    if (onlyIfChanged && sinceRevision == null) {
      return;
    }
    if (!fullRestart && sinceRevision != null) {
      final int? nextRevision = await hotReloadLiveModules(
        expectedScaffoldStream: kWidgetPreviewScaffoldStream,
        sinceRevision: sinceRevision,
      );
      if (_disposed) {
        return;
      }
      if (nextRevision != null) {
        _liveRevision = nextRevision;
        if (!onlyIfChanged || nextRevision > sinceRevision) {
          await onInPlaceHotReload?.call();
        }
        return;
      }
    }
    if (_disposed) {
      return;
    }
    reloadWindow();
  }

  static bool _hasParam(Parameters params, String key) =>
      params.value != null && params[key].valueOr(null) != null;

  Future<Map<String, Object?>> _getPreviews(Parameters params) async {
    final String? fileUri = _hasParam(params, kFileUri)
        ? params[kFileUri].asString
        : null;
    final PreviewListResponse response =
        onGetPreviews?.call(fileUri: fileUri) ?? PreviewListResponse.empty;
    return response.toJson();
  }

  Future<Map<String, Object?>> _capturePreview(Parameters params) async {
    if (!_hasParam(params, kPreviewId)) {
      throw RpcException.invalidParams(
        'Missing required parameter "$kPreviewId".',
      );
    }
    final Brightness? brightness = !_hasParam(params, kBrightness)
        ? null
        : switch (params[kBrightness].asString) {
            'light' => Brightness.light,
            'dark' => Brightness.dark,
            final String other => throw RpcException.invalidParams(
              'Parameter "$kBrightness" must be "light" or "dark", got: "$other".',
            ),
          };
    final int? pumpMs = _hasParam(params, kPumpMs)
        ? params[kPumpMs].asInt
        : null;
    if (pumpMs != null && pumpMs < 0) {
      throw RpcException.invalidParams(
        'Parameter "$kPumpMs" must be a non-negative integer, got: $pumpMs.',
      );
    }
    final request = PreviewCaptureRequest(
      brightness: brightness,
      height: _optionalPositiveDouble(params, kHeight),
      includeImage:
          !_hasParam(params, kIncludeImage) || params[kIncludeImage].asBool,
      pixelRatio:
          _optionalPositiveDouble(params, kPixelRatio) ??
          PreviewCaptureRequest.kDefaultPixelRatio,
      previewId: params[kPreviewId].asString,
      pumpMs: pumpMs,
      textScaleFactor: _optionalPositiveDouble(params, kTextScaleFactor),
      width: _optionalPositiveDouble(params, kWidth),
    );
    final Future<CapturePreviewResponse> Function(PreviewCaptureRequest)?
    captureCallback = onCapturePreview;
    if (captureCallback == null) {
      throw RpcException(
        kCaptureUnavailableErrorCode,
        'Preview capture is not currently available.',
      );
    }
    final CapturePreviewResponse response = await captureCallback(request);
    return response.toJson();
  }

  static double? _optionalPositiveDouble(Parameters params, String key) {
    if (!_hasParam(params, key)) {
      return null;
    }
    final double value = params[key].asNum.toDouble();
    if (!value.isFinite || value <= 0) {
      throw RpcException.invalidParams(
        'Parameter "$key" must be a positive finite number, got: $value.',
      );
    }
    return value;
  }

  /// Closes the underlying DTD connection without disposing shared
  /// [DtdEditorService] notifiers.
  @visibleForTesting
  Future<void> closeDtd() async {
    final DartToolingDaemon? currentDtd = _dtd;
    _dtd = null;
    await currentDtd?.close();
  }

  /// Disposes the DTD connection.
  @override
  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    registerDtdConnectionCleanup(null);
    if (_editorServiceInitialized) {
      super.dispose();
    }
    await _scaffoldStreamSubscription?.cancel();
    _scaffoldStreamSubscription = null;
    await closeDtd();
  }

  Future<DTDResponse?> _call(
    String methodName, {
    Map<String, Object?>? params,
  }) => dtd.safeCall(kWidgetPreviewService, methodName, params: params);

  /// Returns `true` if the operating system is Windows.
  bool get isWindows => _isWindows;
  bool _isWindows = false;

  Future<void> _determineIfWindows() async {
    _isWindows = (BoolResponse.fromDTDResponse(
      (await _call(kIsWindows))!,
    )).value!;
  }

  /// Trigger a hot restart of the widget preview scaffold.
  Future<void> hotRestartPreviewer() => _call(kHotRestartPreviewer);

  /// Resolves a package:// URI to a file:// URI using the package_config.
  ///
  /// Returns null if [uri] can not be resolved.
  Future<Uri?> resolveUri(Uri uri) async {
    final response = await _call(kResolveUri, params: {'uri': uri.toString()});
    if (response == null) {
      return null;
    }
    final result = StringResponse.fromDTDResponse(response).value;
    return result == null ? null : Uri.parse(result);
  }

  /// Retrieves an arbitrary value associated with [key] from the persistent
  /// preferences map.
  ///
  /// Returns null if [key] is not in the map.
  Future<Object?> getPreference(String key) async {
    try {
      final response = await _call(kGetPreference, params: {'key': key});
      return switch (response?.type) {
        'StringResponse' => StringResponse.fromDTDResponse(response!).value,
        'BoolResponse' => BoolResponse.fromDTDResponse(response!).value,
        _ => throw StateError('Unexpected response type: ${response?.type}'),
      };
    } on RpcException catch (e) {
      if (e.code == kNoValueForKey) {
        return null;
      }
      rethrow;
    }
  }

  /// Retrieves the state of flag [key] from the persistent preferences map.
  ///
  /// If [key] is not set, [defaultValue] is returned.
  Future<bool> getFlag(String key, {bool defaultValue = false}) async {
    final result = await getPreference(key) as bool?;
    return result ?? defaultValue;
  }

  /// Sets [key] to [value] in the persistent preferences map.
  Future<void> setPreference(String key, Object? value) async {
    await _call(kSetPreference, params: {'key': key, 'value': value});
  }

  /// Retrieves the DevTools URI for the previewer instance.
  Future<Uri> getDevToolsUri() async {
    final result = StringResponse.fromDTDResponse(
      (await _call(kGetDevToolsUri))!,
    );
    return Uri.parse(result.value!);
  }

  DartToolingDaemon? _dtd;

  @override
  DartToolingDaemon get dtd => _dtd!;
}
