// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../build.dart';
import '../json_utils.dart';
import '../project.dart';

const _deepEquality = DeepCollectionEquality();
const _listEquality = ListEquality<Object?>();

/// Representation of a Flutter plugin resolved for an extension target platform.
@immutable
class ExtensionPlugin {
  ExtensionPlugin({
    required this.name,
    required this.path,
    this.configuration = const <String, Object?>{},
  }) : assert(name.trim().isNotEmpty, 'Plugin name cannot be empty.'),
       assert(
         path.isValidDirectoryUri,
         'Plugin path must be an absolute file: directory URI ending with "/": $path',
       );

  /// Deserializes an [ExtensionPlugin] from a JSON-serializable map.
  factory ExtensionPlugin.fromJson(Map<String, Object?> json) {
    final String name = json.requiredField<String>(nameKey);
    if (name.trim().isEmpty) {
      throw const FormatException('Missing or invalid "$nameKey" for ExtensionPlugin.');
    }
    final Uri path = json.directoryUri(pathKey);
    final Map<String, Object?> configuration = json.requiredField<Map<String, Object?>>(
      configurationKey,
    );
    return ExtensionPlugin(name: name, path: path, configuration: configuration);
  }

  /// Map key for [configuration].
  static const String configurationKey = 'configuration';

  /// Map key for [name].
  static const String nameKey = 'name';

  /// Map key for [path].
  static const String pathKey = 'path';

  /// Deserializes a list of [ExtensionPlugin] objects from RPC parameter data.
  static List<ExtensionPlugin> listFromJson(Object? rpcResult) {
    if (rpcResult case final List<Object?> list) {
      return <ExtensionPlugin>[
        for (final Object? item in list)
          switch (item) {
            final Map<String, Object?> map => ExtensionPlugin.fromJson(map),
            final Object? invalid => throw FormatException(
              'Invalid ExtensionPlugin list element: expected Map<String, Object?>, got ${invalid.runtimeType}.',
            ),
          },
      ];
    }
    throw FormatException(
      'Invalid ExtensionPlugin list: expected List<Object?>, got ${rpcResult.runtimeType}.',
    );
  }

  /// The package name of the plugin.
  final String name;

  /// The absolute, trailing-slash terminated directory URI of the plugin root on disk.
  final Uri path;

  /// The raw platform-specific configuration map from `pubspec.yaml` under
  /// `flutter.plugin.platforms.<platformKey>`.
  final Map<String, Object?> configuration;

  /// Serializes the plugin to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    nameKey: name,
    pathKey: path.toString(),
    configurationKey: configuration,
  };

  @override
  String toString() => 'ExtensionPlugin(name: $name, path: $path, configuration: $configuration)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionPlugin &&
            other.name == name &&
            other.path == path &&
            _deepEquality.equals(other.configuration, configuration));
  }

  @override
  int get hashCode => Object.hash(name, path, _deepEquality.hash(configuration));
}

/// Declaration of a plugin platform supported by a tool extension's build service.
@immutable
final class ExtensionPluginPlatform {
  ExtensionPluginPlatform({required this.key, this.runnerDirectory})
    : assert(
        ExtensionBuildTarget.isValidPluginPlatformKey(key),
        'Invalid plugin platform key "$key". '
        '${ExtensionBuildTarget.invalidPluginPlatformKeyMessage}',
      ),
      assert(
        runnerDirectory == null || isValidRunnerDirectory(runnerDirectory),
        'Invalid runnerDirectory "$runnerDirectory". $_invalidRunnerDirectoryMessage',
      );

  /// Deserializes an [ExtensionPluginPlatform] from a JSON-serializable map.
  factory ExtensionPluginPlatform.fromJson(Map<String, Object?> json) {
    final String key = json.requiredField<String>(keyKey);
    if (!ExtensionBuildTarget.isValidPluginPlatformKey(key)) {
      throw FormatException(
        'Invalid "$keyKey" field: "$key". '
        '${ExtensionBuildTarget.invalidPluginPlatformKeyMessage}',
      );
    }
    final String? runnerDirectory = json.nullableField<String>(runnerDirectoryKey);
    if (runnerDirectory != null && !isValidRunnerDirectory(runnerDirectory)) {
      throw FormatException(
        'Invalid "$runnerDirectoryKey" field: "$runnerDirectory". $_invalidRunnerDirectoryMessage',
      );
    }
    return ExtensionPluginPlatform(key: key, runnerDirectory: runnerDirectory);
  }

  static final _validRunnerSegmentPattern = RegExp(r'^[A-Za-z0-9._-]+$');
  static final _windowsReservedDeviceNamePattern = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
    caseSensitive: false,
  );
  static const String _invalidRunnerDirectoryMessage =
      'Runner directory must be a non-empty relative path with forward-slash '
      r'segments matching ^[A-Za-z0-9._-]+$ that do not end with "." and are '
      'not Windows reserved device names.';

  /// Map key for [key].
  static const String keyKey = 'key';

  /// Map key for [runnerDirectory].
  static const String runnerDirectoryKey = 'runnerDirectory';

  /// Returns whether [path] is a valid project-relative plugin runner directory.
  ///
  /// A valid runner directory is a non-empty relative path using forward-slash
  /// segments matching `^[A-Za-z0-9._-]+$` where no segment ends with `.`
  /// (which also rejects `.` and `..`) or matches a Windows reserved device
  /// name (`CON`, `PRN`, `AUX`, `NUL`, `COM1`-`COM9`, `LPT1`-`LPT9`).
  static bool isValidRunnerDirectory(String path) => path
      .split('/')
      .every(
        (String segment) =>
            _validRunnerSegmentPattern.hasMatch(segment) &&
            !segment.endsWith('.') &&
            !_windowsReservedDeviceNamePattern.hasMatch(segment),
      );

  /// Deserializes a list of [ExtensionPluginPlatform] objects from RPC data.
  static List<ExtensionPluginPlatform> listFromJson(Object? rpcResult) {
    if (rpcResult case final List<Object?> list) {
      return <ExtensionPluginPlatform>[
        for (final Object? item in list)
          switch (item) {
            final Map<String, Object?> map => ExtensionPluginPlatform.fromJson(map),
            final Object? invalid => throw FormatException(
              'Invalid ExtensionPluginPlatform list element: expected Map<String, Object?>, got ${invalid.runtimeType}.',
            ),
          },
      ];
    }
    throw FormatException(
      'Invalid ExtensionPluginPlatform list: expected List<Object?>, got ${rpcResult.runtimeType}.',
    );
  }

  /// The `flutter.plugin.platforms.<key>` identifier (for example, `'tizen'` or
  /// `'linux'`).
  final String key;

  /// Optional project-relative runner directory path for pre-build native
  /// plugin injection (for example, `'tizen'` or `'elinux'`), or `null` if
  /// this platform does not use pre-build runner injection.
  final String? runnerDirectory;

  /// Serializes this platform declaration to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    keyKey: key,
    runnerDirectoryKey: ?runnerDirectory,
  };

  @override
  String toString() => 'ExtensionPluginPlatform(key: $key, runnerDirectory: $runnerDirectory)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionPluginPlatform &&
            other.key == key &&
            other.runnerDirectory == runnerDirectory);
  }

  @override
  int get hashCode => Object.hash(key, runnerDirectory);
}

/// Context passed to `BuildService.injectPlugins` when generating native
/// plugin registrants and build inputs inside a platform runner directory.
@immutable
final class ExtensionPluginInjectionContext {
  ExtensionPluginInjectionContext({
    required this.pluginPlatformKey,
    required this.plugins,
    required this.project,
    required this.releaseMode,
    required this.runnerDirectory,
  }) : assert(
         ExtensionBuildTarget.isValidPluginPlatformKey(pluginPlatformKey),
         'Invalid pluginPlatformKey "$pluginPlatformKey". '
         '${ExtensionBuildTarget.invalidPluginPlatformKeyMessage}',
       ),
       assert(
         runnerDirectory.isValidDirectoryUri,
         'runnerDirectory must be an absolute file: directory URI ending with "/": '
         '$runnerDirectory',
       );

  /// Deserializes an [ExtensionPluginInjectionContext] from a JSON-serializable map.
  factory ExtensionPluginInjectionContext.fromJson(Map<String, Object?> json) {
    final String pluginPlatformKey = json.requiredField<String>(pluginPlatformKeyKey);
    if (!ExtensionBuildTarget.isValidPluginPlatformKey(pluginPlatformKey)) {
      throw FormatException(
        'Invalid "$pluginPlatformKeyKey" field: "$pluginPlatformKey". '
        '${ExtensionBuildTarget.invalidPluginPlatformKeyMessage}',
      );
    }
    final List<ExtensionPlugin> plugins = ExtensionPlugin.listFromJson(
      json.requiredField<List<Object?>>(pluginsKey),
    );
    final project = ExtensionFlutterProject.fromJson(
      json.requiredField<Map<String, Object?>>(projectKey),
    );
    final bool releaseMode = json.requiredField<bool>(releaseModeKey);
    final Uri runnerDirectory = json.directoryUri(runnerDirectoryKey);
    return ExtensionPluginInjectionContext(
      pluginPlatformKey: pluginPlatformKey,
      plugins: plugins,
      project: project,
      releaseMode: releaseMode,
      runnerDirectory: runnerDirectory,
    );
  }

  /// Map key for [pluginPlatformKey].
  static const String pluginPlatformKeyKey = 'pluginPlatformKey';

  /// Map key for [plugins].
  static const String pluginsKey = 'plugins';

  /// Map key for [project].
  static const String projectKey = 'project';

  /// Map key for [releaseMode].
  static const String releaseModeKey = 'releaseMode';

  /// Map key for [runnerDirectory].
  static const String runnerDirectoryKey = 'runnerDirectory';

  /// The `flutter.plugin.platforms.<key>` identifier being injected (for
  /// example, `'custom_os'`).
  final String pluginPlatformKey;

  /// Resolved plugins declaring [pluginPlatformKey] in `pubspec.yaml`.
  final List<ExtensionPlugin> plugins;

  /// The Flutter project receiving generated native plugin tooling.
  final ExtensionFlutterProject project;

  /// Whether plugin tooling is being generated for a release build.
  final bool releaseMode;

  /// Absolute directory URI of the existing platform runner directory on disk
  /// (for example, `file:///workspace/app/custom_os/`).
  final Uri runnerDirectory;

  /// Serializes this context to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    pluginPlatformKeyKey: pluginPlatformKey,
    pluginsKey: <Map<String, Object?>>[
      for (final ExtensionPlugin plugin in plugins) plugin.toMap(),
    ],
    projectKey: project.toMap(),
    releaseModeKey: releaseMode,
    runnerDirectoryKey: runnerDirectory.toString(),
  };

  @override
  String toString() =>
      'ExtensionPluginInjectionContext(pluginPlatformKey: $pluginPlatformKey, '
      'plugins: $plugins, project: $project, releaseMode: $releaseMode, '
      'runnerDirectory: $runnerDirectory)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionPluginInjectionContext &&
            other.pluginPlatformKey == pluginPlatformKey &&
            _listEquality.equals(other.plugins, plugins) &&
            other.project == project &&
            other.releaseMode == releaseMode &&
            other.runnerDirectory == runnerDirectory);
  }

  @override
  int get hashCode => Object.hash(
    pluginPlatformKey,
    Object.hashAll(plugins),
    project,
    releaseMode,
    runnerDirectory,
  );
}
