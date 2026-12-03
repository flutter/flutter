// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../json_utils.dart';

const _stringListEquality = ListEquality<String>();

Uri _parseFileUri(String rawValue, String fieldName, String typeName) {
  final Uri? uri = Uri.tryParse(rawValue);
  if (uri != null && uri.isValidFileUri) {
    return uri;
  }
  throw FormatException('Invalid "$fieldName" in $typeName: expected an absolute file: URI.');
}

/// Preferred link mode for native code assets built by Dart build and link hooks.
enum ExtensionLinkModePreference {
  /// Build native code assets as dynamic libraries.
  dynamic('dynamic'),

  /// Build native code assets as static libraries.
  static('static'),

  /// Prefer dynamic libraries, falling back to static libraries when necessary.
  preferDynamic('prefer-dynamic'),

  /// Prefer static libraries, falling back to dynamic libraries when necessary.
  preferStatic('prefer-static');

  const ExtensionLinkModePreference(this.wireName);

  /// Serialized wire representation of this link mode preference.
  final String wireName;

  /// Parses an [ExtensionLinkModePreference] from its [wireName].
  ///
  /// Throws an [ArgumentError] if [value] does not match a known preference.
  static ExtensionLinkModePreference fromWireName(String value) => values.singleWhere(
    (ExtensionLinkModePreference element) => element.wireName == value,
    orElse: () => throw ArgumentError.value(
      value,
      'value',
      'Unsupported link mode preference. Supported values are: '
          '${values.map((ExtensionLinkModePreference e) => e.wireName).join(', ')}.',
    ),
  );
}

/// Windows Developer Command Prompt script configuration for a C compiler
/// toolchain in [ExtensionWindowsCCompilerConfig].
@immutable
final class ExtensionDeveloperCommandPrompt {
  ExtensionDeveloperCommandPrompt({required this.script, this.arguments = const <String>[]})
    : assert(script.isValidFileUri, 'script must be an absolute file: URI: $script');

  /// Deserializes an [ExtensionDeveloperCommandPrompt] from a JSON-serializable map.
  factory ExtensionDeveloperCommandPrompt.fromJson(Map<String, Object?> json) {
    return ExtensionDeveloperCommandPrompt(
      script: _parseFileUri(
        json.requiredField<String>(scriptKey),
        scriptKey,
        'ExtensionDeveloperCommandPrompt',
      ),
      arguments: json.stringIterable(argumentsKey).toList(),
    );
  }

  /// Map key for [arguments].
  @visibleForTesting
  static const String argumentsKey = 'arguments';

  /// Map key for [script].
  @visibleForTesting
  static const String scriptKey = 'script';

  /// Absolute `file:` URI to the batch script that configures compiler
  /// environment variables on Windows.
  final Uri script;

  /// Arguments passed when invoking [script].
  final List<String> arguments;

  /// Serializes this developer command prompt configuration to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    scriptKey: script.toString(),
    if (arguments.isNotEmpty) argumentsKey: arguments,
  };

  @override
  String toString() => 'ExtensionDeveloperCommandPrompt(script: $script, arguments: $arguments)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionDeveloperCommandPrompt &&
            other.script == script &&
            _stringListEquality.equals(other.arguments, arguments));
  }

  @override
  int get hashCode => Object.hash(script, _stringListEquality.hash(arguments));
}

/// Windows-specific C compiler configuration in [ExtensionCCompilerConfig].
@immutable
final class ExtensionWindowsCCompilerConfig {
  const ExtensionWindowsCCompilerConfig({this.developerCommandPrompt});

  /// Deserializes an [ExtensionWindowsCCompilerConfig] from a JSON-serializable map.
  factory ExtensionWindowsCCompilerConfig.fromJson(Map<String, Object?> json) {
    final Map<String, Object?>? rawPrompt = json.nullableField<Map<String, Object?>>(
      developerCommandPromptKey,
    );
    return ExtensionWindowsCCompilerConfig(
      developerCommandPrompt: rawPrompt != null
          ? ExtensionDeveloperCommandPrompt.fromJson(rawPrompt)
          : null,
    );
  }

  /// Map key for [developerCommandPrompt].
  @visibleForTesting
  static const String developerCommandPromptKey = 'developerCommandPrompt';

  /// Optional Developer Command Prompt setup script configuration.
  final ExtensionDeveloperCommandPrompt? developerCommandPrompt;

  /// Serializes this Windows C compiler configuration to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    developerCommandPromptKey: ?developerCommandPrompt?.toMap(),
  };

  @override
  String toString() =>
      'ExtensionWindowsCCompilerConfig(developerCommandPrompt: $developerCommandPrompt)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionWindowsCCompilerConfig &&
            other.developerCommandPrompt == developerCommandPrompt);
  }

  @override
  int get hashCode => developerCommandPrompt.hashCode;
}

/// C compiler toolchain configuration for running Dart build and link hooks
/// (`native_assets`) on an extension build target.
///
/// Groups the archiver ([ar]), C compiler ([cc]), and linker ([ld]) executable
/// URIs together so partial compiler configurations cannot be constructed.
@immutable
final class ExtensionCCompilerConfig {
  ExtensionCCompilerConfig({required this.ar, required this.cc, required this.ld, this.windows})
    : assert(ar.isValidFileUri, 'ar must be an absolute file: URI: $ar'),
      assert(cc.isValidFileUri, 'cc must be an absolute file: URI: $cc'),
      assert(ld.isValidFileUri, 'ld must be an absolute file: URI: $ld');

  /// Deserializes an [ExtensionCCompilerConfig] from a JSON-serializable map.
  factory ExtensionCCompilerConfig.fromJson(Map<String, Object?> json) {
    final Map<String, Object?>? rawWindows = json.nullableField<Map<String, Object?>>(windowsKey);
    return ExtensionCCompilerConfig(
      ar: _parseFileUri(json.requiredField<String>(arKey), arKey, 'ExtensionCCompilerConfig'),
      cc: _parseFileUri(json.requiredField<String>(ccKey), ccKey, 'ExtensionCCompilerConfig'),
      ld: _parseFileUri(json.requiredField<String>(ldKey), ldKey, 'ExtensionCCompilerConfig'),
      windows: rawWindows != null ? ExtensionWindowsCCompilerConfig.fromJson(rawWindows) : null,
    );
  }

  /// Map key for [ar].
  @visibleForTesting
  static const String arKey = 'ar';

  /// Map key for [cc].
  @visibleForTesting
  static const String ccKey = 'cc';

  /// Map key for [ld].
  @visibleForTesting
  static const String ldKey = 'ld';

  /// Map key for [windows].
  @visibleForTesting
  static const String windowsKey = 'windows';

  /// Absolute `file:` URI to the archiver (`ar`) executable.
  final Uri ar;

  /// Absolute `file:` URI to the C compiler (`cc`) executable.
  final Uri cc;

  /// Absolute `file:` URI to the linker (`ld`) executable.
  final Uri ld;

  /// Optional Windows-specific C compiler configuration.
  final ExtensionWindowsCCompilerConfig? windows;

  /// Serializes the compiler configuration to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    arKey: ar.toString(),
    ccKey: cc.toString(),
    ldKey: ld.toString(),
    windowsKey: ?windows?.toMap(),
  };

  @override
  String toString() => 'ExtensionCCompilerConfig(ar: $ar, cc: $cc, ld: $ld, windows: $windows)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionCCompilerConfig &&
            other.ar == ar &&
            other.cc == cc &&
            other.ld == ld &&
            other.windows == windows);
  }

  @override
  int get hashCode => Object.hash(ar, cc, ld, windows);
}

/// Configuration for running Dart build and link hooks (`package:code_assets`)
/// for an extension build target.
@immutable
final class ExtensionNativeAssetsConfig {
  ExtensionNativeAssetsConfig({
    required this.targetArchitecture,
    required this.targetOs,
    this.cCompilerConfig,
    this.linkModePreference = ExtensionLinkModePreference.dynamic,
  }) : assert(
         isValidTargetArchitecture(targetArchitecture),
         'Invalid targetArchitecture "$targetArchitecture": $_invalidTargetArchitectureMessage',
       ),
       assert(isValidTargetOs(targetOs), 'Invalid targetOs "$targetOs": $_invalidTargetOsMessage');

  /// Deserializes an [ExtensionNativeAssetsConfig] from a JSON-serializable map.
  factory ExtensionNativeAssetsConfig.fromJson(Map<String, Object?> json) {
    final String targetArchitecture = json.requiredField<String>(targetArchitectureKey);
    if (!isValidTargetArchitecture(targetArchitecture)) {
      throw FormatException(
        'Missing or invalid "$targetArchitectureKey" ("$targetArchitecture") for '
        'ExtensionNativeAssetsConfig: $_invalidTargetArchitectureMessage',
      );
    }
    final String targetOs = json.requiredField<String>(targetOsKey);
    if (!isValidTargetOs(targetOs)) {
      throw FormatException(
        'Missing or invalid "$targetOsKey" ("$targetOs") for '
        'ExtensionNativeAssetsConfig: $_invalidTargetOsMessage',
      );
    }
    final Map<String, Object?>? rawCompilerConfig = json.nullableField<Map<String, Object?>>(
      cCompilerConfigKey,
    );
    final String? rawLinkModePreference = json.nullableField<String>(linkModePreferenceKey);
    final ExtensionLinkModePreference linkModePreference;
    if (rawLinkModePreference == null) {
      linkModePreference = ExtensionLinkModePreference.dynamic;
    } else {
      try {
        linkModePreference = ExtensionLinkModePreference.fromWireName(rawLinkModePreference);
      } on ArgumentError catch (e) {
        throw FormatException(
          'Invalid "$linkModePreferenceKey" ("$rawLinkModePreference") for '
          'ExtensionNativeAssetsConfig: ${e.message}',
        );
      }
    }
    return ExtensionNativeAssetsConfig(
      targetArchitecture: targetArchitecture,
      targetOs: targetOs,
      cCompilerConfig: rawCompilerConfig != null
          ? ExtensionCCompilerConfig.fromJson(rawCompilerConfig)
          : null,
      linkModePreference: linkModePreference,
    );
  }

  /// Deserializes a list of [ExtensionNativeAssetsConfig] objects from JSON or RPC data.
  static List<ExtensionNativeAssetsConfig> listFromJson(Object? raw) {
    if (raw case final List<Object?> list) {
      return <ExtensionNativeAssetsConfig>[
        for (final Object? item in list)
          switch (item) {
            final Map<String, Object?> map => ExtensionNativeAssetsConfig.fromJson(map),
            final Object? invalid => throw FormatException(
              'Invalid ExtensionNativeAssetsConfig list element: '
              'expected Map<String, Object?>, got ${invalid.runtimeType}.',
            ),
          },
      ];
    }
    throw FormatException(
      'Invalid ExtensionNativeAssetsConfig list: expected List<Object?>, got ${raw.runtimeType}.',
    );
  }

  // Matches package:code_assets's known OS.values names.
  static const _supportedTargetOperatingSystems = <String>{
    'android',
    'fuchsia',
    'ios',
    'linux',
    'macos',
    'windows',
  };

  // Matches package:code_assets's known Architecture.values names.
  static const _supportedTargetArchitectures = <String>{
    'arm',
    'arm64',
    'arm64e',
    'ia32',
    'riscv32',
    'riscv64',
    'x64',
  };

  static const String _invalidTargetOsMessage =
      'Supported target operating systems are: android, fuchsia, ios, linux, macos, windows.';
  static const String _invalidTargetArchitectureMessage =
      'Supported target architectures are: arm, arm64, arm64e, ia32, riscv32, riscv64, x64.';

  /// Returns whether [value] is a supported `package:code_assets` target OS
  /// (`android`, `fuchsia`, `ios`, `linux`, `macos`, or `windows`).
  static bool isValidTargetOs(String value) => _supportedTargetOperatingSystems.contains(value);

  /// Returns whether [value] is a supported `package:code_assets` target CPU
  /// architecture (`arm`, `arm64`, `arm64e`, `ia32`, `riscv32`, `riscv64`, or `x64`).
  static bool isValidTargetArchitecture(String value) =>
      _supportedTargetArchitectures.contains(value);

  /// Map key for [cCompilerConfig].
  @visibleForTesting
  static const String cCompilerConfigKey = 'cCompilerConfig';

  /// Map key for [linkModePreference].
  @visibleForTesting
  static const String linkModePreferenceKey = 'linkModePreference';

  /// Map key for [targetArchitecture].
  @visibleForTesting
  static const String targetArchitectureKey = 'targetArchitecture';

  /// Map key for [targetOs].
  @visibleForTesting
  static const String targetOsKey = 'targetOs';

  /// Target operating system for `CodeAsset` hooks (`'android'`, `'fuchsia'`,
  /// `'ios'`, `'linux'`, `'macos'`, or `'windows'`).
  ///
  /// Custom extension targets support `'linux'`, `'windows'`, and `'fuchsia'`
  /// directly; `'android'`, `'ios'`, and `'macos'` require platform SDK version
  /// configuration and must use built-in target platforms.
  final String targetOs;

  /// Target CPU architecture for `CodeAsset` hooks (`'arm'`, `'arm64'`,
  /// `'arm64e'`, `'ia32'`, `'riscv32'`, `'riscv64'`, or `'x64'`).
  final String targetArchitecture;

  /// Optional C compiler toolchain configuration for `CodeAsset` hooks.
  final ExtensionCCompilerConfig? cCompilerConfig;

  /// Preferred link mode for `CodeAsset` hooks.
  final ExtensionLinkModePreference linkModePreference;

  /// Serializes the configuration to a JSON-serializable map.
  Map<String, Object?> toMap() => <String, Object?>{
    targetOsKey: targetOs,
    targetArchitectureKey: targetArchitecture,
    cCompilerConfigKey: ?cCompilerConfig?.toMap(),
    linkModePreferenceKey: linkModePreference.wireName,
  };

  @override
  String toString() =>
      'ExtensionNativeAssetsConfig(targetOs: $targetOs, '
      'targetArchitecture: $targetArchitecture, '
      'cCompilerConfig: $cCompilerConfig, '
      'linkModePreference: $linkModePreference)';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExtensionNativeAssetsConfig &&
            other.targetOs == targetOs &&
            other.targetArchitecture == targetArchitecture &&
            other.cCompilerConfig == cCompilerConfig &&
            other.linkModePreference == linkModePreference);
  }

  @override
  int get hashCode =>
      Object.hash(targetOs, targetArchitecture, cCompilerConfig, linkModePreference);
}
