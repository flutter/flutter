// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'build.dart';
library;

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:json_rpc_2/json_rpc_2.dart' show RpcException;
import 'package:meta/meta.dart';

import 'protocol_base/service.dart';

/// Extension service interface for retrieving target devices and emulators,
/// managing application installation and execution, and streaming device logs.
abstract base class DeviceService extends ToolExtensionService {
  /// Service namespace identifier for device services.
  static const String serviceNamespace = 'device';

  static const String _getDevicesRpcMethod = 'getDevices';
  static const String _isSupportedForProjectRpcMethod = 'isSupportedForProject';
  static const String _getEmulatorPlatformRpcMethod = 'getEmulatorPlatform';
  static const String _getEmulatorsRpcMethod = 'getEmulators';
  static const String _launchEmulatorRpcMethod = 'launchEmulator';
  static const String _createEmulatorRpcMethod = 'createEmulator';
  static const String _resolveApplicationRpcMethod = 'resolveApplication';
  static const String _installAppRpcMethod = 'installApp';
  static const String _uninstallAppRpcMethod = 'uninstallApp';
  static const String _isAppInstalledRpcMethod = 'isAppInstalled';
  static const String _launchAppRpcMethod = 'launchApp';
  static const String _getVmServiceUriRpcMethod = 'getVmServiceUri';
  static const String _stopAppRpcMethod = 'stopApp';
  static const String _startLogStreamRpcMethod = 'startLogStream';
  static const String _stopLogStreamRpcMethod = 'stopLogStream';
  static const String _takeScreenshotRpcMethod = 'takeScreenshot';

  /// RPC method identifier to query contributed target devices.
  static const String getDevicesMethod = '$serviceNamespace.$_getDevicesRpcMethod';

  /// RPC method identifier to query whether a target device is supported for a project.
  static const String isSupportedForProjectMethod =
      '$serviceNamespace.$_isSupportedForProjectRpcMethod';

  /// RPC method identifier to query the platform identifier for creating emulators.
  static const String getEmulatorPlatformMethod =
      '$serviceNamespace.$_getEmulatorPlatformRpcMethod';

  /// RPC method identifier to query contributed target emulators.
  static const String getEmulatorsMethod = '$serviceNamespace.$_getEmulatorsRpcMethod';

  /// RPC method identifier to launch a contributed target emulator.
  static const String launchEmulatorMethod = '$serviceNamespace.$_launchEmulatorRpcMethod';

  /// RPC method identifier to create a new target emulator.
  static const String createEmulatorMethod = '$serviceNamespace.$_createEmulatorRpcMethod';

  /// RPC method identifier to resolve the platform application identity and
  /// expected bundle location for a target device.
  static const String resolveApplicationMethod = '$serviceNamespace.$_resolveApplicationRpcMethod';

  /// RPC method identifier to install an application bundle on a target device.
  static const String installAppMethod = '$serviceNamespace.$_installAppRpcMethod';

  /// RPC method identifier to uninstall an application from a target device.
  static const String uninstallAppMethod = '$serviceNamespace.$_uninstallAppRpcMethod';

  /// RPC method identifier to check whether an application is installed on a target device.
  static const String isAppInstalledMethod = '$serviceNamespace.$_isAppInstalledRpcMethod';

  /// RPC method identifier to launch an application on a target device.
  static const String launchAppMethod = '$serviceNamespace.$_launchAppRpcMethod';

  /// RPC method identifier to retrieve the VM service URI for a running application.
  static const String getVmServiceUriMethod = '$serviceNamespace.$_getVmServiceUriRpcMethod';

  /// RPC method identifier to stop a running application on a target device.
  static const String stopAppMethod = '$serviceNamespace.$_stopAppRpcMethod';

  /// RPC method identifier to start streaming log output for a target device.
  static const String startLogStreamMethod = '$serviceNamespace.$_startLogStreamRpcMethod';

  /// RPC method identifier to stop streaming log output for a target device.
  static const String stopLogStreamMethod = '$serviceNamespace.$_stopLogStreamRpcMethod';

  /// RPC method identifier to capture a screenshot from a target device.
  static const String takeScreenshotMethod = '$serviceNamespace.$_takeScreenshotRpcMethod';

  /// JSON-RPC 2.0 notification method emitted by the extension for each device
  /// log line.
  static const String logEntryNotificationMethod = '$serviceNamespace.logEntry';

  /// RPC parameter key for the target device ID.
  static const String deviceIdParam = 'deviceId';

  /// RPC parameter key for the application package identifier (used for
  /// launch/stop, install/uninstall checks, and optional log filtering).
  static const String appIdParam = 'appId';

  /// RPC parameter key for the serialized [ExtensionFlutterProject].
  static const String projectParam = 'project';

  /// RPC parameter key for the target emulator ID.
  static const String emulatorIdParam = 'emulatorId';

  /// RPC parameter key for whether to cold boot the target emulator.
  static const String coldBootParam = 'coldBoot';

  /// RPC parameter key for the optional emulator name passed to [createEmulator].
  static const String emulatorNameParam = 'name';

  /// RPC parameter key for the application bundle URI.
  static const String bundleUriParam = 'bundleUri';

  /// RPC parameter key indicating whether the bundle is a user-supplied prebuilt application.
  static const String prebuiltApplicationParam = 'prebuiltApplication';

  /// RPC parameter key for the executable URI to launch.
  static const String executableUriParam = 'executableUri';

  /// RPC parameter key for debugging options.
  static const String debuggingOptionsParam = 'debuggingOptions';

  /// RPC parameter key for the screenshot output file URI.
  static const String outputFileUriParam = 'outputFileUri';

  /// RPC response key for the VM service URI.
  static const String vmServiceUriKey = 'vmServiceUri';

  /// JSON key for the log line text in [logEntryNotificationMethod]
  /// notifications.
  static const String lineKey = 'line';

  // Platform identifiers are passed on the command line via `--platform <name>`,
  // so restrict them to lowercase ASCII identifiers starting with a letter and
  // containing only letters, digits, underscores, or hyphens.
  static final RegExp _validPlatformNamePattern = RegExp(r'^[a-z][a-z0-9_-]*$');

  /// Returns whether [name] is a syntactically valid emulator creation platform
  /// identifier (`^[a-z][a-z0-9_-]*$`) for `flutter emulators --create --platform <name>`.
  static bool isValidPlatformName(String name) => _validPlatformNamePattern.hasMatch(name);

  @override
  String get namespace => serviceNamespace;

  /// Returns the target devices contributed by this extension.
  Future<List<TargetDevice>> getDevices();

  /// Returns whether the target device with [deviceId] is supported for [project].
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  });

  /// Returns the optional platform identifier under which this extension
  /// supports creating emulators via
  /// `flutter emulators --create --platform <platform>` (for example,
  /// `'custom_embedder'`), or `null` when emulator creation via
  /// [createEmulator] is not supported by this extension.
  ///
  /// When non-null, must satisfy [isValidPlatformName].
  Future<String?> getEmulatorPlatform() async => null;

  /// Returns all available emulators or simulators managed by this extension.
  ///
  /// Defaults to returning an empty list for extensions that only provide
  /// physical or stationary target devices.
  Future<List<TargetEmulator>> getEmulators() async => const <TargetEmulator>[];

  /// Launches a specific device emulator for the custom platform (for
  /// `flutter emulators`), optionally performing a [coldBoot].
  ///
  /// Throws [UnsupportedError] when launching emulators is not supported by
  /// this extension, or [ToolExtensionException] if launching fails.
  Future<void> launchEmulator({required String emulatorId, bool coldBoot = false}) async {
    throw UnsupportedError('Launching emulator $emulatorId is not supported.');
  }

  /// Creates a new device emulator instance and returns its [TargetEmulator]
  /// descriptor (for `flutter emulators --create [--name <name>]
  /// [--platform <platform>]`).
  ///
  /// The returned [TargetEmulator.id] is reported to the user as the created
  /// emulator identifier. Throws [UnsupportedError] when emulator creation is
  /// not supported by this extension, or [ToolExtensionException] if creation
  /// fails.
  Future<TargetEmulator> createEmulator({String? name}) async {
    throw UnsupportedError('Creating emulators is not supported.');
  }

  /// Resolves the platform-specific application identifier and expected bundle
  /// location for [context] to back a host-side `ApplicationPackage`.
  ///
  /// Returns `null` when the extension does not provide custom manifest or
  /// bundle resolution, in which case the host falls back to a synthesized
  /// `ApplicationPackage` using the project's `pubspec.yaml` `name` as `id`
  /// and [ExtensionApplicationResolutionContext.applicationBinaryUri] as
  /// `bundleUri`.
  Future<ExtensionApplicationPackage?> resolveApplication(
    ExtensionApplicationResolutionContext context,
  ) async => null;

  /// Installs the compiled application bundle at [bundleUri] to [deviceId]
  /// without launching it (for `flutter install`; required when
  /// [TargetDevice.supportsInstall] is `true`).
  ///
  /// When [prebuiltApplication] is `true`
  /// (`flutter install --use-application-binary`), [bundleUri] points to a
  /// user-supplied prebuilt package file rather than the output of
  /// [BuildTarget.build].
  ///
  /// Throws [UnsupportedError] by default when application installation is not
  /// supported on [deviceId].
  Future<void> installApp({
    required Uri bundleUri,
    required String deviceId,
    bool prebuiltApplication = false,
  }) async {
    throw UnsupportedError('App installation is not supported on $deviceId.');
  }

  /// Uninstalls the application identified by [appId] from [deviceId] (required
  /// when [TargetDevice.supportsInstall] is `true`).
  ///
  /// Throws [UnsupportedError] by default when application uninstallation is
  /// not supported on [deviceId].
  Future<void> uninstallApp({required String appId, required String deviceId}) async {
    throw UnsupportedError('App uninstallation is not supported on $deviceId.');
  }

  /// Returns `true` if the application identified by [appId] is currently
  /// installed on [deviceId] (required when [TargetDevice.supportsInstall] is
  /// `true`).
  ///
  /// Throws [UnsupportedError] by default when checking application
  /// installation status is not supported on [deviceId].
  Future<bool> isAppInstalled({required String appId, required String deviceId}) async {
    throw UnsupportedError('Checking app installation status is not supported on $deviceId.');
  }

  /// Installs and launches the compiled [executableUri] for [appId] on
  /// [deviceId] using the specified [debuggingOptions].
  ///
  /// [executableUri] is guaranteed to be a non-root absolute `file:` URI
  /// pointing to the built application binary or bundle directory. When
  /// [prebuiltApplication] is `true`, [executableUri] points to a prebuilt
  /// package or bundle supplied by the user (for example via
  /// `--use-application-binary`) rather than an output from an in-session
  /// build.
  ///
  /// Implementations must throw [ToolExtensionException] if installation or
  /// process startup fails so the host fails the launch immediately instead of
  /// waiting on [getVmServiceUri].
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  });

  /// Returns the VM Service URI for a running application on [deviceId].
  ///
  /// Called by the host tool after [launchApp] succeeds when
  /// [ExtensionDebuggingOptions.debuggingEnabled] is `true`. Implementations
  /// may await VM Service discovery from the running process before returning,
  /// or return `null` if the process exits or VM Service discovery fails.
  Future<Uri?> getVmServiceUri({required String deviceId});

  /// Stops the running application and tears down any associated port
  /// forwarding for [deviceId].
  ///
  /// When [appId] is non-null, stops that specific application; when [appId] is
  /// `null`, stops the active or most recently launched Flutter application on
  /// [deviceId]. Returns normally when no matching application is running on
  /// [deviceId], and throws [ToolExtensionException] only if stopping a running
  /// application fails.
  Future<void> stopApp({required String deviceId, String? appId});

  /// Starts streaming log output for the device identified by [deviceId].
  ///
  /// Invoked by the host tool when a log consumer (such as `flutter logs` or
  /// `flutter run`) begins reading logs from [deviceId]. When [appId] is
  /// provided, implementations may filter the log stream to logs associated
  /// with that application. Implementations should return once log streaming
  /// has been initiated rather than awaiting the lifetime of the stream, and
  /// forward each log line (without a trailing newline) to the host by calling
  /// [emitLogLine].
  Future<void> startLogStream({required String deviceId, String? appId}) async {}

  /// Stops streaming log output for the device identified by [deviceId].
  ///
  /// Invoked by the host tool when the device log reader is disposed.
  Future<void> stopLogStream({required String deviceId}) async {}

  /// Captures a screenshot of the device identified by [deviceId] and writes
  /// the image file to [outputFileUri].
  ///
  /// [outputFileUri] is guaranteed to be an absolute `file:` URI pointing to
  /// the output path requested by the host tool. Extensions that set
  /// [TargetDevice.supportsScreenshot] to `true` must override this method.
  Future<void> takeScreenshot({required String deviceId, required Uri outputFileUri}) async {
    throw UnsupportedError('Screenshots are not supported on $deviceId.');
  }

  /// Sends a [logEntryNotificationMethod] JSON-RPC notification containing a
  /// single log [line] (excluding any trailing newline) from [deviceId] to the
  /// host tool.
  @nonVirtual
  void emitLogLine({required String deviceId, required String line}) {
    sendNotification(logEntryNotificationMethod, <String, Object?>{
      deviceIdParam: deviceId,
      lineKey: line,
    });
  }

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      _getDevicesRpcMethod: _getDevicesRpc,
      _isSupportedForProjectRpcMethod: _isSupportedForProjectRpc,
      _getEmulatorPlatformRpcMethod: _getEmulatorPlatformRpc,
      _getEmulatorsRpcMethod: _getEmulatorsRpc,
      _launchEmulatorRpcMethod: _launchEmulatorRpc,
      _createEmulatorRpcMethod: _createEmulatorRpc,
      _resolveApplicationRpcMethod: _resolveApplicationRpc,
      _installAppRpcMethod: _installAppRpc,
      _uninstallAppRpcMethod: _uninstallAppRpc,
      _isAppInstalledRpcMethod: _isAppInstalledRpc,
      _launchAppRpcMethod: _launchAppRpc,
      _getVmServiceUriRpcMethod: _getVmServiceUriRpc,
      _stopAppRpcMethod: _stopAppRpc,
      _startLogStreamRpcMethod: _startLogStreamRpc,
      _stopLogStreamRpcMethod: _stopLogStreamRpc,
      _takeScreenshotRpcMethod: _takeScreenshotRpc,
    };
  }

  @override
  Future<void> shutdown() async {}

  Future<List<Map<String, Object?>>> _getDevicesRpc(Map<String, Object?> _) async {
    final List<TargetDevice> devices = await getDevices();
    return devices.map((TargetDevice device) => device.toMap()).toList();
  }

  Future<bool> _isSupportedForProjectRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final ExtensionFlutterProject project;
    try {
      final Map<String, Object?> projectMap = params.requiredField<Map<String, Object?>>(
        projectParam,
      );
      project = ExtensionFlutterProject.fromJson(projectMap);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    return isSupportedForProject(deviceId: deviceId, project: project);
  }

  Future<String?> _getEmulatorPlatformRpc(Map<String, Object?> _) => getEmulatorPlatform();

  Future<List<Map<String, Object?>>> _getEmulatorsRpc(Map<String, Object?> _) async {
    final List<TargetEmulator> emulators = await getEmulators();
    return emulators.map((TargetEmulator e) => e.toMap()).toList();
  }

  Future<Object?> _launchEmulatorRpc(Map<String, Object?> params) async {
    final String emulatorId;
    final bool coldBoot;
    try {
      emulatorId = params.requiredField<String>(emulatorIdParam);
      if (emulatorId.isEmpty) {
        throw const FormatException('Invalid "$emulatorIdParam": must not be empty.');
      }
      coldBoot = params.optionalField<bool>(coldBootParam, defaultValue: false);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    await launchEmulator(emulatorId: emulatorId, coldBoot: coldBoot);
    return null;
  }

  Future<Map<String, Object?>> _createEmulatorRpc(Map<String, Object?> params) async {
    final String? name;
    try {
      name = params.nullableField<String>(emulatorNameParam);
      if (name != null && name.isEmpty) {
        throw const FormatException('Invalid "$emulatorNameParam": must not be empty.');
      }
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final TargetEmulator created = await createEmulator(name: name);
    return created.toMap();
  }

  Future<Map<String, Object?>?> _resolveApplicationRpc(Map<String, Object?> params) async {
    final ExtensionApplicationResolutionContext context;
    try {
      context = ExtensionApplicationResolutionContext.fromJson(params);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final ExtensionApplicationPackage? resolved = await resolveApplication(context);
    return resolved?.toMap();
  }

  Future<void> _installAppRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final Uri bundleUri;
    final bool prebuiltApplication;
    try {
      bundleUri = params.artifactUri(bundleUriParam);
      prebuiltApplication = params.optionalField<bool>(
        prebuiltApplicationParam,
        defaultValue: false,
      );
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    await installApp(
      bundleUri: bundleUri,
      deviceId: deviceId,
      prebuiltApplication: prebuiltApplication,
    );
  }

  Future<void> _uninstallAppRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final String appId = _parseNonEmptyString(params, appIdParam);
    await uninstallApp(appId: appId, deviceId: deviceId);
  }

  Future<bool> _isAppInstalledRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final String appId = _parseNonEmptyString(params, appIdParam);
    return isAppInstalled(appId: appId, deviceId: deviceId);
  }

  static String _parseNonEmptyString(Map<String, Object?> params, String key) {
    final String value;
    try {
      value = params.requiredField<String>(key);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    if (value.isEmpty) {
      throw RpcException.invalidParams('Parameter "$key" must not be empty.');
    }
    return value;
  }

  static String? _parseOptionalNonEmptyString(Map<String, Object?> params, String key) {
    final String? value;
    try {
      value = params.nullableField<String>(key);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    if (value != null && value.isEmpty) {
      throw RpcException.invalidParams('Parameter "$key" must not be empty.');
    }
    return value;
  }

  Future<Object?> _launchAppRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final String appId = _parseNonEmptyString(params, appIdParam);
    final Uri executableUri;
    final Map<String, Object?> optionsMap;
    final bool prebuiltApplication;
    try {
      executableUri = params.artifactUri(executableUriParam);
      optionsMap = params.requiredField<Map<String, Object?>>(debuggingOptionsParam);
      prebuiltApplication = params.optionalField<bool>(
        prebuiltApplicationParam,
        defaultValue: false,
      );
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final ExtensionDebuggingOptions debuggingOptions = _parseDebuggingOptions(optionsMap);
    await launchApp(
      appId: appId,
      debuggingOptions: debuggingOptions,
      deviceId: deviceId,
      executableUri: executableUri,
      prebuiltApplication: prebuiltApplication,
    );
    return null;
  }

  static ExtensionDebuggingOptions _parseDebuggingOptions(Map<String, Object?> options) {
    try {
      return ExtensionDebuggingOptions.fromJson(options);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(
        'Invalid "$debuggingOptionsParam" parameter for $launchAppMethod: ${e.message}',
      );
    }
  }

  Future<Map<String, Object?>> _getVmServiceUriRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final Uri? uri = await getVmServiceUri(deviceId: deviceId);
    return <String, Object?>{vmServiceUriKey: uri?.toString()};
  }

  Future<Object?> _stopAppRpc(Map<String, Object?> params) async {
    await stopApp(
      appId: _parseOptionalNonEmptyString(params, appIdParam),
      deviceId: _parseNonEmptyString(params, deviceIdParam),
    );
    return null;
  }

  Future<Object?> _startLogStreamRpc(Map<String, Object?> params) async {
    await startLogStream(
      deviceId: _parseNonEmptyString(params, deviceIdParam),
      appId: _parseOptionalNonEmptyString(params, appIdParam),
    );
    return null;
  }

  Future<Object?> _stopLogStreamRpc(Map<String, Object?> params) async {
    await stopLogStream(deviceId: _parseNonEmptyString(params, deviceIdParam));
    return null;
  }

  Future<Object?> _takeScreenshotRpc(Map<String, Object?> params) async {
    final String deviceId = _parseNonEmptyString(params, deviceIdParam);
    final Uri outputFileUri;
    try {
      outputFileUri = params.fileUri(outputFileUriParam);
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    await takeScreenshot(deviceId: deviceId, outputFileUri: outputFileUri);
    return null;
  }
}
