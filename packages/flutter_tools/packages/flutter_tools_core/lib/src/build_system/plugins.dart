// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../json_utils.dart';

const _deepEquality = DeepCollectionEquality();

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
