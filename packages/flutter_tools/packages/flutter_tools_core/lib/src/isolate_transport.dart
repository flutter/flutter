// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

/// Internal transport utility for `ExtensionConnection` and
/// `ToolExtensionEntryPoint` (not partner API).
///
/// Wraps [sink] so every outbound payload is recursively copied into plain
/// mutable [Map] and [List] instances before crossing an `IsolateChannel`.
///
/// When a `const Map` (`_ConstMap`) crosses an `Isolate.spawnUri` isolate-group
/// boundary and does not already exist in the receiver's constant table,
/// `MapMessageDeserializationCluster` leaves its `_hashMask` at `0` (see
/// https://github.com/dart-lang/sdk/issues/65235). Indexing the received map
/// then trips `dart:_compact_hash` assertions under `--enable-asserts` and
/// silently misses lookups (`null` / `false`) in release mode. In addition,
/// view/cast wrappers such as `CastMap` cannot be sent across isolate groups at
/// all. Iterating `Map.entries` avoids indexing `_ConstMap` while materializing
/// plain mutable maps and lists.
///
/// This sanitizer is total: maps whose keys are all [String]s are copied into
/// `Map<String, Object?>`, and maps containing non-[String] or `null` keys are
/// copied into `Map<Object?, Object?>` so receiver-side shape validation can
/// reject them without throwing inside `sink.add`.
StreamSink<Object?> sanitizeIsolateSink(StreamSink<Object?> sink) => _SanitizingStreamSink(sink);

Object? _sanitizeIsolatePayload(Object? value) => switch (value) {
  final Map<Object?, Object?> map => _sanitizeIsolateMap(map),
  final List<Object?> list => <Object?>[
    for (final Object? element in list) _sanitizeIsolatePayload(element),
  ],
  _ => value,
};

Map<Object?, Object?> _sanitizeIsolateMap(Map<Object?, Object?> map) {
  final stringMap = <String, Object?>{};
  for (final MapEntry(:Object? key, :Object? value) in map.entries) {
    if (key is! String) {
      return <Object?, Object?>{
        for (final MapEntry(:Object? key, :Object? value) in map.entries)
          _sanitizeIsolatePayload(key): _sanitizeIsolatePayload(value),
      };
    }
    stringMap[key] = _sanitizeIsolatePayload(value);
  }
  return stringMap;
}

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
