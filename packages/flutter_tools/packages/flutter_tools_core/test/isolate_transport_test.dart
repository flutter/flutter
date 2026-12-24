// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/isolate_transport.dart';
import 'package:test/test.dart';

void main() {
  group('sanitizeIsolateSink', () {
    test('materializes const maps, CastMaps, and lists into plain mutable collections', () async {
      final controller = StreamController<Object?>();
      final StreamSink<Object?> sink = sanitizeIsolateSink(controller.sink);

      final Future<List<Object?>> receivedFuture = controller.stream.toList();
      final rawCastSource = <Object?, Object?>{'cast': 'value'};
      sink.add(<String, Object?>{
        'constMap': const <String, Object?>{
          'nested': <String, Object?>{'k': 'v'},
          'list': <Object?>[
            <String, Object?>{'item': 1},
          ],
        },
        'castMap': rawCastSource.cast<String, Object?>(),
      });
      await sink.addStream(
        Stream<Object?>.fromIterable(const <Object?>[
          <String, Object?>{'fromStream': true},
          'primitive',
        ]),
      );
      await sink.close();

      final List<Object?> received = await receivedFuture;
      expect(received, hasLength(3));

      final first = received[0]! as Map<String, Object?>;
      final constMap = first['constMap']! as Map<String, Object?>;
      final nested = constMap['nested']! as Map<String, Object?>;
      final list = constMap['list']! as List<Object?>;
      final item = list.first! as Map<String, Object?>;
      final sanitizedCast = first['castMap']! as Map<String, Object?>;

      // Verify every copied map/list is mutable (not _ConstMap / UnmodifiableList / CastMap).
      constMap['mutated'] = true;
      nested['mutated'] = true;
      list.add('added');
      item['mutated'] = true;
      sanitizedCast['mutated'] = true;

      expect(sanitizedCast['cast'], 'value');

      final second = received[1]! as Map<String, Object?>;
      second['mutated'] = true;
      expect(second['fromStream'], isTrue);
      expect(received[2], 'primitive');
    });

    test('preserves maps with non-String or null keys as mutable Map<Object?, Object?>', () async {
      final controller = StreamController<Object?>();
      final StreamSink<Object?> sink = sanitizeIsolateSink(controller.sink);

      final Future<List<Object?>> receivedFuture = controller.stream.toList();
      sink
        ..add(const <Object?, Object?>{
          1: 'intValue',
          null: <String, Object?>{'nested': 'ok'},
        })
        ..add(<Object?, Object?>{
          'ok': 1,
          2: const <Object?, Object?>{null: 'deep'},
        });
      await sink.close();

      final List<Object?> received = await receivedFuture;
      expect(received, hasLength(2));

      final first = received[0]! as Map<Object?, Object?>;
      expect(first, isNot(isA<Map<String, Object?>>()));
      expect(first[1], 'intValue');
      final firstNested = first[null]! as Map<String, Object?>;
      firstNested['mutated'] = true;
      first['added'] = true;

      final second = received[1]! as Map<Object?, Object?>;
      expect(second, isNot(isA<Map<String, Object?>>()));
      expect(second['ok'], 1);
      final deep = second[2]! as Map<Object?, Object?>;
      expect(deep[null], 'deep');
      deep['mutated'] = true;
    });
  });
}
