// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:isolate';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/isolate_transport.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:meta/meta.dart';
import 'package:stream_channel/isolate_channel.dart';

import '../base/logger.dart';
import '../base/terminal.dart';

/// Host-side exception wrapping an unhandled third-party tool extension
/// failure, such as a JSON-RPC `-32000` server error or an unexpected isolate
/// exit.
///
/// Handled separately from first-party `flutter_tools` crashes in `runner.dart`
/// so third-party extension bugs are attributed to `(package:<extensionName>)`
/// and excluded from first-party crash reporting.
@immutable
class ExtensionCrashException implements Exception {
  const ExtensionCrashException({
    required this.extensionName,
    required this.message,
    this.method,
    this.remoteStackTrace,
  });

  /// The package name of the tool extension that failed.
  final String extensionName;

  /// Human-readable description of the unhandled extension failure.
  final String message;

  /// The JSON-RPC method executing when the failure occurred, if any.
  final String? method;

  /// Optional stack trace captured from the extension isolate.
  final String? remoteStackTrace;

  @override
  String toString() {
    final location = method != null ? ' during "$method"' : '';
    return 'Tool extension (package:$extensionName) failed unexpectedly$location: $message';
  }
}

/// Typedef for an in-process extension isolate entrypoint function.
///
/// Used by unit tests to spawn lightweight in-process extension isolates via
/// [ExtensionConnection.spawn] without compiling a `.dill` kernel file, and
/// during transitional bootstrap before dynamic project discovery is wired via
/// [ExtensionConnection.spawnUri].
typedef ExtensionEntryPoint = void Function(SendPort sendPort);

/// Represents an active host-side connection to a running tool extension isolate.
class ExtensionConnection {
  ExtensionConnection._({
    required this.capabilities,
    required this._errorPort,
    required this._exitPort,
    required this.extensionName,
    required this._isolate,
    required this._logger,
    required this._peer,
    required this._receivePort,
  });

  /// Fallback extension name used when an extension does not report one in its capabilities.
  static const defaultExtensionName = 'unknown_extension';

  /// Default timeout enforced across extension initialization and the initial
  /// `extension.getCapabilities` handshake after isolate spawn.
  static const defaultHandshakeTimeout = Duration(seconds: 5);

  static final _ansiSgrPattern = RegExp(r'^\x1B\[[0-9;:]*m$');
  static final _terminalControlPattern = RegExp(
    r'\x1B\[[\x30-\x3F]*[\x20-\x2F]*[\x40-\x7E]|'
    r'\x1B\][^\x07\x1B\r\n]*(?:\x07|\x1B\\)?|'
    r'\x1B[\x20-\x2F]*[\x30-\x7E]|'
    r'[\x00-\x08\x0B-\x1F\x7F-\x9F]',
  );

  // Bounded grace period for `extension.shutdown` RPCs so extensions can
  // terminate child processes and tunnels before the isolate is killed
  // without allowing a wedged extension to stall CLI exit.
  static const _kShutdownTimeout = Duration(seconds: 2);

  Isolate? _isolate;

  /// Port receiving uncaught async errors (`[String error, String? stackTrace]`)
  /// from the extension isolate.
  final ReceivePort _errorPort;

  /// Port notified when the extension isolate terminates so the host can close
  /// [_receivePort] and fail any in-flight RPCs instead of hanging.
  final ReceivePort _exitPort;

  final Logger _logger;
  final json_rpc.Peer _peer;
  final ReceivePort _receivePort;
  final _notificationControllers = <String, StreamController<Map<String, Object?>>>{};

  /// The capabilities and supported service namespaces of the extension.
  final ToolExtensionCapabilities capabilities;

  /// The resolved package or extension name of the connected extension.
  final String extensionName;

  Future<void>? _disposeFuture;
  bool _isolateExited = false;
  String? _lastIsolateError;
  String? _lastIsolateStackTrace;

  /// Whether this connection has been disposed.
  bool get isDisposed => _disposeFuture != null;

  static String? _extractRpcStackTrace(Object? data) => switch (data) {
    {'stack': final String stack} => stack,
    _ => null,
  };

  /// Handles uncaught async errors from the extension isolate after handshake.
  ///
  /// Per [Isolate.addErrorListener], `dart:isolate` delivers uncaught errors on
  /// the `onError` port as a two-element `List<Object?>` containing
  /// `[String errorDescription, String? stackTrace]`. Logging them here surfaces
  /// uncaught extension isolate errors that occur outside an active JSON-RPC
  /// request handler.
  void _handleIsolateError(Object? error) {
    if (error case [final Object? errorDescription, final Object? stackTrace]) {
      _lastIsolateError = '$errorDescription';
      _lastIsolateStackTrace = stackTrace?.toString();
      _logger.printError('Extension isolate "$extensionName" unhandled error: $errorDescription');
      if (stackTrace != null) {
        _logger.printTrace('$stackTrace');
      }
    } else {
      _lastIsolateError = '$error';
      _lastIsolateStackTrace = null;
      _logger.printError('Extension isolate "$extensionName" unhandled error: $error');
    }
  }

  /// Handles unexpected extension isolate termination after handshake.
  ///
  /// `IsolateChannel` (backed by a `ReceivePort`/`SendPort` pair) does not
  /// automatically close when the remote isolate exits. Closing [_receivePort]
  /// when the `onExit` port fires causes the JSON-RPC [json_rpc.Peer] to close
  /// immediately, failing any in-flight [sendRequest] calls (such as
  /// long-running `timeout: null` build requests) with an [ExtensionCrashException] and
  /// closing active notification streams instead of hanging indefinitely.
  void _handleIsolateExit() {
    _isolateExited = true;
    _logger.printTrace('Extension isolate "$extensionName" exited unexpectedly.');
    _receivePort.close();
    unawaited(dispose());
  }

  /// Returns a broadcast stream of JSON-RPC 2.0 notifications sent by the
  /// extension isolate for [method].
  Stream<Map<String, Object?>> onNotification(String method) {
    if (isDisposed) {
      throw StateError('ExtensionConnection has been disposed.');
    }
    if (method == ToolExtensionEntryPoint.logNotificationMethod) {
      throw ArgumentError.value(
        method,
        'method',
        'Notifications for "${ToolExtensionEntryPoint.logNotificationMethod}" are handled by ExtensionConnection and routed to the host Logger.',
      );
    }
    final StreamController<Map<String, Object?>>
    controller = _notificationControllers.putIfAbsent(method, () {
      final newController = StreamController<Map<String, Object?>>.broadcast();
      _peer.registerMethod(method, (json_rpc.Parameters params) {
        if (newController.isClosed) {
          return;
        }
        final Object? rawValue = params.value;
        if (rawValue is! Map<String, Object?>) {
          _logger.printWarning(
            'Extension "$extensionName" sent malformed notification for "$method": expected Map<String, Object?>.',
          );
          return;
        }
        newController.add(rawValue);
      });
      return newController;
    });
    return controller.stream;
  }

  /// Registers a host-side JSON-RPC 2.0 request handler for [method] invoked by
  /// the extension isolate.
  void registerRequestHandler(String method, ExtensionRpcHandler handler) {
    if (isDisposed) {
      throw StateError('ExtensionConnection has been disposed.');
    }
    _peer.registerMethod(method, (json_rpc.Parameters params) async {
      final Map<String, Object?> paramMap = switch (params.value) {
        null => const <String, Object?>{},
        final Map<String, Object?> map => map,
        final Object other => throw json_rpc.RpcException.invalidParams(
          'Expected params for "$method" to be a Map<String, Object?>, got ${other.runtimeType}.',
        ),
      };
      try {
        return await handler(paramMap);
      } on ToolExtensionException catch (error) {
        throw json_rpc.RpcException(error.code, error.message, data: error.data);
      } on Object catch (error, stackTrace) {
        _logger.printTrace(
          'ExtensionConnection host RPC handler "$method" failed: $error\n$stackTrace',
        );
        // TODO(bkonyi): Distinguish uncaught first-party host RPC handler
        // failures from third-party extension crashes when reflected back as
        // -32000, https://github.com/flutter/flutter/issues/190755.
        rethrow;
      }
    });
  }

  /// Sends an RPC request to the extension isolate.
  Future<Object?> sendRequest(
    String method, {
    Object? params,
    Duration? timeout = const Duration(seconds: 5),
  }) async {
    if (isDisposed) {
      if (_isolateExited) {
        throw ExtensionCrashException(
          extensionName: extensionName,
          message: _lastIsolateError ?? 'Extension isolate exited unexpectedly.',
          method: method,
          remoteStackTrace: _lastIsolateStackTrace,
        );
      }
      throw StateError('ExtensionConnection has been disposed.');
    }
    _logger.printTrace('ExtensionConnection sending RPC request "$method"...');
    try {
      final Future<Object?> request = _peer.sendRequest(method, params);
      final Object? result = await (timeout != null ? request.timeout(timeout) : request);
      _logger.printTrace('ExtensionConnection received response for RPC request "$method".');
      return result;
    } on json_rpc.RpcException catch (error) {
      if (tryParseToolExtensionRpcError(code: error.code, message: error.message, data: error.data)
          case final ToolExtensionException translated) {
        throw translated;
      }
      _logger.printTrace('ExtensionConnection RPC request "$method" failed with error: $error');
      if (error.code == error_code.SERVER_ERROR) {
        throw ExtensionCrashException(
          extensionName: extensionName,
          message: error.message,
          method: method,
          remoteStackTrace: _extractRpcStackTrace(error.data),
        );
      }
      rethrow;
    } on StateError catch (error) {
      _logger.printTrace('ExtensionConnection RPC request "$method" failed with error: $error');
      if (_isolateExited) {
        throw ExtensionCrashException(
          extensionName: extensionName,
          message: _lastIsolateError ?? 'Extension isolate exited unexpectedly (${error.message}).',
          method: method,
          remoteStackTrace: _lastIsolateStackTrace,
        );
      }
      rethrow;
    } on Object catch (error) {
      _logger.printTrace('ExtensionConnection RPC request "$method" failed with error: $error');
      rethrow;
    }
  }

  /// Spawns an in-process extension isolate from [entryPoint] and completes the
  /// capability handshake.
  ///
  /// Used by unit tests to exercise extension protocol behavior in-process
  /// without compiling a `.dill` kernel file, and during transitional bootstrap
  /// before dynamic project discovery is wired via [spawnUri].
  ///
  /// When [expectedConfig] is provided, validates that the runtime
  /// [ToolExtensionCapabilities] reported by `extension.getCapabilities` match
  /// the static declarations in `extension/flutter_tools/config.yaml`,
  /// killing the extension isolate and throwing a [StateError] if they drift.
  @visibleForTesting
  static Future<ExtensionConnection> spawn(
    ExtensionEntryPoint entryPoint, {
    required Logger logger,
    ExtensionPackageConfig? expectedConfig,
    String? extensionName,
    Duration timeout = defaultHandshakeTimeout,
  }) {
    logger.printTrace('ExtensionConnection spawning extension isolate...');
    return _spawnAndHandshake(
      expectedConfig: expectedConfig,
      extensionName: extensionName ?? expectedConfig?.name,
      isolateLauncher: (SendPort sendPort, SendPort onError, SendPort onExit) {
        return Isolate.spawn(entryPoint, sendPort, onError: onError, onExit: onExit);
      },
      logger: logger,
      timeout: timeout,
    );
  }

  /// Spawns an extension isolate dynamically from [entrypointUri] (a compiled
  /// `.dill` Kernel URI or `.dart` script URI) using [packageConfigUri] and
  /// completes the capability handshake.
  ///
  /// When [expectedConfig] is provided, validates that the runtime
  /// [ToolExtensionCapabilities] reported by `extension.getCapabilities` match
  /// the static declarations in `extension/flutter_tools/config.yaml`,
  /// killing the extension isolate and throwing a [StateError] if they drift.
  static Future<ExtensionConnection> spawnUri(
    Uri entrypointUri, {
    required Logger logger,
    required Uri packageConfigUri,
    List<String> args = const <String>[],
    ExtensionPackageConfig? expectedConfig,
    String? extensionName,
    Duration timeout = defaultHandshakeTimeout,
  }) {
    logger.printTrace(
      'ExtensionConnection spawning extension isolate from URI "$entrypointUri"...',
    );
    return _spawnAndHandshake(
      expectedConfig: expectedConfig,
      extensionName: extensionName ?? expectedConfig?.name,
      isolateLauncher: (SendPort sendPort, SendPort onError, SendPort onExit) {
        return Isolate.spawnUri(
          entrypointUri,
          args,
          sendPort,
          packageConfig: packageConfigUri,
          onError: onError,
          onExit: onExit,
        );
      },
      logger: logger,
      timeout: timeout,
    );
  }

  static String _sanitizeLogMessage(String message, {required bool supportsColor}) {
    var hasSgrSequence = false;
    final String sanitized = message.replaceAllMapped(_terminalControlPattern, (Match match) {
      final String sequence = match.group(0)!;
      if (supportsColor && _ansiSgrPattern.hasMatch(sequence)) {
        hasSgrSequence = true;
        return sequence;
      }
      return '';
    });
    if (hasSgrSequence) {
      return '$sanitized${AnsiTerminal.resetAll}';
    }
    return sanitized;
  }

  static void _handleLogNotification(
    json_rpc.Parameters params, {
    required String extensionName,
    required Logger logger,
  }) {
    final Object? rawValue = params.value;
    if (rawValue is! Map<String, Object?>) {
      logger.printWarning(
        'Extension "$extensionName" sent malformed "${ToolExtensionEntryPoint.logNotificationMethod}" notification: expected Map<String, Object?>.',
      );
      return;
    }
    final ExtensionLogMessage logMessage;
    try {
      logMessage = ExtensionLogMessage.fromJson(rawValue);
    } on FormatException catch (error) {
      logger.printWarning(
        'Extension "$extensionName" sent malformed "${ToolExtensionEntryPoint.logNotificationMethod}" notification: $error',
      );
      return;
    }
    final String message = _sanitizeLogMessage(
      logMessage.message,
      supportsColor: logger.supportsColor,
    );
    final formatted = '[$extensionName] $message';
    switch (logMessage.level) {
      case .trace:
        logger.printTrace(formatted);
      case .info:
        logger.printStatus(formatted);
      case .warning:
        logger.printWarning(formatted);
      case .error:
        logger.printError(formatted);
    }
  }

  static void _validateCapabilitiesMatchConfig(
    ToolExtensionCapabilities capabilities,
    ExtensionPackageConfig expectedConfig, {
    required String extensionName,
  }) {
    final Set<String> actualServices = capabilities.services.toSet();
    if (actualServices.length != expectedConfig.services.length ||
        !actualServices.containsAll(expectedConfig.services)) {
      throw StateError(
        'Extension "$extensionName" capabilities mismatch: '
        'extension/flutter_tools/config.yaml declares services '
        '${expectedConfig.services.toList()}, '
        'but ToolExtensionEntryPoint.run registered ${capabilities.services}.',
      );
    }
    if (expectedConfig.hostPlatforms.isNotEmpty) {
      final Set<String> actualPlatforms = capabilities.supportedPlatforms;
      if (actualPlatforms.length != expectedConfig.hostPlatforms.length ||
          !actualPlatforms.containsAll(expectedConfig.hostPlatforms)) {
        throw StateError(
          'Extension "$extensionName" capabilities mismatch: '
          'extension/flutter_tools/config.yaml declares host_platforms '
          '${expectedConfig.hostPlatforms.toList()}, '
          'but ToolExtensionEntryPoint.run registered supportedPlatforms '
          '${actualPlatforms.toList()}.',
        );
      }
    }
  }

  static Future<ExtensionConnection> _spawnAndHandshake({
    required Future<Isolate> Function(SendPort sendPort, SendPort onError, SendPort onExit)
    isolateLauncher,
    required Logger logger,
    ExtensionPackageConfig? expectedConfig,
    String? extensionName,
    Duration timeout = defaultHandshakeTimeout,
  }) async {
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final errorCompleter = Completer<Never>();
    ExtensionConnection? connection;
    String currentExtensionName = extensionName ?? defaultExtensionName;

    // Isolate.spawn delivers uncaught isolate errors as a two-element list:
    // `[String errorDescription, String? stackTrace]`.
    errorPort.listen((Object? error) {
      if (connection case final ExtensionConnection activeConnection) {
        activeConnection._handleIsolateError(error);
        return;
      }
      if (!errorCompleter.isCompleted) {
        final (Object? errorDescription, String? remoteStackTrace) = switch (error) {
          [final Object? description, final Object? stackTrace] => (
            description,
            stackTrace?.toString(),
          ),
          _ => (error, null),
        };
        errorCompleter.completeError(
          ExtensionCrashException(
            extensionName: currentExtensionName,
            message: 'Extension isolate error: $errorDescription',
            remoteStackTrace: remoteStackTrace,
          ),
        );
      }
    });

    exitPort.listen((Object? _) {
      if (connection case final ExtensionConnection activeConnection) {
        activeConnection._handleIsolateExit();
        return;
      }
      if (!errorCompleter.isCompleted) {
        errorCompleter.completeError(
          ExtensionCrashException(
            extensionName: currentExtensionName,
            message: 'Extension isolate exited unexpectedly before handshake completed.',
          ),
        );
      }
    });

    Isolate? isolate;
    List<json_rpc.Parameters>? pendingLogNotifications = <json_rpc.Parameters>[];

    void flushPendingLogNotifications() {
      final pending = pendingLogNotifications;
      if (pending == null) {
        return;
      }
      pendingLogNotifications = null;
      for (final json_rpc.Parameters params in pending) {
        _handleLogNotification(params, extensionName: currentExtensionName, logger: logger);
      }
    }

    try {
      isolate = await isolateLauncher(receivePort.sendPort, errorPort.sendPort, exitPort.sendPort);
      logger.printTrace('ExtensionConnection isolate spawned; connecting IsolateChannel...');
      final peer = json_rpc.Peer.withoutJson(
        IsolateChannel<Object?>.connectReceive(receivePort).changeSink(sanitizeIsolateSink),
      );

      peer.registerMethod(ToolExtensionEntryPoint.logNotificationMethod, (
        json_rpc.Parameters params,
      ) {
        if (pendingLogNotifications case final List<json_rpc.Parameters> pending) {
          pending.add(params);
          return;
        }
        _handleLogNotification(params, extensionName: currentExtensionName, logger: logger);
      });

      unawaited(peer.listen());

      logger.printTrace('ExtensionConnection querying extension.getCapabilities...');
      final Object? responseObj = await Future.any<Object?>([
        peer.sendRequest(ToolExtensionEntryPoint.getCapabilitiesMethod, <String, Object?>{
          ToolExtensionCapabilities.protocolVersionKey: kExtensionProtocolVersion,
        }),
        errorCompleter.future,
      ]).timeout(timeout);
      if (responseObj is! Map<String, Object?>) {
        throw StateError(
          'Extension handshake failed: extension.getCapabilities did not return a Map.',
        );
      }
      final capabilities = ToolExtensionCapabilities.fromJson(responseObj);
      logger.printTrace(
        'ExtensionConnection handshake complete. Capabilities: ${capabilities.services}',
      );

      final String resolvedExtensionName =
          extensionName ?? capabilities.extensionName ?? defaultExtensionName;
      currentExtensionName = resolvedExtensionName;
      flushPendingLogNotifications();
      if (capabilities.protocolVersion > kExtensionProtocolVersion) {
        throw StateError(
          'Extension "$resolvedExtensionName" requires tool extension protocol version '
          '${capabilities.protocolVersion}, but this Flutter SDK only supports up to '
          'version $kExtensionProtocolVersion. Upgrade Flutter or pin a compatible version '
          'of "$resolvedExtensionName".',
        );
      }
      if (expectedConfig != null) {
        _validateCapabilitiesMatchConfig(
          capabilities,
          expectedConfig,
          extensionName: resolvedExtensionName,
        );
      }
      return connection = ExtensionConnection._(
        capabilities: capabilities,
        errorPort: errorPort,
        exitPort: exitPort,
        extensionName: resolvedExtensionName,
        isolate: isolate,
        logger: logger,
        peer: peer,
        receivePort: receivePort,
      );
    } on TimeoutException {
      flushPendingLogNotifications();
      logger.printTrace('ExtensionConnection handshake timed out.');
      receivePort.close();
      errorPort.close();
      exitPort.close();
      isolate?.kill(priority: Isolate.immediate);
      throw TimeoutException('Handshake with tool extension isolate timed out.');
    } on Object catch (error) {
      flushPendingLogNotifications();
      logger.printTrace('ExtensionConnection spawn failed with error: $error');
      receivePort.close();
      errorPort.close();
      exitPort.close();
      isolate?.kill(priority: Isolate.immediate);
      if (error is json_rpc.RpcException && error.code == error_code.SERVER_ERROR) {
        throw ExtensionCrashException(
          extensionName: currentExtensionName,
          message: error.message,
          method: ToolExtensionEntryPoint.getCapabilitiesMethod,
          remoteStackTrace: _extractRpcStackTrace(error.data),
        );
      }
      rethrow;
    }
  }

  /// Disposes the extension isolate connection.
  Future<void> dispose() => _disposeFuture ??= _doDispose();

  Future<void> _doDispose() async {
    _logger.printTrace('ExtensionConnection disposing isolate connection.');
    if (!_isolateExited && !_peer.isClosed) {
      try {
        await _peer.sendRequest(ToolExtensionEntryPoint.shutdownMethod).timeout(_kShutdownTimeout);
      } on Object catch (error) {
        _logger.printTrace(
          'Extension "$extensionName" shutdown RPC did not complete cleanly: $error',
        );
      }
    }
    _errorPort.close();
    _exitPort.close();
    _receivePort.close();
    for (final StreamController<Map<String, Object?>> controller
        in _notificationControllers.values) {
      await controller.close();
    }
    _notificationControllers.clear();
    try {
      await _peer.close();
    } on Object catch (error) {
      _logger.printTrace('Error closing extension connection peer: $error');
    } finally {
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
    }
  }
}

/// Discovers and manages active tool extension isolate connections.
class ExtensionDiscovery {
  /// Creates an [ExtensionDiscovery] instance with required [_logger].
  ExtensionDiscovery({required this._logger});

  final _connections = <ExtensionConnection>[];
  final Logger _logger;

  /// Active extension connections.
  List<ExtensionConnection> get connections => List<ExtensionConnection>.unmodifiable(_connections);

  /// Registers an active [connection].
  void registerConnection(ExtensionConnection connection) {
    _logger.printTrace('ExtensionDiscovery registering active connection.');
    _connections.add(connection);
  }

  /// Registers multiple active [connections].
  void registerConnections(Iterable<ExtensionConnection> connections) {
    _logger.printTrace('ExtensionDiscovery registering ${connections.length} connection(s).');
    _connections.addAll(connections);
  }

  /// Disposes all registered extension isolate connections.
  Future<void> dispose() async {
    _logger.printTrace('ExtensionDiscovery disposing all registered connections.');
    await Future.wait(_connections.map((ExtensionConnection c) => c.dispose()));
    _connections.clear();
  }
}
