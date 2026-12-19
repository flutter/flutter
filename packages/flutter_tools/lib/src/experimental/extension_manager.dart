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

typedef _DiscoveryCacheKey = ({bool includeWorkspaceMembers, String searchPath});
typedef _DiscoveryCacheEntry = ({
  List<DiscoveredProjectExtension> extensions,
  PackageConfigStamp? stamp,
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
  bool _diagnosticsLoaded = false;
  bool _configurationLoaded = false;
  bool _devicesLoaded = false;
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
  final _discoveredCache = <_DiscoveryCacheKey, _DiscoveryCacheEntry>{};
  final _cachedCapabilitiesByName = <String, ToolExtensionCapabilities>{};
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
    // Return empty when disabled (--no-extensions), disposed, the feature flag
    // is off, or no finder is wired (for example, tests injecting _entryPoints).
    final ProjectExtensionFinder? finder = _extensionFinder;
    if (_isDisabled || _isDisposed || !_featureFlags.isToolExtensionsEnabled || finder == null) {
      return const <DiscoveredProjectExtension>[];
    }
    // Key the cache by canonicalized searchPath (so explicit and implicit
    // current directories share an entry) and includeWorkspaceMembers, and
    // validate hits against the resolved package_config.json stat stamp.
    final _DiscoveryCacheKey cacheKey = (
      includeWorkspaceMembers: includeWorkspaceMembers,
      searchPath: finder.resolveSearchPath(startDir),
    );
    final PackageConfigStamp? stamp = finder.packageConfigStamp(startDir);
    if (_discoveredCache[cacheKey] case final _DiscoveryCacheEntry cached
        when cached.stamp == stamp) {
      return cached.extensions;
    }
    // Cache miss: scan the project and index results by package name for
    // discoveredExtension() (used when resolving package: template URIs).
    final List<DiscoveredProjectExtension> found = await finder.findProjectExtensions(
      includeWorkspaceMembers: includeWorkspaceMembers,
      startDirectory: startDir,
    );
    for (final ext in found) {
      if (_discoveredByPackageName[ext.name] != ext) {
        _cachedCapabilitiesByName.remove(ext.name);
        _failedExtensionNames.remove(ext.name);
      }
      _discoveredByPackageName[ext.name] = ext;
    }
    final unmodifiableFound = List<DiscoveredProjectExtension>.unmodifiable(found);
    // Cache both empty and non-empty results with the pre-scan stamp so
    // unchanged projects are not rescanned, while creating, removing, or
    // rewriting package_config.json (for example, via pub.get()) invalidates
    // the entry.
    _discoveredCache[cacheKey] = (extensions: unmodifiableFound, stamp: stamp);
    return unmodifiableFound;
  }

  /// Ensures entrypoints and discovered project extensions matching
  /// [requiredServices] are compiled and initialized.
  ///
  /// Passing `null` for [requiredServices] initializes all services. When
  /// [startDir] is `null`, discovery defaults to the current working directory.
  /// [includeWorkspaceMembers] only takes effect at a Pub workspace root.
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
  }) => _runSerializedInit(
    () => _doInitialize(
      includeWorkspaceMembers: includeWorkspaceMembers,
      requiredServices: requiredServices,
      startDir: startDir,
    ),
  );

  // Chain calls with Completer<void> because callers pass varying
  // requiredServices, includeWorkspaceMembers, and startDir and may re-run
  // after pub get; each call must serialize without skipping work or
  // double-spawning. Completing in finally keeps _initFuture non-null (for
  // disable()/initialize() asserts) and settled without error (so dispose() and
  // later callers can await it while errors still propagate to the caller).
  Future<void> _runSerializedInit(Future<void> Function() action) async {
    if (_isDisposed) {
      return;
    }
    final Future<void>? previous = _initFuture;
    final completer = Completer<void>();
    _initFuture = completer.future;
    try {
      if (previous != null) {
        await previous;
        if (_isDisposed) {
          return;
        }
      }
      await action();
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
      if (!_isDisposed) {
        _isInitialized = true;
        _markServicesLoaded(requiredServices);
      }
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
      _markServicesLoaded(requiredServices);
    }
  }

  void _markServicesLoaded(Set<String>? requiredServices) {
    if (requiredServices == null ||
        requiredServices.contains(DiagnosticsExtension.serviceNamespace)) {
      _diagnosticsLoaded = true;
    }
    if (requiredServices == null ||
        requiredServices.contains(ConfigurationExtension.serviceNamespace)) {
      _configurationLoaded = true;
    }
    if (requiredServices == null || requiredServices.contains(DeviceService.serviceNamespace)) {
      _devicesLoaded = true;
    }
  }

  Future<void> _initializeExtension(
    DiscoveredProjectExtension ext, {
    Set<String>? requiredServices,
  }) async {
    // Skip already-connected or previously failed extensions.
    if (_discovery.connections.any((ExtensionConnection c) => c.extensionName == ext.name) ||
        _failedExtensionNames.contains(ext.name)) {
      return;
    }
    final ToolExtensionCapabilities? remembered = _cachedCapabilitiesByName[ext.name];
    if (remembered != null && !_isCompatible(ext, remembered, requiredServices)) {
      return;
    }

    try {
      // Compile or reuse the .dill and skip incompatible cached capabilities.
      final ExtensionKernelCompiler? compiler = _kernelCompiler;
      final CompiledExtensionKernel? compiled = compiler != null
          ? await compiler.compile(ext)
          : null;
      if (_isDisposed) {
        return;
      }
      final ToolExtensionCapabilities? cachedCapabilities = compiled?.cachedCapabilities;
      if (cachedCapabilities != null) {
        _cachedCapabilitiesByName[ext.name] = cachedCapabilities;
        if (!_isCompatible(ext, cachedCapabilities, requiredServices)) {
          return;
        }
      }
      // Spawn from the compiled .dill or raw entrypoint.
      final ExtensionConnection connection = await _uriSpawner(
        compiled?.dillUri ?? ext.entrypointUri,
        extensionName: ext.name,
        logger: _logger,
        packageConfigUri: ext.packageConfigUri,
      );
      _cachedCapabilitiesByName[ext.name] = connection.capabilities;
      // Persist capabilities after a cold or invalidated compile.
      if (!_isDisposed &&
          compiler != null &&
          compiled != null &&
          compiled.cachedCapabilities == null) {
        try {
          await compiler.writeCachedCapabilities(
            ext,
            connection.capabilities,
            buildToken: compiled.buildToken,
          );
        } on Object {
          await connection.dispose();
          rethrow;
        }
      }
      // Register if supported on the host platform.
      await _registerIfSupported(connection);
    } on Object catch (error) {
      // Record failure so remaining extensions still initialize.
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
    await _runSerializedInit(() async {
      await _spawnEntryPoints(entryPoints);
      await _ensureServiceClients(null);
      if (!_isDisposed) {
        _isInitialized = true;
        _markServicesLoaded(null);
      }
    });
  }

  Future<void> _spawnEntryPoints(List<ExtensionEntryPoint> entryPoints) async {
    _logger.printTrace(
      'ExtensionManager initializing for platform "$hostPlatformName" with ${entryPoints.length} entrypoint(s).',
    );
    for (final entryPoint in entryPoints) {
      if (_isDisposed) {
        return;
      }
      // ignore: invalid_use_of_visible_for_testing_member, only reachable from @visibleForTesting entrypoints.
      final ExtensionConnection connection = await ExtensionConnection.spawn(
        entryPoint,
        logger: _logger,
      );
      await _registerIfSupported(connection);
    }
  }

  Future<void> _registerIfSupported(ExtensionConnection connection) async {
    if (_isDisposed) {
      await connection.dispose();
      return;
    }
    if (_supportsHostPlatform(connection.capabilities)) {
      _logger.printTrace(
        'Extension "${connection.extensionName}" supported on host platform "$hostPlatformName"; registering.',
      );
      _registerConnection(connection);
      return;
    }
    _logger.printTrace(
      'Extension "${connection.extensionName}" does not support host platform "$hostPlatformName" '
      '(supported platforms: ${connection.capabilities.supportedPlatforms}); disposing connection.',
    );
    await connection.dispose();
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
      _diagnosticsLoaded || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called with '
      '"${DiagnosticsExtension.serviceNamespace}" (or null) before accessing diagnosticsExtensions.',
    );
    return _isDisposed
        ? const <DiagnosticsExtension>[]
        : List<DiagnosticsExtension>.unmodifiable(_diagnosticsExtensions);
  }

  /// Active [ConfigurationExtension] proxies for extensions supporting `'config'`.
  List<ConfigurationExtension> get configurationExtensions {
    assert(
      _configurationLoaded || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called with '
      '"${ConfigurationExtension.serviceNamespace}" (or null) before accessing '
      'configurationExtensions.',
    );
    return _isDisposed
        ? const <ConfigurationExtension>[]
        : List<ConfigurationExtension>.unmodifiable(_configurationExtensions);
  }

  /// Active [DeviceService] proxies for extensions supporting `'device'`.
  List<DeviceService> get deviceExtensions {
    assert(
      _devicesLoaded || _isDisposed,
      'ExtensionManager.ensureInitialized() must be called with '
      '"${DeviceService.serviceNamespace}" (or null) before accessing deviceExtensions.',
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
