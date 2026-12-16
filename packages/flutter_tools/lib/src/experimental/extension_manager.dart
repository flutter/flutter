// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

import '../base/common.dart';
import '../base/config.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../context/tool_context.dart';
import '../features.dart';
import 'config.dart';
import 'diagnostics.dart';
import 'extension_device_manager.dart';
import 'extension_discovery.dart';

/// Manages active tool extension isolate connections and exposes capability proxies.
class ExtensionManager {
  /// Creates an [ExtensionManager] backed by [_toolContext].
  ExtensionManager({
    required this._featureFlags,
    required this._toolContext,
    ExtensionDiscovery? discovery,
    this._entryPoints = const <ExtensionEntryPoint>[],
    @visibleForTesting this._handshakeTimeout = ExtensionConnection.defaultHandshakeTimeout,
  }) : _discovery = discovery ?? ExtensionDiscovery(logger: _toolContext.logger),
       _prompter = ExtensionTerminalPrompter(toolContext: _toolContext);

  final ToolContext _toolContext;
  final ExtensionDiscovery _discovery;
  final List<ExtensionEntryPoint> _entryPoints;
  final Duration _handshakeTimeout;
  final FeatureFlags _featureFlags;
  final ExtensionTerminalPrompter _prompter;

  /// The active [HostPlatform].
  HostPlatform get hostPlatform => _toolContext.os.hostPlatform;

  Logger get _logger => _toolContext.logger;
  bool get isInitialized => _isInitialized;
  bool _isInitialized = false;
  bool _isDisabled = false;
  bool get _isDisposed => _disposeFuture != null;
  Future<void>? _initFuture;
  Future<void>? _disposeFuture;
  final _diagnosticsExtensions = <DiagnosticsExtension>[];
  final _configurationExtensions = <ConfigurationExtension>[];
  final _deviceExtensions = <DeviceService>[];
  final _startupFailures = <String>[];

  /// Formats a user-facing error explaining that [action] could not complete
  /// because one or more tool extensions failed to start, or returns `null`
  /// when no startup failures occurred.
  String? formatStartupFailureMessage(String action) {
    if (_isDisposed || _startupFailures.isEmpty) {
      return null;
    }
    final String details = _startupFailures.map((String failure) => '  - $failure').join('\n');
    return 'Unable to $action because one or more tool extensions failed to start:\n$details';
  }

  /// Throws a [ToolExit] surfacing recorded extension startup failures when
  /// an explicit user-targeted [action] could not be resolved.
  void throwIfStartupFailed(String action) {
    if (formatStartupFailureMessage(action) case final String message) {
      throwToolExit(message);
    }
  }

  /// Disables tool extension initialization for the current CLI invocation
  /// (for example, when `--no-extensions` is passed).
  void disable() {
    assert(_initFuture == null, 'disable() cannot be called after initialization has started.');
    _isDisabled = true;
  }

  /// Marks this CLI invocation as running in `--machine` mode so interactive
  /// terminal prompt RPCs from extensions fail fast.
  void enableMachineMode() {
    _prompter.enableMachineMode();
  }

  /// Ensures entrypoints are initialized; idempotent.
  ///
  /// Returns immediately as a no-op if [dispose] has already been called.
  Future<void> ensureInitialized() async {
    if (_isDisposed) {
      return;
    }
    await (_initFuture ??= _doInitialize());
  }

  Future<void> _doInitialize() async {
    if (_isDisabled || !_featureFlags.isToolExtensionsEnabled) {
      _isInitialized = true;
      return;
    }
    await _initialize(entryPoints: _entryPoints);
  }

  /// Active extension connections compatible with [hostPlatform].
  List<ExtensionConnection> get connections =>
      _isDisposed ? const <ExtensionConnection>[] : _discovery.connections;

  /// The operating system name of the host platform (e.g. `'linux'`, `'macos'`, `'windows'`).
  String get hostPlatformName => hostPlatform.osName == 'darwin' ? 'macos' : hostPlatform.osName;

  /// Spawns [entryPoints] without host OS checks; disposes any extension that reports
  /// it does not support [hostPlatform].
  ///
  /// Returns immediately as a no-op if [dispose] has already been called.
  @visibleForTesting
  Future<void> initialize({
    List<ExtensionEntryPoint> entryPoints = const <ExtensionEntryPoint>[],
  }) async {
    if (_isDisposed) {
      return;
    }
    assert(_initFuture == null, 'initialize() cannot be called after initialization has started.');
    await (_initFuture = _initialize(entryPoints: entryPoints));
  }

  Future<void> _initialize({required List<ExtensionEntryPoint> entryPoints}) async {
    _logger.printTrace(
      'ExtensionManager initializing for platform "$hostPlatformName" with ${entryPoints.length} entrypoint(s).',
    );
    for (final entryPoint in entryPoints) {
      final ExtensionConnection connection;
      try {
        // TODO(bkonyi): Pass discovered extension package names once dynamic
        // discovery lands, https://github.com/flutter/flutter/issues/190755.
        // ignore: invalid_use_of_visible_for_testing_member, transitional until #194774.
        connection = await ExtensionConnection.spawn(
          entryPoint,
          logger: _logger,
          timeout: _handshakeTimeout,
        );
      } on Object catch (error, stackTrace) {
        // Abort if dispose() ran while spawn was in flight so we neither warn
        // nor fall through past the loop to set _isInitialized = true.
        if (_isDisposed) {
          return;
        }
        final (String extensionName, String detail) = switch (error) {
          ExtensionCrashException(:final String extensionName, :final String message) => (
            extensionName,
            message,
          ),
          TimeoutException(:final String message) => (
            ExtensionConnection.defaultExtensionName,
            message,
          ),
          _ => (ExtensionConnection.defaultExtensionName, '$error'),
        };
        final failure = 'Tool extension (package:$extensionName) failed to start: $detail';
        _startupFailures.add(failure);
        _logger.printWarning(failure);
        _logger.printTrace('$stackTrace');
        continue;
      }
      if (_isDisposed) {
        await connection.dispose();
        return;
      }
      if (connection.capabilities.supportsHostPlatform(hostPlatformName) ||
          connection.capabilities.supportsHostPlatform(hostPlatform.cliName)) {
        _logger.printTrace(
          'Extension connection supported on host platform "$hostPlatformName"; registering.',
        );
        _discovery.registerConnection(connection);
      } else {
        _logger.printTrace(
          'Extension connection does not support host platform "$hostPlatformName" '
          '(supported platforms: ${connection.capabilities.supportedPlatforms}); disposing connection.',
        );
        await connection.dispose();
        if (_isDisposed) {
          return;
        }
      }
    }
    for (final ExtensionConnection connection in _discovery.connections) {
      _registerHostRpcHandlers(connection);
      if (connection.capabilities.services.contains(DiagnosticsExtension.serviceNamespace)) {
        final client = DiagnosticsExtensionClient(connection, logger: _logger);
        await client.fetchTitle();
        if (_isDisposed) {
          return;
        }
        _diagnosticsExtensions.add(client);
      }
      if (connection.capabilities.services.contains(ConfigurationExtension.serviceNamespace)) {
        final client = ConfigurationExtensionClient(connection, logger: _logger);
        await client.fetchTitle();
        if (_isDisposed) {
          return;
        }
        _configurationExtensions.add(client);
      }
      if (connection.capabilities.services.contains(DeviceService.serviceNamespace)) {
        _deviceExtensions.add(ExtensionDeviceClient(connection, logger: _logger));
      }
    }
    _isInitialized = true;
  }

  /// Resolves the owned `flutter config` values for [connection], returning an
  /// empty map if the extension does not support the `'config'` service.
  Future<Map<String, Object?>> resolveConfigurationValues(ExtensionConnection connection) async {
    if (!connection.capabilities.services.contains(ConfigurationExtension.serviceNamespace)) {
      return const <String, Object?>{};
    }
    final ToolContext(:Config config, :Platform platform) = _toolContext;
    return ExtensionConfiguration.resolveConfigurationValues(
      config: config,
      environment: platform.environment,
      extension: ConfigurationExtensionClient(connection, logger: _logger),
      extensionName: connection.extensionName,
    );
  }

  void _registerHostRpcHandlers(ExtensionConnection connection) {
    connection
      ..registerRequestHandler(
        ToolExtensionService.getConfigurationValuesMethod,
        (Map<String, Object?> _) => resolveConfigurationValues(connection),
      )
      ..registerRequestHandler(
        ToolExtensionService.promptForOptionMethod,
        _prompter.handlePromptForOption,
      )
      ..registerRequestHandler(
        ToolExtensionService.promptForInputMethod,
        _prompter.handlePromptForInput,
      );
  }

  /// Active [DiagnosticsExtension] proxies for extensions supporting `'diagnostics'`.
  List<DiagnosticsExtension> get diagnosticsExtensions {
    assert(
      _isInitialized || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called before accessing diagnosticsExtensions.',
    );
    return List<DiagnosticsExtension>.unmodifiable(_diagnosticsExtensions);
  }

  /// Active [ConfigurationExtension] proxies for extensions supporting `'config'`.
  List<ConfigurationExtension> get configurationExtensions {
    assert(
      _isInitialized || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called before accessing configurationExtensions.',
    );
    return List<ConfigurationExtension>.unmodifiable(_configurationExtensions);
  }

  /// Active [DeviceService] proxies for extensions supporting `'device'`.
  List<DeviceService> get deviceExtensions {
    assert(
      _isInitialized || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called before accessing deviceExtensions.',
    );
    return List<DeviceService>.unmodifiable(_deviceExtensions);
  }

  /// Disposes all active extension isolate connections.
  ///
  /// If initialization is currently in flight, waits for it to finish before
  /// disposing registered connections. Subsequent calls to [ensureInitialized]
  /// or [initialize] after [dispose] is invoked are no-ops.
  Future<void> dispose() => _disposeFuture ??= _doDispose();

  Future<void> _doDispose() async {
    _logger.printTrace('ExtensionManager disposing all active connections.');
    _diagnosticsExtensions.clear();
    _configurationExtensions.clear();
    _deviceExtensions.clear();
    _isInitialized = false;
    try {
      await _initFuture;
    } on Object {
      // Ignore initialization errors during disposal so cleanup still runs.
    }
    _startupFailures.clear();
    await _discovery.dispose();
  }
}

/// Provides access to [ExtensionManager].
abstract interface class ExtensionManagerProvider {
  ExtensionManager get extensionManager;
}
