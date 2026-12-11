// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'build.dart';
import 'json_utils.dart';
import 'project.dart';

/// A description of the kind of workflow the device supports.
enum Category {
  /// Web browser target workflow.
  web._('web'),

  /// Desktop operating system target workflow.
  desktop._('desktop'),

  /// Mobile device or simulator target workflow.
  mobile._('mobile'),

  /// Other device target workflow (such as smart TVs or custom embedders).
  other._('other');

  const Category._(this.value);

  /// Serialized string representation of the category.
  final String value;

  @override
  String toString() => value;

  /// Parses a [Category] from its serialized [category] string representation.
  static Category? fromString(String category) {
    return const <String, Category>{
      'web': web,
      'desktop': desktop,
      'mobile': mobile,
      'other': other,
    }[category];
  }
}

/// Representation of a target device provided by a tool extension.
@immutable
class TargetDevice {
  /// Creates a [TargetDevice] definition.
  const TargetDevice({
    required this.category,
    required this.id,
    required this.name,
    this.buildTarget,
    this.ephemeral = true,
    this.isSupported = true,
    this.sdkNameAndVersion,
    this.supportsInstall = false,
    this.supportsScreenshot = false,
    this.targetPlatform,
  });

  /// Deserializes a [TargetDevice] from a JSON-serializable map.
  factory TargetDevice.fromJson(Map<String, Object?> json) {
    return TargetDevice(
      category:
          Category.fromString(json.optionalField<String>(categoryKey, defaultValue: '')) ??
          Category.desktop,
      id: json.optionalField<String>(idKey, defaultValue: ''),
      name: json.optionalField<String>(nameKey, defaultValue: ''),
      buildTarget: json.nullableField<String>(buildTargetKey),
      ephemeral: json.optionalField<bool>(ephemeralKey, defaultValue: true),
      isSupported: json.optionalField<bool>(isSupportedKey, defaultValue: true),
      sdkNameAndVersion: json.nullableField<String>(sdkNameAndVersionKey),
      supportsInstall: json.optionalField<bool>(supportsInstallKey, defaultValue: false),
      supportsScreenshot: json.optionalField<bool>(supportsScreenshotKey, defaultValue: false),
      targetPlatform: json.nullableField<String>(targetPlatformKey),
    );
  }

  /// Map key for [buildTarget].
  static const String buildTargetKey = 'buildTarget';

  /// Map key for [category].
  static const String categoryKey = 'category';

  /// Map key for [id].
  static const String idKey = 'id';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Map key for [ephemeral].
  static const String ephemeralKey = 'ephemeral';

  /// Map key for [isSupported].
  static const String isSupportedKey = 'isSupported';

  /// Map key for [sdkNameAndVersion].
  static const String sdkNameAndVersionKey = 'sdkNameAndVersion';

  /// Map key for [supportsInstall].
  static const String supportsInstallKey = 'supportsInstall';

  /// Map key for [supportsScreenshot].
  static const String supportsScreenshotKey = 'supportsScreenshot';

  /// Map key for [targetPlatform].
  static const String targetPlatformKey = 'targetPlatform';

  /// Deserializes a list of [TargetDevice] objects from RPC response data.
  static List<TargetDevice> listFromJson(Object? rpcResult) {
    if (rpcResult case final List<Object?> list) {
      return <TargetDevice>[
        for (final item in list)
          if (item case final Map<String, Object?> map) TargetDevice.fromJson(map),
      ];
    }
    return const <TargetDevice>[];
  }

  /// Device category (e.g. [Category.desktop], [Category.mobile], [Category.web]).
  final Category category;

  /// Unique identifier of the device.
  final String id;

  /// Display name of the device.
  final String name;

  /// The [ExtensionBuildTarget.name] of the extension build target used to
  /// build an application for this device (for example, during `flutter run`,
  /// `flutter drive`, or `flutter test`).
  ///
  /// Must match [ExtensionBuildTarget.isValidName].
  final String? buildTarget;

  /// Whether the device is ephemeral.
  ///
  /// Ephemeral devices are targets that can dynamically connect and disconnect
  /// (such as physical mobile or embedded devices, or emulators and simulators)
  /// and are prioritized for automatic target selection when a single ephemeral
  /// device is attached. Non-ephemeral devices (`ephemeral: false`) represent
  /// stationary host targets that are always available (such as desktop or web
  /// targets).
  final bool ephemeral;

  /// Whether the device is supported by Flutter tooling on the host platform.
  final bool isSupported;

  /// Operating system SDK name and version string (e.g. `'Custom Linux 1.0.0'`).
  final String? sdkNameAndVersion;

  /// Whether the device supports application installation management via
  /// `DeviceService.installApp`, `DeviceService.uninstallApp`, and
  /// `DeviceService.isAppInstalled`.
  final bool supportsInstall;

  /// Whether the device supports capturing screenshots via `device.takeScreenshot`.
  final bool supportsScreenshot;

  /// Target platform identifier string (e.g. `'linux-x64'`, `'linux-arm64'`, `'android-arm64'`).
  final String? targetPlatform;

  /// Serializes the target device to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    categoryKey: category.value,
    idKey: id,
    nameKey: name,
    buildTargetKey: ?buildTarget,
    ephemeralKey: ephemeral,
    isSupportedKey: isSupported,
    sdkNameAndVersionKey: ?sdkNameAndVersion,
    supportsInstallKey: supportsInstall,
    supportsScreenshotKey: supportsScreenshot,
    targetPlatformKey: ?targetPlatform,
  };

  @override
  String toString() =>
      'TargetDevice(id: $id, name: $name, category: $category, '
      'targetPlatform: $targetPlatform, sdkNameAndVersion: $sdkNameAndVersion, '
      'ephemeral: $ephemeral, isSupported: $isSupported, '
      'buildTarget: $buildTarget, '
      'supportsInstall: $supportsInstall, supportsScreenshot: $supportsScreenshot)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TargetDevice &&
            other.category == category &&
            other.id == id &&
            other.name == name &&
            other.buildTarget == buildTarget &&
            other.ephemeral == ephemeral &&
            other.isSupported == isSupported &&
            other.sdkNameAndVersion == sdkNameAndVersion &&
            other.supportsInstall == supportsInstall &&
            other.supportsScreenshot == supportsScreenshot &&
            other.targetPlatform == targetPlatform);
  }

  @override
  int get hashCode => Object.hash(
    category,
    id,
    name,
    buildTarget,
    ephemeral,
    isSupported,
    sdkNameAndVersion,
    supportsInstall,
    supportsScreenshot,
    targetPlatform,
  );
}

/// Debugging and build mode options passed when launching an application on a
/// tool extension target device.
@immutable
class ExtensionDebuggingOptions {
  const ExtensionDebuggingOptions({
    required this.buildMode,
    required this.debuggingEnabled,
    this.dartEntrypointArgs = const <String>[],
    this.deviceVmServicePort,
    this.engineSwitches = const <String>[],
    this.hostVmServicePort,
    this.route,
    this.uninstallFirst = false,
  });

  /// Deserializes [ExtensionDebuggingOptions] from a JSON-serializable map.
  ///
  /// Throws a [FormatException] if required fields are missing or invalid.
  factory ExtensionDebuggingOptions.fromJson(Map<String, Object?> json) {
    return ExtensionDebuggingOptions(
      buildMode: _parseBuildMode(json.requiredField<String>(buildModeKey), json),
      dartEntrypointArgs: json.stringIterable(dartEntrypointArgsKey).toList(),
      debuggingEnabled: json.requiredField<bool>(debuggingEnabledKey),
      deviceVmServicePort: json.nullableField<int>(deviceVmServicePortKey),
      engineSwitches: json.stringIterable(engineSwitchesKey).toList(),
      hostVmServicePort: json.nullableField<int>(hostVmServicePortKey),
      route: json.nullableField<String>(routeKey),
      uninstallFirst: json.optionalField<bool>(uninstallFirstKey, defaultValue: false),
    );
  }

  static BuildMode _parseBuildMode(String modeName, Map<String, Object?> json) {
    try {
      return BuildMode.fromCliName(modeName);
    } on ArgumentError catch (e) {
      throw FormatException('Invalid "$buildModeKey": ${e.message}', json);
    }
  }

  /// Map key for [buildMode].
  static const String buildModeKey = 'buildMode';

  /// Map key for [dartEntrypointArgs].
  static const String dartEntrypointArgsKey = 'dartEntrypointArgs';

  /// Map key for [debuggingEnabled].
  static const String debuggingEnabledKey = 'debuggingEnabled';

  /// Map key for [deviceVmServicePort].
  static const String deviceVmServicePortKey = 'deviceVmServicePort';

  /// Map key for [engineSwitches].
  static const String engineSwitchesKey = 'engineSwitches';

  /// Map key for [hostVmServicePort].
  static const String hostVmServicePortKey = 'hostVmServicePort';

  /// Map key for [route].
  static const String routeKey = 'route';

  /// Map key for [uninstallFirst].
  static const String uninstallFirstKey = 'uninstallFirst';

  /// The compilation mode for the application launch.
  final BuildMode buildMode;

  /// Command-line arguments forwarded to the Dart entrypoint (`main(List<String> args)`).
  final List<String> dartEntrypointArgs;

  /// Whether debugging and VM Service discovery are enabled for this launch.
  final bool debuggingEnabled;

  /// The port on the target device where the Dart VM Service should listen, if specified.
  final int? deviceVmServicePort;

  /// Embedder-agnostic `key=value` Flutter engine switches pre-computed by the
  /// host tool for this launch (with no leading `--`, matching `DesktopDevice`'s
  /// `FLUTTER_ENGINE_SWITCH_*` format, such as `'enable-dart-profiling=true'`
  /// or `'start-paused=true'`).
  ///
  /// When [route] or [deviceVmServicePort] is set, this list already includes
  /// `'route=<route>'` and `'vm-service-port=<deviceVmServicePort>'`, so
  /// extensions must not append them to the engine command line a second time
  /// ([route] and [deviceVmServicePort] are provided as typed hints for
  /// platform launchers and port forwarders).
  final List<String> engineSwitches;

  /// The port on the host machine to bind for the Dart VM Service, if specified.
  final int? hostVmServicePort;

  /// The initial navigation route when launching the application, if specified.
  final String? route;

  /// Whether the application should be uninstalled from the device before installing and launching.
  final bool uninstallFirst;

  /// Serializes the debugging options to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    buildModeKey: buildMode.cliName,
    if (dartEntrypointArgs.isNotEmpty) dartEntrypointArgsKey: dartEntrypointArgs,
    debuggingEnabledKey: debuggingEnabled,
    deviceVmServicePortKey: ?deviceVmServicePort,
    if (engineSwitches.isNotEmpty) engineSwitchesKey: engineSwitches,
    hostVmServicePortKey: ?hostVmServicePort,
    routeKey: ?route,
    if (uninstallFirst) uninstallFirstKey: uninstallFirst,
  };

  @override
  String toString() =>
      'ExtensionDebuggingOptions(buildMode: $buildMode, '
      'debuggingEnabled: $debuggingEnabled, '
      'dartEntrypointArgs: $dartEntrypointArgs, '
      'deviceVmServicePort: $deviceVmServicePort, '
      'engineSwitches: $engineSwitches, '
      'hostVmServicePort: $hostVmServicePort, '
      'route: $route, '
      'uninstallFirst: $uninstallFirst)';

  static const ListEquality<String> _stringListEquality = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionDebuggingOptions &&
            other.buildMode == buildMode &&
            _stringListEquality.equals(other.dartEntrypointArgs, dartEntrypointArgs) &&
            other.debuggingEnabled == debuggingEnabled &&
            other.deviceVmServicePort == deviceVmServicePort &&
            _stringListEquality.equals(other.engineSwitches, engineSwitches) &&
            other.hostVmServicePort == hostVmServicePort &&
            other.route == route &&
            other.uninstallFirst == uninstallFirst);
  }

  @override
  int get hashCode => Object.hash(
    buildMode,
    _stringListEquality.hash(dartEntrypointArgs),
    debuggingEnabled,
    deviceVmServicePort,
    _stringListEquality.hash(engineSwitches),
    hostVmServicePort,
    route,
    uninstallFirst,
  );
}

/// Representation of a target emulator or simulator provided by a tool extension.
@immutable
final class TargetEmulator {
  /// Creates a [TargetEmulator] definition.
  const TargetEmulator({required this.id, required this.name, this.category, this.manufacturer})
    : assert(id != '', 'id must not be empty.'),
      assert(name != '', 'name must not be empty.');

  /// Deserializes a [TargetEmulator] from a JSON-serializable map.
  ///
  /// Throws a [FormatException] if [id] or [name] is missing, not a [String],
  /// or empty, or if [category] or [manufacturer] is invalid.
  factory TargetEmulator.fromJson(Map<String, Object?> json) {
    final String id = json.requiredField<String>(idKey);
    if (id.isEmpty) {
      throw const FormatException('Invalid "$idKey": must not be empty.');
    }
    final String name = json.requiredField<String>(nameKey);
    if (name.isEmpty) {
      throw const FormatException('Invalid "$nameKey": must not be empty.');
    }
    final String? rawCategory = json.nullableField<String>(categoryKey);
    Category? category;
    if (rawCategory != null) {
      category = Category.fromString(rawCategory);
      if (category == null) {
        throw FormatException('Invalid "$categoryKey": unknown category "$rawCategory".');
      }
    }
    final String? manufacturer = json.nullableField<String>(manufacturerKey);
    return TargetEmulator(id: id, name: name, category: category, manufacturer: manufacturer);
  }

  /// Map key for [category].
  static const String categoryKey = 'category';

  /// Map key for [id].
  static const String idKey = 'id';

  /// Map key for [manufacturer].
  static const String manufacturerKey = 'manufacturer';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Deserializes a list of [TargetEmulator] objects from RPC response data.
  ///
  /// Throws a [FormatException] if [rpcResult] is not a list or contains
  /// invalid entries.
  static List<TargetEmulator> listFromJson(Object? rpcResult) {
    if (rpcResult is! List<Object?>) {
      throw FormatException(
        'Invalid target emulator list: expected a List, got ${rpcResult.runtimeType}.',
      );
    }
    return <TargetEmulator>[
      for (final Object? item in rpcResult)
        if (item is Map<String, Object?>)
          TargetEmulator.fromJson(item)
        else
          throw FormatException(
            'Invalid target emulator entry: expected a Map<String, Object?>, got ${item.runtimeType}.',
          ),
    ];
  }

  /// Optional device category (e.g. [Category.mobile], [Category.desktop], [Category.other]).
  final Category? category;

  /// Unique identifier of the emulator.
  final String id;

  /// Optional manufacturer or vendor name of the emulator.
  final String? manufacturer;

  /// Display name of the emulator.
  final String name;

  /// Serializes the target emulator to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    idKey: id,
    nameKey: name,
    categoryKey: ?category?.value,
    manufacturerKey: ?manufacturer,
  };

  @override
  String toString() =>
      'TargetEmulator(id: $id, name: $name, category: $category, manufacturer: $manufacturer)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TargetEmulator &&
            other.id == id &&
            other.name == name &&
            other.category == category &&
            other.manufacturer == manufacturer);
  }

  @override
  int get hashCode => Object.hash(id, name, category, manufacturer);
}

/// Context passed to `DeviceService.resolveApplication` when resolving the
/// platform application identity and expected bundle output path for a device.
@immutable
final class ExtensionApplicationResolutionContext {
  ExtensionApplicationResolutionContext({
    required this.buildMode,
    required this.deviceId,
    required this.project,
    this.applicationBinaryUri,
    this.flavor,
  }) {
    if (deviceId.isEmpty) {
      throw const FormatException('Invalid "$deviceIdKey": must not be empty.');
    }
    if (applicationBinaryUri case final Uri uri when !uri.isValidArtifactUri) {
      throw const FormatException(
        'Invalid "$applicationBinaryUriKey": must be a non-root absolute "file:" URI.',
      );
    }
    if (flavor case '') {
      throw const FormatException('Invalid "$flavorKey": must not be empty.');
    }
  }

  /// Deserializes an [ExtensionApplicationResolutionContext] from a
  /// JSON-serializable map.
  ///
  /// Throws a [FormatException] if required fields are missing or invalid.
  factory ExtensionApplicationResolutionContext.fromJson(Map<String, Object?> json) {
    final String deviceId = json.requiredField<String>(deviceIdKey);
    final BuildMode buildMode;
    try {
      buildMode = BuildMode.fromCliName(json.requiredField<String>(buildModeKey));
    } on ArgumentError catch (e) {
      throw FormatException('Invalid "$buildModeKey": ${e.message}');
    }
    final project = ExtensionFlutterProject.fromJson(
      json.requiredField<Map<String, Object?>>(projectKey),
    );
    final Uri? applicationBinaryUri = json.nullableArtifactUri(applicationBinaryUriKey);
    final String? flavor = json.nullableField<String>(flavorKey);
    return ExtensionApplicationResolutionContext(
      applicationBinaryUri: applicationBinaryUri,
      buildMode: buildMode,
      deviceId: deviceId,
      flavor: flavor,
      project: project,
    );
  }

  /// Map key for [applicationBinaryUri].
  static const String applicationBinaryUriKey = 'applicationBinaryUri';

  /// Map key for [buildMode].
  static const String buildModeKey = 'buildMode';

  /// Map key for [deviceId].
  static const String deviceIdKey = 'deviceId';

  /// Map key for [flavor].
  static const String flavorKey = 'flavor';

  /// Map key for [project].
  static const String projectKey = 'project';

  /// User-supplied prebuilt application binary, archive, or bundle directory
  /// URI passed via `--use-application-binary`, or `null` when resolving from
  /// [project].
  final Uri? applicationBinaryUri;

  /// Target compilation mode (`debug`, `profile`, `release`, or `jitRelease`).
  final BuildMode buildMode;

  /// Target device identifier for which the application package is being
  /// resolved.
  final String deviceId;

  /// Optional application flavor specified via `--flavor`.
  final String? flavor;

  /// The Flutter project being resolved.
  final ExtensionFlutterProject project;

  /// Serializes the application resolution context to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    applicationBinaryUriKey: ?applicationBinaryUri?.toString(),
    buildModeKey: buildMode.cliName,
    deviceIdKey: deviceId,
    flavorKey: ?flavor,
    projectKey: project.toMap(),
  };

  @override
  String toString() =>
      'ExtensionApplicationResolutionContext(deviceId: $deviceId, '
      'buildMode: $buildMode, project: $project, '
      'applicationBinaryUri: $applicationBinaryUri, flavor: $flavor)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionApplicationResolutionContext &&
            other.applicationBinaryUri == applicationBinaryUri &&
            other.buildMode == buildMode &&
            other.deviceId == deviceId &&
            other.flavor == flavor &&
            other.project == project);
  }

  @override
  int get hashCode => Object.hash(applicationBinaryUri, buildMode, deviceId, flavor, project);
}

/// Resolved platform application identity and expected bundle location for a
/// custom target device.
@immutable
final class ExtensionApplicationPackage {
  ExtensionApplicationPackage({required this.appId, this.bundleUri}) {
    if (appId.isEmpty) {
      throw const FormatException('Invalid "$appIdKey": must not be empty.');
    }
    if (bundleUri case final Uri uri when !uri.isValidArtifactUri) {
      throw const FormatException(
        'Invalid "$bundleUriKey": must be a non-root absolute "file:" URI.',
      );
    }
  }

  /// Deserializes an [ExtensionApplicationPackage] from a JSON-serializable
  /// map.
  ///
  /// Throws a [FormatException] if [appIdKey] is missing or empty, or if
  /// [bundleUriKey] is not a valid non-root absolute `file:` URI.
  factory ExtensionApplicationPackage.fromJson(Map<String, Object?> json) {
    final String appId = json.requiredField<String>(appIdKey);
    final Uri? bundleUri = json.nullableArtifactUri(bundleUriKey);
    return ExtensionApplicationPackage(appId: appId, bundleUri: bundleUri);
  }

  /// Map key for [appId].
  static const String appIdKey = 'appId';

  /// Map key for [bundleUri].
  static const String bundleUriKey = 'bundleUri';

  /// Platform-specific application or bundle identifier (for example,
  /// `'com.example.my_app'` from a platform manifest or prebuilt archive).
  final String appId;

  /// Expected application bundle or package URI for the requested
  /// [ExtensionApplicationResolutionContext.buildMode] and
  /// [ExtensionApplicationResolutionContext.flavor] (or
  /// [ExtensionApplicationResolutionContext.applicationBinaryUri] when
  /// supplied), or `null` only when the bundle location cannot be determined
  /// without building.
  final Uri? bundleUri;

  /// Serializes the resolved application package to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    appIdKey: appId,
    bundleUriKey: ?bundleUri?.toString(),
  };

  @override
  String toString() => 'ExtensionApplicationPackage(appId: $appId, bundleUri: $bundleUri)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionApplicationPackage &&
            other.appId == appId &&
            other.bundleUri == bundleUri);
  }

  @override
  int get hashCode => Object.hash(appId, bundleUri);
}
