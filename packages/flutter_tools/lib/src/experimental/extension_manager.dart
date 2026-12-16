// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../context/tool_context.dart';
import '../features.dart';
import 'config.dart';
import 'diagnostics.dart';
import 'extension_device_manager.dart';
import 'extension_discovery.dart';
import 'extension_kernel_compiler.dart';
import 'project_extension_finder.dart';

/// Typedef for spawning an extension connection from a URI and package config.
typedef ExtensionUriSpawner = Future<ExtensionConnection> Function(
  Uri entrypointUri, {
  required Logger logger,
  required Uri packageConfigUri,
  String? extensionName,
});

/// Manages active tool extension isolate connections and exposes capability proxies.
class ExtensionManager {
  /// Creates an [ExtensionManager] backed by [_toolContext].
  ExtensionManager({
    required this._featureFlags,
    required this._toolContext,
    ExtensionDiscovery? discovery,
    @visibleForTesting this._entryPoints = const <ExtensionEntryPoint>[],
    this._extensionFinder,
    this._kernelCompiler,
    @visibleForTesting ExtensionUriSpawner? uriSpawner,
  }) : _discovery = discovery ?? ExtensionDiscovery(logger: _toolContext.logger),
       _prompter = ExtensionTerminalPrompter(toolContext: _toolContext),
       _uriSpawner = uriSpawner ?? ExtensionConnection.spawnUri;

  final ToolContext _toolContext;
  final ExtensionDiscovery _discovery;
  final List<ExtensionEntryPoint> _entryPoints;
  final FeatureFlags _featureFlags;
  final ProjectExtensionFinder? _extensionFinder;
  final ExtensionKernelCompiler? _kernelCompiler;
  final ExtensionTerminalPrompter _prompter;
  final ExtensionUriSpawner _uriSpawner;

  /// The active [HostPlatform].
  HostPlatform get hostPlatform => _toolContext.os.hostPlatform;

  Logger get _logger => _toolContext.logger;

  /// Monotonically increasing generation counter incremented whenever the set of
  /// registered extension connections changes.
  int get connectionGeneration => _connectionGeneration;
  int _connectionGeneration = 0;

  bool get isInitialized => !_isDisposed && _isInitialized;
  bool _isInitialized = false;
  bool _isDisabled = false;
  bool get _isDisposed => _disposeFuture != null;
  bool _entryPointsSpawned = false;
  Future<void>? _initFuture;
  Future<void>? _disposeFuture;

  /// Disables tool extension discovery and initialization for the current CLI
  /// invocation (for example, when `--no-extensions` is passed).
  void disable() {
    assert(_initFuture == null, 'disable() cannot be called after initialization has started.');
    _isDisabled = true;
  }

  /// Marks this CLI invocation as running in `--machine` mode so interactive
  /// terminal prompt RPCs from extensions fail fast.
  void enableMachineMode() {
    _prompter.enableMachineMode();
  }

  final _discoveredByPackageName = <String, DiscoveredProjectExtension>{};
  final _discoveredCache = <(String, bool), List<DiscoveredProjectExtension>>{};
  final _failedExtensionNames = <String>{};

  final _diagnosticsExtensions = <DiagnosticsExtensionClient>[];
  final _configurationExtensions = <ConfigurationExtensionClient>[];
  final _deviceExtensions = <DeviceService>[];

  /// Returns the discovered project extension for [packageName], or `null` if
  /// none has been discovered.
  DiscoveredProjectExtension? discoveredExtension(String packageName) =>
      _discoveredByPackageName[packageName];

  /// Discovers project extensions starting from [startDir] via
  /// `.dart_tool/package_config.json` and `extension/flutter_tools/extension.dart`
  /// without compiling or spawning isolates.
  ///
  /// When [includeWorkspaceMembers] is `true` and the search directory is a Pub
  /// workspace root, direct dependencies across all `workspace:` member
  /// `pubspec.yaml` files are included as well.
  @visibleForTesting
  Future<List<DiscoveredProjectExtension>> discoverExtensions({
    bool includeWorkspaceMembers = false,
    Directory? startDir,
  }) async {
    final ProjectExtensionFinder? finder = _extensionFinder;
    if (_isDisabled || _isDisposed || !_featureFlags.isToolExtensionsEnabled || finder == null) {
      return const <DiscoveredProjectExtension>[];
    }
    final (String, bool) cacheKey = (finder.resolveSearchPath(startDir), includeWorkspaceMembers);
    if (_discoveredCache[cacheKey] case final List<DiscoveredProjectExtension> cached) {
      return cached;
    }
    final List<DiscoveredProjectExtension> found = await finder.findProjectExtensions(
      includeWorkspaceMembers: includeWorkspaceMembers,
      startDirectory: startDir,
    );
    for (final ext in found) {
      _discoveredByPackageName[ext.name] = ext;
    }
    final unmodifiableFound = List<DiscoveredProjectExtension>.unmodifiable(found);
    // Do not cache empty results so discovery re-scans after pub get populates package_config.json.
    if (found.isNotEmpty) {
      _discoveredCache[cacheKey] = unmodifiableFound;
    }
    return unmodifiableFound;
  }

  /// Ensures entrypoints and discovered project extensions matching
  /// [requiredServices] are compiled and initialized.
  ///
  /// Extensions with up-to-date cached [ToolExtensionCapabilities] are skipped
  /// without spawning an isolate when their `supportedPlatforms` excludes
  /// [hostPlatform] or their `services` do not intersect [requiredServices].
  /// Cold or invalidated `.dill` snapshots are compiled and spawned once to
  /// record cached capabilities; extensions compatible with [hostPlatform] are
  /// kept registered while incompatible ones are disposed immediately.
  ///
  /// Returns immediately as a no-op if [dispose] has already been called.
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {
    if (_isDisposed) {
      return;
    }
    final Future<void>? previous = _initFuture;
    final completer = Completer<void>();
    _initFuture = completer.future;
    try {
      if (previous != null) {
        await previous;
      }
      await _doInitialize(
        includeWorkspaceMembers: includeWorkspaceMembers,
        requiredServices: requiredServices,
        startDir: startDir,
      );
    } finally {
      completer.complete();
    }
  }

  Future<void> _doInitialize({
    required bool includeWorkspaceMembers,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {
    if (_isDisabled || !_featureFlags.isToolExtensionsEnabled) {
      _isInitialized = true;
      return;
    }

    if (_entryPoints.isNotEmpty && !_entryPointsSpawned) {
      _entryPointsSpawned = true;
      await _spawnEntryPoints(_entryPoints);
    }

    final List<DiscoveredProjectExtension> discovered = await discoverExtensions(
      includeWorkspaceMembers: includeWorkspaceMembers,
      startDir: startDir,
    );

    for (final ext in discovered) {
      if (_isDisposed) {
        return;
      }
      await _initializeExtension(ext, requiredServices: requiredServices);
    }

    await _ensureServiceClients(requiredServices);
    if (!_isDisposed) {
      _isInitialized = true;
    }
  }

  Future<void> _initializeExtension(
    DiscoveredProjectExtension ext, {
    Set<String>? requiredServices,
  }) async {
    if (_discovery.connections.any((ExtensionConnection c) => c.extensionName == ext.name) ||
        _failedExtensionNames.contains(ext.name)) {
      return;
    }

    try {
      final ExtensionKernelCompiler? compiler = _kernelCompiler;
      final CompiledExtensionKernel? compiled = compiler != null
          ? await compiler.compile(ext)
          : null;
      if (_isDisposed) {
        return;
      }
      if (compiled?.cachedCapabilities case final ToolExtensionCapabilities cachedCapabilities
          when !_isCompatible(ext, cachedCapabilities, requiredServices)) {
        return;
      }
      final ExtensionConnection connection = await _uriSpawner(
        compiled?.dillUri ?? ext.entrypointUri,
        extensionName: ext.name,
        logger: _logger,
        packageConfigUri: ext.packageConfigUri,
      );
      var registered = false;
      try {
        if (_isDisposed) {
          return;
        }
        if (compiled != null && compiled.cachedCapabilities == null && compiler != null) {
          await compiler.writeCachedCapabilities(
            ext,
            connection.capabilities,
            buildToken: compiled.buildToken,
          );
          if (_isDisposed) {
            return;
          }
        }
        if (!_supportsHostPlatform(connection.capabilities)) {
          _logger.printTrace(
            'Extension "${ext.name}" does not support host platform "$hostPlatformName" '
            '(supported platforms: ${connection.capabilities.supportedPlatforms}); disposing connection.',
          );
          return;
        }
        _logger.printTrace(
          'Extension "${ext.name}" supported on host platform "$hostPlatformName"; registering.',
        );
        registered = true;
        _registerConnection(connection);
      } finally {
        if (!registered) {
          await connection.dispose();
        }
      }
    } on Object catch (error) {
      _failedExtensionNames.add(ext.name);
      _logger.printWarning('Failed to initialize tool extension "${ext.name}": $error');
    }
  }

  bool _isCompatible(
    DiscoveredProjectExtension ext,
    ToolExtensionCapabilities capabilities,
    Set<String>? requiredServices,
  ) {
    if (!_supportsHostPlatform(capabilities)) {
      _logger.printTrace(
        'Extension "${ext.name}" does not support host platform "$hostPlatformName" '
        '(supported platforms: ${capabilities.supportedPlatforms}); skipping.',
      );
      return false;
    }
    if (requiredServices != null && !capabilities.services.any(requiredServices.contains)) {
      _logger.printTrace(
        'Extension "${ext.name}" services ${capabilities.services} do not match '
        'required services $requiredServices; skipping.',
      );
      return false;
    }
    return true;
  }

  bool _supportsHostPlatform(ToolExtensionCapabilities capabilities) =>
      capabilities.supportsHostPlatform(hostPlatformName) ||
      capabilities.supportsHostPlatform(hostPlatform.cliName);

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
    final completer = Completer<void>();
    _initFuture = completer.future;
    try {
      await _spawnEntryPoints(entryPoints);
      await _ensureServiceClients(null);
      if (!_isDisposed) {
        _isInitialized = true;
      }
    } finally {
      completer.complete();
    }
  }

  Future<void> _spawnEntryPoints(List<ExtensionEntryPoint> entryPoints) async {
    _logger.printTrace(
      'ExtensionManager initializing for platform "$hostPlatformName" with ${entryPoints.length} entrypoint(s).',
    );
    for (final entryPoint in entryPoints) {
      if (_isDisposed) {
        return;
      }
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        entryPoint,
        logger: _logger,
      );
      if (_isDisposed) {
        await connection.dispose();
        return;
      }
      if (_supportsHostPlatform(connection.capabilities)) {
        _logger.printTrace(
          'Extension connection supported on host platform "$hostPlatformName"; registering.',
        );
        _registerConnection(connection);
      } else {
        _logger.printTrace(
          'Extension connection does not support host platform "$hostPlatformName" '
          '(supported platforms: ${connection.capabilities.supportedPlatforms}); disposing connection.',
        );
        await connection.dispose();
      }
    }
  }

  void _registerConnection(ExtensionConnection connection) {
    _discovery.registerConnection(connection);
    _connectionGeneration++;
    _registerHostRpcHandlers(connection);
    if (connection.capabilities.services.contains(DeviceService.serviceNamespace)) {
      _deviceExtensions.add(ExtensionDeviceClient(connection, logger: _logger));
    }
  }

  Future<void> _ensureServiceClients(Set<String>? requiredServices) async {
    if (_isDisposed) {
      return;
    }
    final bool loadDiagnostics =
        requiredServices == null ||
        requiredServices.contains(DiagnosticsExtension.serviceNamespace);
    final bool loadConfig =
        requiredServices == null ||
        requiredServices.contains(ConfigurationExtension.serviceNamespace);
    if (!loadDiagnostics && !loadConfig) {
      return;
    }
    for (final ExtensionConnection connection in _discovery.connections) {
      if (_isDisposed) {
        return;
      }
      if (loadDiagnostics &&
          connection.capabilities.services.contains(DiagnosticsExtension.serviceNamespace) &&
          !_diagnosticsExtensions.any(
            (DiagnosticsExtensionClient c) => c.connection == connection,
          )) {
        final client = DiagnosticsExtensionClient(connection, logger: _logger);
        await client.fetchTitle();
        if (_isDisposed) {
          return;
        }
        _diagnosticsExtensions.add(client);
      }
      if (loadConfig &&
          connection.capabilities.services.contains(ConfigurationExtension.serviceNamespace) &&
          !_configurationExtensions.any(
            (ConfigurationExtensionClient c) => c.connection == connection,
          )) {
        final client = ConfigurationExtensionClient(connection, logger: _logger);
        await client.fetchTitle();
        if (_isDisposed) {
          return;
        }
        _configurationExtensions.add(client);
      }
    }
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
    return _isDisposed
        ? const <DiagnosticsExtension>[]
        : List<DiagnosticsExtension>.unmodifiable(_diagnosticsExtensions);
  }

  /// Active [ConfigurationExtension] proxies for extensions supporting `'config'`.
  List<ConfigurationExtension> get configurationExtensions {
    assert(
      _isInitialized || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called before accessing configurationExtensions.',
    );
    return _isDisposed
        ? const <ConfigurationExtension>[]
        : List<ConfigurationExtension>.unmodifiable(_configurationExtensions);
  }

  /// Active [DeviceService] proxies for extensions supporting `'device'`.
  List<DeviceService> get deviceExtensions {
    assert(
      _isInitialized || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called before accessing deviceExtensions.',
    );
    return _isDisposed
        ? const <DeviceService>[]
        : List<DeviceService>.unmodifiable(_deviceExtensions);
  }

  /// Disposes all active extension isolate connections.
  ///
  /// If initialization is currently in flight, waits for it to finish before
  /// disposing registered connections. Subsequent calls to [ensureInitialized]
  /// or [initialize] after [dispose] is invoked are no-ops.
  Future<void> dispose() => _disposeFuture ??= _doDispose();

  Future<void> _doDispose() async {
    _logger.printTrace('ExtensionManager disposing all active connections.');
    await _initFuture;
    _connectionGeneration++;
    await _discovery.dispose();
  }
}

/// Provides access to [ExtensionManager].
abstract interface class ExtensionManagerProvider {
  ExtensionManager get extensionManager;
}
