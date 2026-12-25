// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide BuildMode, Category;
import 'package:flutter_tools_core/json.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:meta/meta.dart';
import 'package:path/path.dart' show Style; // flutter_ignore: package_path_import

import '../application_package.dart';
import '../artifacts.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../build_info.dart';
import '../build_system/targets/extension.dart';
import '../cache.dart';
import '../device.dart';
import '../device_port_forwarder.dart';
import '../emulator.dart';
import '../project.dart';
import '../vmservice.dart';
import 'extension_artifact_manager.dart';
import 'extension_build_manager.dart';
import 'extension_discovery.dart';
import 'extension_manager.dart';

/// An [ApplicationPackage] representing an application targeting a custom tool
/// extension device.
class ExtensionBackedApplicationPackage extends ApplicationPackage {
  ExtensionBackedApplicationPackage({required super.id, this.bundleUri});

  /// Expected application bundle `file:` [Uri] resolved by the owning
  /// extension, or `null` when the bundle location cannot be determined without
  /// building.
  final Uri? bundleUri;

  @override
  String get name => id;
}

/// A prebuilt [ExtensionBackedApplicationPackage] supplied via
/// `--use-application-binary`.
class PrebuiltExtensionBackedApplicationPackage extends ExtensionBackedApplicationPackage
    implements PrebuiltApplicationPackage {
  PrebuiltExtensionBackedApplicationPackage({
    required this.applicationPackage,
    required super.id,
    required Uri super.bundleUri,
    required this.name,
  });

  @override
  final FileSystemEntity applicationPackage;

  @override
  final String name;
}

/// A host-side [DeviceService] client adapter delegating RPC queries to an [ExtensionConnection].
final class ExtensionDeviceClient extends DeviceService {
  /// Creates an [ExtensionDeviceClient] wrapping the host [connection].
  ExtensionDeviceClient(this.connection, {required this._logger});

  /// The active extension isolate connection.
  final ExtensionConnection connection;
  final Logger _logger;

  Future<List<TargetDevice>> _fetchDevices() async {
    _logger.printTrace(
      'ExtensionDeviceClient fetching devices via RPC ("${DeviceService.getDevicesMethod}")...',
    );
    final Object? rawResult = await connection
        .sendRequest(DeviceService.getDevicesMethod)
        .timeout(const Duration(seconds: 5));
    final List<TargetDevice> devices = TargetDevice.listFromJson(rawResult);
    _logger.printTrace('ExtensionDeviceClient received ${devices.length} device(s) via RPC.');
    return devices;
  }

  @override
  Future<List<TargetDevice>> getDevices() async {
    try {
      return await _fetchDevices();
    } on ToolExtensionException catch (err) {
      _logger.printWarning('Extension "${connection.extensionName}": ${err.message}');
    } on Object catch (err, stack) {
      _logger.printTrace('ExtensionDeviceClient failed to get devices: $err\n$stack');
    }
    return const <TargetDevice>[];
  }

  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async {
    _logger.printTrace(
      'ExtensionDeviceClient checking project support for "$deviceId" via RPC '
      '("${DeviceService.isSupportedForProjectMethod}")...',
    );
    try {
      final Object? rawResult = await connection.sendRequest(
        DeviceService.isSupportedForProjectMethod,
        params: <String, Object?>{
          DeviceService.deviceIdParam: deviceId,
          DeviceService.projectParam: project.toMap(),
        },
      );
      if (rawResult case final bool supported) {
        return supported;
      }
    } on ToolExtensionException catch (err) {
      _logger.printWarning('Extension "${connection.extensionName}": ${err.message}');
    } on Object catch (err, stack) {
      _logger.printTrace(
        'ExtensionDeviceClient failed to check project support for "$deviceId": $err\n$stack',
      );
    }
    return false;
  }

  @override
  Future<String?> getEmulatorPlatform() async {
    _logger.printTrace(
      'ExtensionDeviceClient fetching emulator platform via RPC '
      '("${DeviceService.getEmulatorPlatformMethod}")...',
    );
    final Object? rawResult = await connection.sendRequest(DeviceService.getEmulatorPlatformMethod);
    return switch (rawResult) {
      null => null,
      final String platform => platform,
      _ => throw FormatException(
        'Expected String or null from ${DeviceService.getEmulatorPlatformMethod}, '
        'got ${rawResult.runtimeType}.',
      ),
    };
  }

  @override
  Future<List<TargetEmulator>> getEmulators() async {
    _logger.printTrace(
      'ExtensionDeviceClient fetching emulators via RPC ("${DeviceService.getEmulatorsMethod}")...',
    );
    final Object? rawResult = await connection.sendRequest(DeviceService.getEmulatorsMethod);
    final List<TargetEmulator> emulators = TargetEmulator.listFromJson(rawResult);
    _logger.printTrace('ExtensionDeviceClient received ${emulators.length} emulator(s) via RPC.');
    return emulators;
  }

  @override
  Future<void> launchEmulator({required String emulatorId, bool coldBoot = false}) async {
    _logger.printTrace(
      'ExtensionDeviceClient launching emulator "$emulatorId" (coldBoot: $coldBoot) via RPC '
      '("${DeviceService.launchEmulatorMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.launchEmulatorMethod,
      params: <String, Object?>{
        DeviceService.emulatorIdParam: emulatorId,
        DeviceService.coldBootParam: coldBoot,
      },
      // Launching an emulator may wait on external simulator startup.
      timeout: null,
    );
  }

  @override
  Future<TargetEmulator> createEmulator({String? name}) async {
    final String? normalizedName = name != null && name.isNotEmpty ? name : null;
    _logger.printTrace(
      'ExtensionDeviceClient creating emulator (name: $normalizedName) via RPC '
      '("${DeviceService.createEmulatorMethod}")...',
    );
    final Object? rawResult = await connection.sendRequest(
      DeviceService.createEmulatorMethod,
      params: <String, Object?>{DeviceService.emulatorNameParam: ?normalizedName},
      // Creating an emulator image or instance may exceed the default RPC timeout.
      timeout: null,
    );
    if (rawResult is! Map<String, Object?>) {
      throw FormatException(
        'Expected Map<String, Object?> from ${DeviceService.createEmulatorMethod}, '
        'got ${rawResult.runtimeType}.',
      );
    }
    return TargetEmulator.fromJson(rawResult);
  }

  @override
  Future<ExtensionApplicationPackage?> resolveApplication(
    ExtensionApplicationResolutionContext context,
  ) async {
    _logger.printTrace(
      'ExtensionDeviceClient resolving application for "${context.deviceId}" via RPC '
      '("${DeviceService.resolveApplicationMethod}")...',
    );
    final Object? rawResult = await connection.sendRequest(
      DeviceService.resolveApplicationMethod,
      params: context.toMap(),
    );
    if (rawResult == null) {
      return null;
    }
    if (rawResult case final Map<String, Object?> map) {
      return ExtensionApplicationPackage.fromJson(map);
    }
    throw FormatException(
      'ExtensionDeviceClient received invalid response for '
      '"${DeviceService.resolveApplicationMethod}": expected Map<String, Object?> or null, '
      'got ${rawResult.runtimeType}.',
    );
  }

  @override
  Future<void> installApp({
    required Uri bundleUri,
    required String deviceId,
    bool prebuiltApplication = false,
  }) async {
    _logger.printTrace(
      'ExtensionDeviceClient installing app "$bundleUri" on "$deviceId" via RPC '
      '("${DeviceService.installAppMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.installAppMethod,
      params: <String, Object?>{
        DeviceService.bundleUriParam: bundleUri.toString(),
        DeviceService.deviceIdParam: deviceId,
        if (prebuiltApplication) DeviceService.prebuiltApplicationParam: prebuiltApplication,
      },
      // Installing an application bundle on a target device can take arbitrarily
      // long depending on bundle size and transport speed, so do not apply a
      // fixed timeout.
      timeout: null,
    );
  }

  @override
  Future<void> uninstallApp({required String appId, required String deviceId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient uninstalling app "$appId" from "$deviceId" via RPC '
      '("${DeviceService.uninstallAppMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.uninstallAppMethod,
      params: <String, Object?>{
        DeviceService.appIdParam: appId,
        DeviceService.deviceIdParam: deviceId,
      },
      // Uninstalling an application on a target device can take arbitrarily long
      // depending on device state and transport speed, so do not apply a fixed
      // timeout.
      timeout: null,
    );
  }

  @override
  Future<bool> isAppInstalled({required String appId, required String deviceId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient checking if app "$appId" is installed on "$deviceId" via RPC '
      '("${DeviceService.isAppInstalledMethod}")...',
    );
    final Object? rawResult = await connection.sendRequest(
      DeviceService.isAppInstalledMethod,
      params: <String, Object?>{
        DeviceService.appIdParam: appId,
        DeviceService.deviceIdParam: deviceId,
      },
    );
    if (rawResult case final bool installed) {
      return installed;
    }
    throw FormatException(
      'ExtensionDeviceClient received invalid response for '
      '"${DeviceService.isAppInstalledMethod}": expected bool, got ${rawResult.runtimeType}.',
    );
  }

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {
    _logger.printTrace(
      'ExtensionDeviceClient launching app "$appId" ("$executableUri") on "$deviceId" via RPC '
      '("${DeviceService.launchAppMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.launchAppMethod,
      params: <String, Object?>{
        DeviceService.appIdParam: appId,
        DeviceService.debuggingOptionsParam: debuggingOptions.toMap(),
        DeviceService.deviceIdParam: deviceId,
        DeviceService.executableUriParam: executableUri.toString(),
        if (prebuiltApplication) DeviceService.prebuiltApplicationParam: prebuiltApplication,
      },
      // Launching an application may install a bundle or wait on target
      // startup, so do not apply a fixed timeout.
      timeout: null,
    );
  }

  @override
  Future<Uri?> getVmServiceUri({required String deviceId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient getting VM Service URI for "$deviceId" via RPC '
      '("${DeviceService.getVmServiceUriMethod}")...',
    );
    try {
      final Object? rawResult = await connection.sendRequest(
        DeviceService.getVmServiceUriMethod,
        params: <String, Object?>{DeviceService.deviceIdParam: deviceId},
        // TODO(bkonyi): Support heartbeat / liveness monitoring for long-running RPCs,
        // https://github.com/flutter/flutter/issues/193955.
        timeout: null,
      );
      if (rawResult case {DeviceService.vmServiceUriKey: final String uriStr}) {
        final Uri? parsed = Uri.tryParse(uriStr);
        if (parsed != null) {
          return parsed;
        }
        _logger.printError(
          'ExtensionDeviceClient received invalid VM Service URI for "$deviceId": "$uriStr".',
        );
        return null;
      }
      if (rawResult case {DeviceService.vmServiceUriKey: null}) {
        return null;
      }
      _logger.printError(
        'ExtensionDeviceClient received invalid response for "${DeviceService.getVmServiceUriMethod}": '
        'expected Map with String or null "${DeviceService.vmServiceUriKey}", got ${rawResult.runtimeType}.',
      );
    } on ToolExtensionException catch (err) {
      _logger.printWarning('Extension "${connection.extensionName}": ${err.message}');
    } on Object catch (err, stack) {
      _logger.printError(
        'ExtensionDeviceClient failed to get VM Service URI for "$deviceId": $err',
      );
      _logger.printTrace('$stack');
    }
    return null;
  }

  @override
  Future<void> stopApp({required String deviceId, String? appId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient stopping app on "$deviceId" via RPC '
      '("${DeviceService.stopAppMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.stopAppMethod,
      params: <String, Object?>{
        DeviceService.appIdParam: ?appId,
        DeviceService.deviceIdParam: deviceId,
      },
      // Stopping an application may await process shutdown and port forwarding
      // teardown, so do not apply a fixed timeout.
      timeout: null,
    );
  }

  @override
  Future<void> startLogStream({required String deviceId, String? appId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient starting log stream for "$deviceId" via RPC '
      '("${DeviceService.startLogStreamMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.startLogStreamMethod,
      params: <String, Object?>{
        DeviceService.deviceIdParam: deviceId,
        DeviceService.appIdParam: ?appId,
      },
    );
  }

  @override
  Future<void> stopLogStream({required String deviceId}) async {
    _logger.printTrace(
      'ExtensionDeviceClient stopping log stream for "$deviceId" via RPC '
      '("${DeviceService.stopLogStreamMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.stopLogStreamMethod,
      params: <String, Object?>{DeviceService.deviceIdParam: deviceId},
    );
  }

  @override
  Future<void> takeScreenshot({required String deviceId, required Uri outputFileUri}) async {
    _logger.printTrace(
      'ExtensionDeviceClient taking screenshot on "$deviceId" to "$outputFileUri" via RPC '
      '("${DeviceService.takeScreenshotMethod}")...',
    );
    await connection.sendRequest(
      DeviceService.takeScreenshotMethod,
      params: <String, Object?>{
        DeviceService.deviceIdParam: deviceId,
        DeviceService.outputFileUriParam: outputFileUri.toString(),
      },
      // Capturing and transferring a screenshot from a target device may exceed
      // the default RPC timeout.
      timeout: null,
    );
  }
}

/// A [DeviceLogReader] that streams log lines from a tool extension isolate
/// via [DeviceService.logEntryNotificationMethod] notifications.
class ExtensionDeviceLogReader extends DeviceLogReader {
  ExtensionDeviceLogReader._({
    required this._connection,
    required this._deviceId,
    required this._deviceService,
    required this._logger,
    required this.name,
  }) {
    // Defer flushing buffered lines to a microtask so that if multiple
    // subscribers attach to the broadcast stream in the same synchronous turn,
    // all of them receive the initial buffered lines rather than only the first
    // subscriber that triggered onListen synchronously.
    _logLinesController = StreamController<String>.broadcast(
      onListen: () => scheduleMicrotask(_flushPendingLines),
    );
  }

  /// Creates an [ExtensionDeviceLogReader] and starts the device log stream on
  /// the extension isolate.
  static Future<ExtensionDeviceLogReader> create({
    required ExtensionConnection connection,
    required String deviceId,
    required DeviceService deviceService,
    required Logger logger,
    required String name,
    String? appId,
  }) async {
    final reader = ExtensionDeviceLogReader._(
      connection: connection,
      deviceId: deviceId,
      deviceService: deviceService,
      logger: logger,
      name: name,
    );
    await reader._startLogStream(appId: appId);
    return reader;
  }

  static const _maxPendingLines = 1000;

  final ExtensionConnection _connection;
  final String _deviceId;
  final DeviceService _deviceService;
  final Logger _logger;
  final _pendingLines = <String>[];

  @override
  final String name;

  late final StreamController<String> _logLinesController;
  StreamSubscription<Map<String, Object?>>? _notificationSubscription;
  bool _closeAfterFlush = false;
  bool _isDisposed = false;

  @override
  Stream<String> get logLines => _logLinesController.stream;

  void _flushPendingLines() {
    if (_isDisposed || _logLinesController.isClosed) {
      return;
    }
    if (_pendingLines.isNotEmpty) {
      _pendingLines.forEach(_logLinesController.add);
      _pendingLines.clear();
    }
    if (_closeAfterFlush) {
      unawaited(_logLinesController.close());
    }
  }

  Future<void> _startLogStream({String? appId}) async {
    try {
      _notificationSubscription = _connection
          .onNotification(DeviceService.logEntryNotificationMethod)
          .listen(
            (Map<String, Object?> params) {
              if (_isDisposed || _logLinesController.isClosed) {
                return;
              }
              if (params[DeviceService.deviceIdParam] == _deviceId) {
                if (params[DeviceService.lineKey] case final String line) {
                  if (_logLinesController.hasListener) {
                    _logLinesController.add(line);
                  } else if (_pendingLines.length < _maxPendingLines) {
                    _pendingLines.add(line);
                  }
                }
              }
            },
            onDone: () {
              if (_isDisposed || _logLinesController.isClosed) {
                return;
              }
              if (_pendingLines.isEmpty) {
                unawaited(_logLinesController.close());
              } else {
                _closeAfterFlush = true;
              }
            },
          );
      await _deviceService.startLogStream(deviceId: _deviceId, appId: appId);
    } on ToolExtensionException catch (error) {
      _logger.printWarning('Extension "${_connection.extensionName}": ${error.message}');
      await _cleanupOnStartFailure();
    } on Object catch (error) {
      _logger.printWarning('Failed to start log stream for extension device "$_deviceId": $error');
      await _cleanupOnStartFailure();
    }
  }

  Future<void> _cleanupOnStartFailure() async {
    if (!_isDisposed) {
      _isDisposed = true;
      await _notificationSubscription?.cancel();
      _notificationSubscription = null;
      if (!_logLinesController.isClosed) {
        await _logLinesController.close();
      }
    }
  }

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}

  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _pendingLines.clear();
    await _notificationSubscription?.cancel();
    _notificationSubscription = null;
    try {
      await _deviceService.stopLogStream(deviceId: _deviceId);
    } on Object {
      // Ignore errors when stopping log streams during disposal.
    }
    await _logLinesController.close();
  }
}

/// A host-side [DeviceDiscovery] mechanism that discovers devices registered by active extensions.
class ExtensionDevices extends PollingDeviceDiscovery {
  /// Creates an [ExtensionDevices] instance.
  ExtensionDevices({
    required this._extensionArtifactManager,
    required this._extensionBuildManager,
    required this._extensionManager,
    required this._fileSystem,
    required this._logger,
    this._artifacts,
    this._cache,
    this._config,
  }) : super('tool_extension');

  final Artifacts? _artifacts;
  final Cache? _cache;
  final Config? _config;
  final ExtensionArtifactManager _extensionArtifactManager;
  final ExtensionBuildManager _extensionBuildManager;
  final ExtensionManager _extensionManager;
  final FileSystem _fileSystem;
  final Logger _logger;
  final _devicesByKey = <(ExtensionConnection, String), ExtensionBackedDevice>{};
  final _diagnosticsByConnection = <ExtensionConnection, String>{};

  @override
  bool get supportsPlatform => true;

  @override
  bool get canListAnything => true;

  @override
  List<String> get wellKnownIds => const <String>[];

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    _logger.printTrace('ExtensionDevices polling active tool extension devices...');
    await _extensionManager.ensureInitialized(
      includeWorkspaceMembers: true,
      requiredServices: const <String>{DeviceService.serviceNamespace},
    );
    final List<DeviceService> deviceServices = _extensionManager.deviceExtensions;
    if (deviceServices.isEmpty) {
      _logger.printTrace('ExtensionDevices found 0 active device extensions.');
      _disposeCachedDevices();
      return <Device>[];
    }

    final List<(ExtensionDeviceClient, List<TargetDevice>?, String?)> devicesPerService =
        await Future.wait(
          deviceServices.whereType<ExtensionDeviceClient>().map((
            ExtensionDeviceClient service,
          ) async {
            try {
              final List<TargetDevice> devices = await service._fetchDevices();
              return (service, devices, null);
            } on ToolExtensionException catch (e) {
              final diagnostic = 'Extension "${service.connection.extensionName}": ${e.message}';
              _logger.printTrace(diagnostic);
              return (service, null, diagnostic);
            } on Object catch (e, st) {
              _logger.printTrace('Error querying device extension service: $e\n$st');
              return (service, null, null);
            }
          }),
        );

    final activeConnections = <ExtensionConnection>{};
    final failedConnections = <ExtensionConnection>{};
    final seenKeys = <(ExtensionConnection, String)>{};
    final targetDevices = <Device>[];
    for (final (ExtensionDeviceClient service, List<TargetDevice>? devices, String? diagnostic)
        in devicesPerService) {
      activeConnections.add(service.connection);
      if (devices == null) {
        failedConnections.add(service.connection);
        if (diagnostic != null) {
          _diagnosticsByConnection[service.connection] = diagnostic;
        } else {
          _diagnosticsByConnection.remove(service.connection);
        }
        continue;
      }
      _diagnosticsByConnection.remove(service.connection);
      for (final TargetDevice targetDevice in devices) {
        final (ExtensionConnection, String) key = (service.connection, targetDevice.id);
        if (!seenKeys.add(key)) {
          continue;
        }
        final ExtensionBackedDevice? existing = _devicesByKey[key];
        final ExtensionBackedDevice device;
        if (existing != null && !existing._disposed) {
          existing._targetDevice = targetDevice;
          device = existing;
        } else {
          device = ExtensionBackedDevice(
            artifactManager: _extensionArtifactManager,
            artifacts: _artifacts,
            buildManager: _extensionBuildManager,
            cache: _cache,
            config: _config,
            connection: service.connection,
            deviceService: service,
            fileSystem: _fileSystem,
            logger: _logger,
            targetDevice: targetDevice,
          );
          _devicesByKey[key] = device;
        }
        targetDevices.add(device);
      }
    }

    _diagnosticsByConnection.removeWhere(
      (ExtensionConnection connection, _) => !activeConnections.contains(connection),
    );
    final removedKeys = <(ExtensionConnection, String)>[
      for (final (ExtensionConnection connection, String deviceId) in _devicesByKey.keys)
        if (!seenKeys.contains((connection, deviceId)) && !failedConnections.contains(connection))
          (connection, deviceId),
    ];
    for (final key in removedKeys) {
      final ExtensionBackedDevice? removedDevice = _devicesByKey.remove(key);
      if (removedDevice != null) {
        unawaited(removedDevice.dispose());
      }
    }

    _logger.printTrace('ExtensionDevices retrieved ${targetDevices.length} target device(s).');
    return targetDevices;
  }

  void _disposeCachedDevices() {
    for (final ExtensionBackedDevice device in _devicesByKey.values) {
      unawaited(device.dispose());
    }
    _devicesByKey.clear();
    _diagnosticsByConnection.clear();
  }

  @override
  void dispose() {
    super.dispose();
    _disposeCachedDevices();
  }

  @override
  Future<List<String>> getDiagnostics() async => _diagnosticsByConnection.values.toList();
}

/// A host-side [Device] wrapper representing a target device backed by a tool extension.
class ExtensionBackedDevice extends Device {
  /// Creates an [ExtensionBackedDevice] wrapping a [TargetDevice].
  ExtensionBackedDevice({
    required this._artifactManager,
    required this._buildManager,
    required this.connection,
    required this._deviceService,
    required this._fileSystem,
    required super.logger,
    required this._targetDevice,
    this._artifacts,
    this._cache,
    this._config,
  }) : super(
         _targetDevice.id,
         category: _targetDevice.category,
         ephemeral: _targetDevice.ephemeral,
         platformType: PlatformType.custom,
       );

  final ExtensionArtifactManager _artifactManager;
  final Artifacts? _artifacts;
  final ExtensionBuildManager _buildManager;
  final Cache? _cache;
  final Config? _config;
  final ExtensionConnection connection;
  final DeviceService _deviceService;
  final FileSystem _fileSystem;
  TargetDevice _targetDevice;
  Future<ExtensionDeviceLogReader>? _logReader;
  bool _disposed = false;

  @override
  String get name => _targetDevice.name;

  /// Whether the target device supports standalone application installation
  /// management.
  bool get supportsInstall => _targetDevice.supportsInstall;

  @override
  Future<bool> isSupported() async => _targetDevice.isSupported;

  @override
  Future<bool> isSupportedForProject(FlutterProject flutterProject) => _deviceService
      .isSupportedForProject(deviceId: id, project: flutterProject.toExtensionProject());

  Future<ExtensionBuildTarget?> _findBuildTarget() async {
    final String? buildTargetName = _targetDevice.buildTarget;
    if (buildTargetName == null) {
      return null;
    }
    final List<ExtensionBuildTarget> targets = await _buildManager.getBuildTargets();
    return targets.where((ExtensionBuildTarget t) => t.name == buildTargetName).firstOrNull;
  }

  @override
  Future<bool> supportsRuntimeMode(BuildMode buildMode) async {
    final ExtensionBuildTarget? target = await _findBuildTarget();
    return target == null || target.supportedBuildModes.contains(buildMode);
  }

  @override
  Future<CpuArch> get cpuArch async => CpuArch.unknown;

  @override
  Future<String> get sdkNameAndVersion async =>
      _targetDevice.sdkNameAndVersion ?? 'Tool Extension Device';

  @override
  Future<String> get targetPlatformDisplayName async => _targetDevice.targetPlatform ?? 'custom';

  @override
  Future<TargetPlatform> get targetPlatform async {
    final String? platformName = _targetDevice.targetPlatform;
    if (platformName != null) {
      try {
        return TargetPlatform.fromName(platformName);
      } on Object {
        // Fall through if unrecognized target platform name supplied.
      }
    }
    return TargetPlatform.unsupported;
  }

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Future<String?> get emulatorId async => null;

  @override
  DevicePortForwarder? get portForwarder => null;

  /// Resolves an [ApplicationPackage] for this device via
  /// [DeviceService.resolveApplication].
  ///
  /// Falls back to the project's `pubspec.yaml` `name` as `id` and
  /// [applicationBinary] as `bundleUri` when `resolveApplication` returns `null`
  /// or fails with JSON-RPC `-32601` (`METHOD_NOT_FOUND`).
  Future<ApplicationPackage?> resolveApplicationPackage({
    File? applicationBinary,
    BuildInfo? buildInfo,
  }) async {
    final FlutterProject project = FlutterProject.current(
      _fileSystem,
      config: _config,
      logger: logger,
    );

    final Uri? applicationBinaryUri = applicationBinary != null
        ? _resolveArtifactUri(_fileSystem, applicationBinary)
        : null;
    final BuildMode buildMode = buildInfo?.mode ?? BuildMode.debug;
    final String? rawFlavor = buildInfo?.flavor;
    String? flavor = rawFlavor != null && rawFlavor.isNotEmpty ? rawFlavor : null;
    if (applicationBinary == null && flavor != null) {
      final ExtensionBuildTarget? target = await _findBuildTarget();
      if (target != null && !target.supportsFlavors) {
        flavor = null;
      }
    }

    ExtensionApplicationPackage? resolved;
    try {
      final context = ExtensionApplicationResolutionContext(
        applicationBinaryUri: applicationBinaryUri,
        buildMode: buildMode,
        deviceId: id,
        flavor: flavor,
        project: project.toExtensionProject(),
      );
      resolved = await _deviceService.resolveApplication(context);
    } on Object catch (err, stack) {
      if (err is json_rpc.RpcException && err.code == error_code.METHOD_NOT_FOUND) {
        logger.printTrace(
          'Extension "${connection.extensionName}" does not implement '
          '"${DeviceService.resolveApplicationMethod}"; falling back to pubspec app name.',
        );
      } else {
        logger.printError(_formatDeviceError('Failed to resolve application for "$id"', err));
        logger.printTrace('$stack');
        return null;
      }
    }

    final String appId = resolved?.appId ?? project.manifest.appName;
    if (appId.isEmpty) {
      logger.printError(
        'Could not determine application ID for "$id": extension "${connection.extensionName}" '
        'did not return an appId and pubspec.yaml has an empty "name".',
      );
      return null;
    }
    final Uri? bundleUri = resolved?.bundleUri ?? applicationBinaryUri;

    if (applicationBinary != null) {
      final Uri resolvedBundleUri = bundleUri!;
      final FileSystemEntity? artifactEntity = _resolveArtifactEntity(
        _fileSystem,
        resolvedBundleUri,
      );
      if (artifactEntity == null) {
        logger.printError(
          'Extension "${connection.extensionName}" returned an unsupported bundle URI '
          'for "$id": $resolvedBundleUri',
        );
        return null;
      }
      return PrebuiltExtensionBackedApplicationPackage(
        applicationPackage: artifactEntity,
        bundleUri: resolvedBundleUri,
        id: appId,
        name: applicationBinary.basename,
      );
    }
    return ExtensionBackedApplicationPackage(bundleUri: bundleUri, id: appId);
  }

  /// Returns the cached log reader for this device, keeping its initial [app]
  /// ID scope for the lifetime of the reader.
  @override
  Future<DeviceLogReader> getLogReader({ApplicationPackage? app, bool includePastLogs = false}) {
    if (_disposed) {
      return Future<DeviceLogReader>.value(NoOpDeviceLogReader(name));
    }
    return _logReader ??= ExtensionDeviceLogReader.create(
      connection: connection,
      deviceId: id,
      deviceService: _deviceService,
      logger: logger,
      name: name,
      appId: app != null && app.id.isNotEmpty ? app.id : null,
    );
  }

  @override
  void clearLogs() {}

  @override
  Future<void> dispose() async {
    _disposed = true;
    final Future<ExtensionDeviceLogReader>? logReaderFuture = _logReader;
    _logReader = null;
    try {
      final ExtensionDeviceLogReader? reader = await logReaderFuture;
      await reader?.dispose();
    } on Object {
      // Ignore errors if log reader creation failed.
    }
  }

  @override
  Future<bool> isLatestBuildInstalled(ApplicationPackage app) async => false;

  /// Returns the existing application bundle `file:` [Uri] for [app], or logs
  /// an actionable error and returns `null` if the bundle does not exist on
  /// disk.
  Uri? installBundleUri(ApplicationPackage app) {
    final Uri? bundleUri = app is ExtensionBackedApplicationPackage ? app.bundleUri : null;
    final String? bundlePath = bundleUri != null && bundleUri.isValidArtifactUri
        ? _tryFromFileUri(_fileSystem, bundleUri)
        : null;
    if (bundlePath != null &&
        (_fileSystem.isFileSync(bundlePath) || _fileSystem.isDirectorySync(bundlePath))) {
      return bundleUri;
    }
    if (app is PrebuiltApplicationPackage) {
      logger.printError(
        'The path passed to "--use-application-binary" does not exist'
        '${bundlePath != null ? ': $bundlePath.' : '.'}',
      );
      return null;
    }
    final String? buildTarget = _targetDevice.buildTarget;
    final buildHint = buildTarget != null
        ? 'Run "flutter build $buildTarget" first, or pass "--use-application-binary".'
        : 'Build the application first, or pass "--use-application-binary".';
    logger.printError(
      'Application bundle for "${app.id}" was not found'
      '${bundlePath != null ? ' at $bundlePath' : ''}. $buildHint',
    );
    return null;
  }

  // `isValidArtifactUri` permits Windows UNC `file:` URIs (`file://server/share/...`),
  // which `package:path`'s POSIX `fromUri` silently strips of their host authority
  // (turning `file://server/share/app.pkg` into `/share/app.pkg`). Reject
  // host-bearing URIs on non-Windows hosts instead of resolving the wrong path.
  static String? _tryFromFileUri(FileSystem fs, Uri uri) =>
      uri.host.isNotEmpty && fs.path.style != Style.windows ? null : fs.path.fromUri(uri);

  static Uri _resolveArtifactUri(FileSystem fs, File entity) {
    final String normalizedPath = fs.path.normalize(entity.absolute.path);
    return fs.isDirectorySync(normalizedPath)
        ? fs.directory(normalizedPath).uri
        : fs.file(normalizedPath).uri;
  }

  static FileSystemEntity? _resolveArtifactEntity(FileSystem fs, Uri uri) {
    final String? path = _tryFromFileUri(fs, uri);
    if (path == null) {
      return null;
    }
    if (uri.path.endsWith('/') || fs.isDirectorySync(path)) {
      return fs.directory(path);
    }
    return fs.file(path);
  }

  String _formatDeviceError(String summary, Object error) {
    final String detail = _extractErrorDetail(error);
    return detail.isEmpty
        ? '$summary ("${connection.extensionName}").'
        : '$summary ("${connection.extensionName}"): $detail';
  }

  @override
  Future<bool> installApp(ApplicationPackage app, {String? userIdentifier}) async {
    if (!supportsInstall) {
      return true;
    }
    final Uri? bundleUri = installBundleUri(app);
    if (bundleUri == null) {
      return false;
    }
    try {
      await _deviceService.installApp(
        bundleUri: bundleUri,
        deviceId: id,
        prebuiltApplication: app is PrebuiltApplicationPackage,
      );
      return true;
    } on Object catch (err, stack) {
      logger.printError(
        _formatDeviceError('Failed to install application "${app.id}" on "$id"', err),
      );
      logger.printTrace('$stack');
      return false;
    }
  }

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage package, {
    required DebuggingOptions debuggingOptions,
    bool ipv6 = false,
    String? mainPath,
    Map<String, Object?>? platformArgs,
    bool prebuiltApplication = false,
    String? route,
    String? userIdentifier,
  }) async {
    // Only skip the extension build for a prebuilt package: callers such as
    // FlutterDriverService set [prebuiltApplication] on launch retries, but
    // non-prebuilt packages are not guaranteed to have a known bundle URI.
    final isPrebuilt = package is PrebuiltExtensionBackedApplicationPackage;
    final Uri? executableUri = isPrebuilt
        ? installBundleUri(package)
        : await _buildApplicationExecutableUri(
            buildInfo: debuggingOptions.buildInfo,
            mainPath: mainPath,
          );
    if (executableUri == null) {
      return LaunchResult.failed();
    }

    final bool debuggingEnabled = debuggingOptions.debuggingEnabled;
    final traceStartup = platformArgs?['trace-startup'] == true;
    try {
      await _deviceService.launchApp(
        appId: package.id,
        debuggingOptions: ExtensionDebuggingOptions(
          buildMode: debuggingOptions.buildInfo.mode,
          dartEntrypointArgs: debuggingOptions.dartEntrypointArgs,
          debuggingEnabled: debuggingEnabled,
          deviceVmServicePort: debuggingOptions.deviceVmServicePort,
          engineSwitches: debuggingOptions.computeFlutterEngineSwitches(
            route: route,
            traceStartup: traceStartup,
          ),
          hostVmServicePort: debuggingOptions.hostVmServicePort,
          route: route,
          uninstallFirst: debuggingOptions.uninstallFirst,
        ),
        deviceId: id,
        executableUri: executableUri,
        prebuiltApplication: isPrebuilt,
      );
    } on Object catch (e, stack) {
      logger.printError(_formatDeviceError('Failed to launch application on $name', e));
      logger.printTrace('$stack');
      return LaunchResult.failed();
    }

    if (debuggingEnabled) {
      final Uri? vmServiceUri = await _deviceService.getVmServiceUri(deviceId: id);
      if (vmServiceUri == null) {
        logger.printError('Error waiting for a debug connection.');
        return LaunchResult.failed();
      }
      return LaunchResult.succeeded(vmServiceUri: vmServiceUri);
    }

    return LaunchResult.succeeded();
  }

  Future<Uri?> _buildApplicationExecutableUri({
    required BuildInfo buildInfo,
    required String? mainPath,
  }) async {
    final BuildMode buildMode = buildInfo.mode;
    final String? buildTargetName = _targetDevice.buildTarget;
    if (buildTargetName == null) {
      logger.printError('Device $name does not specify a buildTarget for launching applications.');
      return null;
    }

    final Directory projectDir = _fileSystem.currentDirectory;
    final String targetMainPath = _fileSystem
        .file(mainPath ?? _fileSystem.path.join('lib', 'main.dart'))
        .absolute
        .path;
    logger.printTrace('Building application using extension target "$buildTargetName"...');

    final ExtensionBuildTarget? target = await _findBuildTarget();
    if (target == null) {
      logger.printError('No tool extension provides build target "$buildTargetName" for $name.');
      return null;
    }
    if (!target.supportedBuildModes.contains(buildMode)) {
      final String supportedModes = target.supportedBuildModes
          .map((BuildMode m) => m.cliName)
          .join(', ');
      logger.printError(
        'Build mode "${buildMode.cliName}" is not supported by build target "$buildTargetName". '
        'Supported modes: $supportedModes.',
      );
      return null;
    }
    final String? devicePlatform = _targetDevice.targetPlatform;
    if (devicePlatform != null) {
      if (target.targetPlatforms.isNotEmpty) {
        if (!target.targetPlatforms.contains(devicePlatform)) {
          logger.printError(
            'Target platform "$devicePlatform" for device $name is not supported by build target '
            '"$buildTargetName". Supported platforms: ${target.targetPlatforms.join(', ')}.',
          );
          return null;
        }
      } else if (!ExtensionBuildTarget.isValidTargetPlatform(devicePlatform)) {
        logger.printError(
          'Target platform "$devicePlatform" for device $name is not a valid single path segment.',
        );
        return null;
      }
    }
    final String? flavor = buildInfo.flavor;
    if (!target.supportsFlavors && flavor != null && flavor.isNotEmpty) {
      logger.printWarning(
        'Build target "$buildTargetName" does not support flavors; ignoring flavor "$flavor".',
      );
    }

    final Directory buildOutputDir = projectDir.childDirectory(
      _config != null ? getBuildDirectory(_config, _fileSystem) : 'build',
    );
    final String? selectedTargetPlatform = devicePlatform ?? target.targetPlatforms.firstOrNull;
    final Directory outputDir = resolveExtensionOutputDir(
      buildMode: buildMode,
      buildOutputDir: buildOutputDir,
      fileSystem: _fileSystem,
      projectDir: projectDir,
      target: target,
      targetPlatform: selectedTargetPlatform,
    );
    final Map<String, ResolvedExtensionArtifact> extensionArtifacts = await _artifactManager
        .ensureArtifactsDownloaded(
          artifactNames: customArtifactNamesForBuildTarget(target),
          extensionName: _buildManager.extensionNameForBuildTarget(buildTargetName),
          targetPlatforms: selectedTargetPlatform != null ? <String>{selectedTargetPlatform} : null,
        );
    final Map<String, String> resolvedArtifacts = _artifacts != null
        ? resolveExtensionBuildTargetArtifacts(
            artifacts: _artifacts,
            buildMode: buildMode,
            extensionArtifacts: extensionArtifacts,
            target: target,
            targetPlatform: selectedTargetPlatform,
          )
        : <String, String>{
            for (final MapEntry(:String key, :ResolvedExtensionArtifact value)
                in extensionArtifacts.entries)
              key: value.path,
          };

    final String flutterRootPath = _cache?.flutterRoot ?? projectDir.path;
    final FlutterProject project = FlutterProject.current(
      _fileSystem,
      config: _config,
      logger: logger,
    );

    final ExtensionBuildResult result;
    try {
      result = await _buildManager.build(
        context: createExtensionBuildContext(
          buildInfo: buildInfo,
          defaultBuildName: project.manifest.buildName,
          defaultBuildNumber: project.manifest.buildNumber,
          fileSystem: _fileSystem,
          flutterRoot: _fileSystem.directory(flutterRootPath).uri,
          includeFlavor: target.supportsFlavors,
          mainPath: targetMainPath,
          outputDir: outputDir,
          projectDir: projectDir,
          resolvedArtifacts: resolvedArtifacts,
          targetDeviceId: id,
          targetPlatform: selectedTargetPlatform,
        ),
        targetName: buildTargetName,
      );
    } on ToolExtensionException catch (e) {
      logger.printError(e.message.isNotEmpty ? 'Build failed: ${e.message}' : 'Build failed.');
      return null;
    }
    final Uri? builtExecutableUri = result.executableUri;
    if (builtExecutableUri == null || !builtExecutableUri.isValidArtifactUri) {
      logger.printError(
        'Extension build target "$buildTargetName" did not return a valid executableUri.',
      );
      return null;
    }
    return builtExecutableUri;
  }

  @override
  bool get supportsScreenshot => _targetDevice.supportsScreenshot;

  @override
  Future<void> takeScreenshot(File outputFile) async {
    if (!supportsScreenshot) {
      throwToolExit('Screenshot not supported for $displayName.');
    }
    try {
      await _deviceService.takeScreenshot(deviceId: id, outputFileUri: outputFile.absolute.uri);
    } on Object catch (error, stackTrace) {
      logger.printTrace(
        'ExtensionBackedDevice failed to take screenshot on "$id": $error\n$stackTrace',
      );
      throwToolExit(_formatDeviceError('Failed to take screenshot on "$id"', error));
    }
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    final String? appId = app != null && app.id.isNotEmpty ? app.id : null;
    try {
      await _deviceService.stopApp(appId: appId, deviceId: id);
      return true;
    } on Object catch (e, stack) {
      logger.printError(_formatDeviceError('Failed to stop application on $name', e));
      logger.printTrace('$stack');
      return false;
    }
  }

  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async {
    if (!supportsInstall) {
      return true;
    }
    try {
      await _deviceService.uninstallApp(appId: app.id, deviceId: id);
      return true;
    } on Object catch (err, stack) {
      logger.printError(
        _formatDeviceError('Failed to uninstall application "${app.id}" from "$id"', err),
      );
      logger.printTrace('$stack');
      return false;
    }
  }

  @override
  Future<bool> isAppInstalled(ApplicationPackage app, {String? userIdentifier}) async {
    if (!supportsInstall) {
      return false;
    }
    try {
      return await _deviceService.isAppInstalled(appId: app.id, deviceId: id);
    } on Object catch (err, stack) {
      logger.printError(
        _formatDeviceError('Failed to check if application "${app.id}" is installed on "$id"', err),
      );
      logger.printTrace('$stack');
      return false;
    }
  }
}

/// A host-side [Emulator] wrapper representing a target emulator backed by a tool extension.
@immutable
class ExtensionEmulator extends Emulator {
  /// Creates an [ExtensionEmulator] wrapping a [TargetEmulator].
  ExtensionEmulator({
    required this._deviceService,
    required this._logger,
    required TargetEmulator targetEmulator,
  }) : _targetEmulator = targetEmulator,
       super(targetEmulator.id, true);

  final DeviceService _deviceService;
  final Logger _logger;
  final TargetEmulator _targetEmulator;

  @override
  String get name => _targetEmulator.name;

  @override
  String? get manufacturer => _targetEmulator.manufacturer;

  @override
  Category get category => _targetEmulator.category ?? Category.other;

  @override
  PlatformType get platformType => PlatformType.custom;

  @override
  Future<void> launch({bool coldBoot = false}) async {
    try {
      await _deviceService.launchEmulator(emulatorId: id, coldBoot: coldBoot);
    } on Object catch (err, stack) {
      _logger.printTrace('$stack');
      final String prefix = ExtensionEmulators._extensionErrorPrefix(_deviceService);
      final String detail = _extractErrorDetail(err);
      throwToolExit(
        detail.isEmpty
            ? '${prefix}Failed to launch emulator "$id".'
            : '${prefix}Failed to launch emulator "$id": $detail',
      );
    }
  }
}

/// A host-side [EmulatorDiscovery] mechanism that discovers emulators registered by active extensions.
class ExtensionEmulators extends EmulatorDiscovery {
  ExtensionEmulators({required this._extensionManager, required this._logger});

  final ExtensionManager _extensionManager;
  final Logger _logger;
  Map<String, DeviceService>? _cachedCreateProviders;
  int _cachedCreateProvidersGeneration = -1;
  Future<void>? _createProvidersLoadFuture;

  static String? _extensionNameOf(DeviceService service) => switch (service) {
    ExtensionDeviceClient(connection: ExtensionConnection(:final String extensionName)) =>
      extensionName,
    _ => null,
  };

  static String _describeExtension(DeviceService service) => switch (_extensionNameOf(service)) {
    final String extensionName => 'tool extension (package:$extensionName)',
    null => 'tool extension',
  };

  static String _extensionErrorPrefix(DeviceService service) => switch (_extensionNameOf(service)) {
    final String extensionName => 'Extension "$extensionName": ',
    null => '',
  };

  List<DeviceService> _sortedDeviceServices() => _extensionManager.deviceExtensions.sortedBy(
    (DeviceService service) => _extensionNameOf(service) ?? '',
  );

  void _warnQueryFailure(DeviceService service, String target, Object error, StackTrace stack) {
    final String prefix = _extensionErrorPrefix(service);
    _logger.printWarning(switch (error) {
      ToolExtensionException(:final String message) when prefix.isNotEmpty => '$prefix$message',
      ToolExtensionException(:final String message) =>
        'Failed to query $target from ${_describeExtension(service)}: $message',
      _ => 'Failed to query $target from ${_describeExtension(service)}: $error',
    });
    _logger.printTrace('$stack');
  }

  @override
  bool get supportsPlatform => true;

  @override
  bool get canListAnything => true;

  @override
  bool get canLaunchAnything => true;

  /// Returns whether any active extension supports emulator creation or
  /// currently provides emulators.
  Future<bool> hasEmulatorSources() async =>
      (await getCreatePlatforms()).isNotEmpty || (await _queryEmulators()).isNotEmpty;

  @override
  Future<List<Emulator>> get emulators => _queryEmulators();

  Future<List<Emulator>> _queryEmulators() async {
    _logger.printTrace('ExtensionEmulators querying active tool extension emulators...');
    await _extensionManager.ensureInitialized(
      includeWorkspaceMembers: true,
      requiredServices: const <String>{DeviceService.serviceNamespace},
    );
    final List<DeviceService> deviceServices = _sortedDeviceServices();
    if (deviceServices.isEmpty) {
      _logger.printTrace('ExtensionEmulators found 0 active device extensions.');
      return <Emulator>[];
    }

    final List<(DeviceService, List<TargetEmulator>)> emulatorsPerService = await Future.wait(
      deviceServices.map((DeviceService service) async {
        try {
          return (service, await service.getEmulators());
        } on Object catch (e, st) {
          _warnQueryFailure(service, 'emulators', e, st);
          return (service, const <TargetEmulator>[]);
        }
      }),
    );

    final seenByEmulatorId = <String, DeviceService>{};
    final targetEmulators = <Emulator>[];
    for (final (DeviceService service, List<TargetEmulator> emulators) in emulatorsPerService) {
      final String description = _describeExtension(service);
      for (final targetEmulator in emulators) {
        final DeviceService? existing = seenByEmulatorId[targetEmulator.id];
        if (existing != null) {
          _logger.printWarning(
            identical(existing, service)
                ? 'Duplicate emulator ID "${targetEmulator.id}" returned by $description; '
                      'keeping the first entry.'
                : 'Duplicate emulator ID "${targetEmulator.id}" registered by $description and '
                      '${_describeExtension(existing)}; keeping ${_describeExtension(existing)}.',
          );
          continue;
        }
        seenByEmulatorId[targetEmulator.id] = service;
        targetEmulators.add(
          ExtensionEmulator(
            deviceService: service,
            logger: _logger,
            targetEmulator: targetEmulator,
          ),
        );
      }
    }

    _logger.printTrace('ExtensionEmulators retrieved ${targetEmulators.length} emulator(s).');
    return targetEmulators;
  }

  /// Returns the validated platform identifiers under which active extensions
  /// support creating emulators.
  Future<List<String>> getCreatePlatforms() async =>
      (await _getCreateProviders()).keys.toList(growable: false);

  /// Creates a new emulator on the extension registered for [platform], or
  /// returns `null` if no active extension provides [platform].
  Future<CreateEmulatorResult?> createEmulator({required String platform, String? name}) async {
    final DeviceService? service = (await _getCreateProviders())[platform];
    if (service == null) {
      return null;
    }
    try {
      final TargetEmulator created = await service.createEmulator(name: name);
      return CreateEmulatorResult(created.id, success: true);
    } on Object catch (err, stack) {
      _logger.printTrace(
        'Failed to create emulator via ${_describeExtension(service)}: $err\n$stack',
      );
      final String prefix = _extensionErrorPrefix(service);
      final String detail = _extractErrorDetail(err);
      return CreateEmulatorResult(
        name ?? '',
        success: false,
        error: detail.isEmpty ? '${prefix}Failed to create emulator.' : '$prefix$detail',
      );
    }
  }

  Future<Map<String, DeviceService>> _getCreateProviders() async {
    await _extensionManager.ensureInitialized(
      includeWorkspaceMembers: true,
      requiredServices: const <String>{DeviceService.serviceNamespace},
    );
    while (_cachedCreateProviders == null ||
        _extensionManager.connectionGeneration != _cachedCreateProvidersGeneration) {
      await (_createProvidersLoadFuture ??= _loadCreateProviders().whenComplete(() {
        _createProvidersLoadFuture = null;
      }));
    }
    return _cachedCreateProviders!;
  }

  Future<void> _loadCreateProviders() async {
    final int generation = _extensionManager.connectionGeneration;
    final List<DeviceService> deviceServices = _sortedDeviceServices();
    if (deviceServices.isEmpty) {
      _cachedCreateProviders = const <String, DeviceService>{};
      _cachedCreateProvidersGeneration = generation;
      return;
    }

    final List<(DeviceService, String?)> results = await Future.wait(
      deviceServices.map((DeviceService service) async {
        try {
          return (service, await service.getEmulatorPlatform());
        } on Object catch (e, st) {
          _warnQueryFailure(service, 'emulator platform', e, st);
          return (service, null);
        }
      }),
    );

    final providers = <String, DeviceService>{};
    for (final (DeviceService service, String? platform) in results) {
      if (platform == null) {
        continue;
      }
      final String description = _describeExtension(service);
      if (platform == EmulatorManager.androidPlatform) {
        _logger.printWarning(
          'Ignoring emulator platform "$platform" from $description: '
          '"${EmulatorManager.androidPlatform}" is reserved for built-in Android emulators.',
        );
        continue;
      }
      if (!DeviceService.isValidPlatformName(platform)) {
        _logger.printWarning(
          'Ignoring invalid emulator platform "$platform" from $description: '
          'platform identifiers must match lowercase ASCII letters, digits, underscores, or hyphens.',
        );
        continue;
      }
      final DeviceService? existing = providers[platform];
      if (existing != null) {
        _logger.printWarning(
          'Duplicate emulator platform "$platform" registered by $description and '
          '${_describeExtension(existing)}; keeping ${_describeExtension(existing)}.',
        );
        continue;
      }
      providers[platform] = service;
    }
    _cachedCreateProviders = providers;
    _cachedCreateProvidersGeneration = generation;
  }
}

String _extractErrorDetail(Object error) => switch (error) {
  ToolExtensionException(:final String message) ||
  json_rpc.RpcException(:final String message) => message.trim(),
  _ => '$error'.trim(),
};
