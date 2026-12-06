// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'exception.dart';

const _kRpcRequestDataKey = 'request';
final _kWindowsDriveSegmentPattern = RegExp(r'^[a-zA-Z]:$');

/// Internal transport utility for `ExtensionConnection` and
/// `ToolExtensionEntryPoint` (not partner API).
///
/// Wraps [sink] so every outbound payload is recursively copied into plain
/// mutable [Map] and [List] instances before crossing an `IsolateChannel`.
///
/// Sending a `const Map` (`_ImmutableMap`) across `Isolate.spawnUri`
/// isolate-group boundaries leaves its internal hash index uninitialized in a
/// way that trips `dart:_compact_hash` assertions when indexed under
/// `--enable-asserts`, and view/cast wrappers such as `CastMap` cannot be sent
/// across isolate groups at all. Iterating `Map.entries` avoids indexing
/// `_ImmutableMap` while materializing plain mutable maps and lists.
StreamSink<Object?> sanitizeIsolateSink(StreamSink<Object?> sink) => _SanitizingStreamSink(sink);

Object? _sanitizeIsolatePayload(Object? value) => switch (value) {
  final Map<Object?, Object?> map => <String, Object?>{
    for (final MapEntry(:Object? key, :Object? value) in map.entries)
      key! as String: _sanitizeIsolatePayload(value),
  },
  final List<Object?> list => <Object?>[
    for (final Object? element in list) _sanitizeIsolatePayload(element),
  ],
  _ => value,
};

final class _SanitizingStreamSink implements StreamSink<Object?> {
  _SanitizingStreamSink(this._sink);

  final StreamSink<Object?> _sink;

  @override
  void add(Object? event) => _sink.add(_sanitizeIsolatePayload(event));

  @override
  void addError(Object error, [StackTrace? stackTrace]) => _sink.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<Object?> stream) =>
      _sink.addStream(stream.map(_sanitizeIsolatePayload));

  @override
  Future<void> close() => _sink.close();

  @override
  Future<void> get done => _sink.done;
}

/// Translates a JSON-RPC 2.0 error with [code], [message], and optional [data]
/// into a [ToolExtensionException] when [code] represents a domain error
/// (`-32001`) or unsupported optional capability (`-32002`), stripping
/// `json_rpc_2`'s injected `'request'` entry and any non-string keys from
/// [data].
///
/// Returns `null` for other JSON-RPC error codes.
ToolExtensionException? tryParseToolExtensionRpcError({
  required int code,
  required String message,
  Object? data,
}) {
  if (code != ToolExtensionException.domainErrorCode &&
      code != ToolExtensionException.unsupportedCapabilityErrorCode) {
    return null;
  }
  Map<String, Object?>? extractedData;
  if (data is Map) {
    final extracted = <String, Object?>{
      for (final MapEntry(:Object? key, :Object? value) in data.entries)
        if (key is String && key != _kRpcRequestDataKey) key: value,
    };
    if (extracted.isNotEmpty) {
      extractedData = extracted;
    }
  }
  return ToolExtensionException(message, code: code, data: extractedData);
}

/// Validation helpers for file system [Uri]s exchanged over the tool
/// extension protocol.
extension ExtensionUriValidation on Uri {
  bool get _isAbsoluteFileUri => isScheme('file') && hasAbsolutePath && !hasQuery && !hasFragment;

  /// Whether this URI is an absolute `file:` directory URI ending with a
  /// trailing slash (`/`).
  bool get isValidDirectoryUri => _isAbsoluteFileUri && path.endsWith('/');

  /// Whether this URI is an absolute `file:` URI that does not end with a
  /// trailing slash (`/`).
  bool get isValidFileUri => _isAbsoluteFileUri && !path.endsWith('/');

  /// Whether this URI is an absolute `file:` URI pointing to a non-root file or
  /// bundle directory, with no query or fragment components.
  bool get isValidArtifactUri {
    if (!_isAbsoluteFileUri) {
      return false;
    }
    final nonEmptySegments = <String>[
      for (final String segment in pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (nonEmptySegments.isEmpty) {
      return false;
    }
    if (host.isEmpty &&
        nonEmptySegments.length == 1 &&
        _kWindowsDriveSegmentPattern.hasMatch(nonEmptySegments.single)) {
      return false;
    }
    return true;
  }
}

/// Shared JSON deserialization utilities for Flutter tool extension models.
extension ExtensionJsonParsing on Map<String, Object?> {
  /// Extracts a required non-null field of type [T] from this JSON map,
  /// throwing a [FormatException] if the key is missing, `null`, or not of
  /// type [T].
  T requiredField<T extends Object>(String key) {
    final Object? value = this[key];
    return switch (value) {
      final T typedValue => typedValue,
      null => throw FormatException('Missing required "$key" (expected $T).'),
      _ => throw FormatException('Invalid "$key": expected $T, got ${value.runtimeType}.'),
    };
  }

  /// Extracts an optional field of type [T] from this JSON map, returning
  /// [defaultValue] if the value is `null`, or throwing a [FormatException]
  /// if a non-null value is not of type [T].
  T optionalField<T>(String key, {required T defaultValue}) {
    final Object? value = this[key];
    return switch (value) {
      null => defaultValue,
      final T typedValue => typedValue,
      _ => throw FormatException('Invalid "$key": expected $T, got ${value.runtimeType}.'),
    };
  }

  /// Extracts an optional nullable field of type [T] from this JSON map,
  /// returning `null` if the value is missing or `null`, or throwing a
  /// [FormatException] if a non-null value is not of type [T].
  T? nullableField<T extends Object>(String key) => optionalField<T?>(key, defaultValue: null);

  /// Extracts an optional iterable of [String]s from this JSON map, returning
  /// [defaultValue] if the value is `null`, or throwing a [FormatException]
  /// if the value is not an [Iterable] or contains non-[String] elements.
  Iterable<String> stringIterable(String key, {Iterable<String> defaultValue = const <String>[]}) {
    final Object? value = this[key];
    return switch (value) {
      final Iterable<Object?> items => <String>[
        for (final Object? item in items)
          switch (item) {
            final String element => element,
            _ => throw FormatException(
              'Invalid "$key" element: expected String, got ${item.runtimeType}.',
            ),
          },
      ],
      null => defaultValue,
      _ => throw FormatException(
        'Invalid "$key": expected Iterable<String>, got ${value.runtimeType}.',
      ),
    };
  }

  /// Extracts an optional set of unique [String]s from a JSON list at [key],
  /// returning [defaultValue] if the key is missing or `null`, or throwing
  /// a [FormatException] if the value is not an [Iterable], contains
  /// non-[String] elements, or contains empty elements when [rejectEmpty] is
  /// `true`.
  ///
  /// If [trim] is `true`, leading and trailing whitespace is stripped from each
  /// string before checking [rejectEmpty].
  Set<String> stringSet(
    String key, {
    Set<String> defaultValue = const <String>{},
    bool rejectEmpty = false,
    bool trim = false,
  }) {
    final Iterable<String> items = stringIterable(key, defaultValue: defaultValue);
    final result = <String>{};
    for (final item in items) {
      final String value = trim ? item.trim() : item;
      if (rejectEmpty && value.isEmpty) {
        throw FormatException('Invalid "$key" element: expected non-empty String, got "$item".');
      }
      result.add(value);
    }
    return Set<String>.unmodifiable(result);
  }

  /// Extracts a required map of [String] keys to [String] values from this
  /// JSON map.
  ///
  /// Throws a [FormatException] if [key] is missing, `null`, not a
  /// `Map<String, Object?>`, or contains non-[String] values.
  Map<String, String> stringMap(String key) {
    return <String, String>{
      for (final MapEntry(key: entryKey, :value) in requiredField<Map<String, Object?>>(
        key,
      ).entries)
        entryKey: switch (value) {
          final String v => v,
          _ => throw FormatException(
            'Invalid "$entryKey" value: expected String, got ${value.runtimeType}.',
          ),
        },
    };
  }

  /// Extracts a trailing-slash-terminated absolute `file:` directory [Uri] from
  /// this JSON map, throwing a [FormatException] if the key is missing, not a
  /// [String], or not a valid directory URI.
  Uri directoryUri(String key) {
    final String rawUri = requiredField<String>(key);
    final Uri? uri = Uri.tryParse(rawUri);
    if (uri != null && uri.isValidDirectoryUri) {
      return uri;
    }
    throw FormatException('Invalid "$key": expected trailing-slash-terminated absolute file: URI.');
  }

  /// Extracts a required non-root absolute `file:` artifact [Uri] (file or
  /// bundle directory) from this JSON map, throwing a [FormatException] if the
  /// key is missing, not a [String], or not a valid artifact URI.
  Uri artifactUri(String key) => _parseArtifactUri(requiredField<String>(key), key);

  /// Extracts an optional non-root absolute `file:` artifact [Uri] (file or
  /// bundle directory) from this JSON map, returning `null` if the key is
  /// missing or `null`, or throwing a [FormatException] if a non-null value is
  /// not a [String] or not a valid artifact URI.
  Uri? nullableArtifactUri(String key) {
    final String? rawUri = nullableField<String>(key);
    return rawUri == null ? null : _parseArtifactUri(rawUri, key);
  }
}

Uri _parseArtifactUri(String rawUri, String key) {
  final Uri? uri = Uri.tryParse(rawUri);
  if (uri != null && uri.isValidArtifactUri) {
    return uri;
  }
  throw FormatException('Invalid "$key": must be a non-root absolute "file:" URI.');
}
