// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dtd/dtd.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_cleanup_stub.dart'
    if (dart.library.js_interop) 'package:widget_preview_scaffold/src/dtd/dtd_cleanup_web.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_connection_info.dart';
import 'package:widget_preview_scaffold/src/dtd/editor_service.dart';
import 'package:widget_preview_scaffold/src/dtd/utils.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';

/// Provides services, streams, and RPC invocations to interact with Flutter developer tooling.
class WidgetPreviewScaffoldDtdServices with DtdEditorService {
  WidgetPreviewScaffoldDtdServices({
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

  static const kWidgetPreviewConnectedEvent = 'Connected';
  static const kPreviewReloadedEvent = 'PreviewReloaded';
  static const kFullRestart = 'fullRestart';
  static const kFileUri = 'fileUri';

  /// Error code for RpcException thrown when attempting to load a key from
  /// persistent preferences that doesn't have an entry.
  static const kNoValueForKey = 200;

  // END KEEP SYNCED

  static const _kServiceRegistrationMaxAttempts = 20;
  static const _kServiceRegistrationRetryDelay = Duration(milliseconds: 50);

  /// Callback invoked when [kGetPreviews] is requested over DTD.
  PreviewListResponse Function({String? fileUri})? onGetPreviews;

  /// Test hook invoked before each [RpcErrorCodes.kServiceAlreadyRegistered] retry delay.
  @visibleForTesting
  final void Function()? onRegistrationRetry;

  var _disposed = false;
  var _editorServiceInitialized = false;

  /// Connects to the Dart Tooling Daemon (DTD) specified by the Flutter tool.
  Future<void> connect({Uri? dtdUri}) async {
    final Uri dtdWsUri = dtdUri ?? Uri.parse(kWidgetPreviewDtdUri);
    // On web, DDC hot restart resets Dart statics without closing the previous
    // isolate's browser WebSocket, leaving the scaffold service registered on
    // DTD. Close any stale browser connection before opening a new one.
    closeStaleDtdConnection();
    final DartToolingDaemon? previousDtd = _dtd;
    _dtd = null;
    await previousDtd?.close();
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

  Future<Map<String, Object?>> _getPreviews(Parameters params) async {
    String? fileUri;
    if (params.value != null) {
      final Parameter fileUriParam = params[kFileUri];
      if (fileUriParam.valueOr(null) != null) {
        fileUri = fileUriParam.asString;
      }
    }
    final PreviewListResponse response =
        onGetPreviews?.call(fileUri: fileUri) ?? PreviewListResponse.empty;
    return response.toJson();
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
    registerDtdConnectionCleanup(null);
    if (_editorServiceInitialized) {
      super.dispose();
    }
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
