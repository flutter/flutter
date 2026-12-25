// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:test/test.dart';

void main() {
  test('PlatformDispatcher.onKeyData unpacks every KeyData field', () async {
    // The fixed-length head of a KeyDataPacket is the character length followed by the six fields
    // of `KeyData`, eight bytes each, and the character bytes come after it. See
    // lib/ui/window/key_data_packet.h and lib/ui/window/key_data.h for the layout and the field
    // order.
    ByteData buildPacket(int deviceType, {String character = ''}) {
      final List<int> characterBytes = utf8.encode(character);
      const int kHeadBytes = 7 * 8;
      final packet = ByteData(kHeadBytes + characterBytes.length);
      var slot = 0;
      void put(int value) => packet.setInt64(8 * slot++, value, Endian.little);
      put(characterBytes.length);
      put(0x11); // timestamp
      put(1); // type: up
      put(0x22); // physical
      put(0x33); // logical
      put(1); // synthesized
      put(deviceType);
      for (var i = 0; i < characterBytes.length; i += 1) {
        packet.setUint8(kHeadBytes + i, characterBytes[i]);
      }
      return packet;
    }

    final KeyDataCallback? originalOnKeyData = PlatformDispatcher.instance.onKeyData;
    final events = <KeyData>[];
    PlatformDispatcher.instance.onKeyData = (KeyData data) {
      events.add(data);
      return true;
    };
    addTearDown(() {
      PlatformDispatcher.instance.onKeyData = originalOnKeyData;
    });

    // Consume each packet before pushing the next, so every assertion sees exactly one event.
    Future<KeyData> pushPacket(int deviceType, {String character = ''}) async {
      channelBuffers.push(
        'flutter/keydata',
        buildPacket(deviceType, character: character),
        (ByteData? _) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      return events.removeAt(0);
    }

    // Every field, so that a field read from the wrong offset fails here rather than arriving as a
    // plausible value.
    final KeyData upFromDirectionalPad = await pushPacket(1);
    expect(upFromDirectionalPad.deviceType, KeyEventDeviceType.directionalPad);
    expect(upFromDirectionalPad.timeStamp, const Duration(microseconds: 0x11));
    expect(upFromDirectionalPad.type, KeyEventType.up);
    expect(upFromDirectionalPad.physical, 0x22);
    expect(upFromDirectionalPad.logical, 0x33);
    expect(upFromDirectionalPad.synthesized, isTrue);
    expect(upFromDirectionalPad.character, isNull);

    // The wire value of a device type is the index of its dart:ui enum value, which is what keeps
    // the five declarations of this enum interchangeable.
    for (final KeyEventDeviceType deviceType in KeyEventDeviceType.values) {
      expect((await pushPacket(deviceType.index)).deviceType, deviceType);
    }

    // The character bytes start after the fixed-length head, so reading the sixth field must not
    // move where they begin. A multi-byte character makes a one-field slip visible.
    final KeyData withCharacter = await pushPacket(0, character: '\u00ea');
    expect(withCharacter.character, '\u00ea');
    expect(withCharacter.deviceType, KeyEventDeviceType.keyboard);
  });

  test('ViewConstraints.tight', () {
    final tightConstraints = ViewConstraints.tight(const Size(200, 300));
    expect(tightConstraints.minWidth, 200);
    expect(tightConstraints.maxWidth, 200);
    expect(tightConstraints.minHeight, 300);
    expect(tightConstraints.maxHeight, 300);

    expect(tightConstraints.isTight, true);
    expect(tightConstraints.isSatisfiedBy(const Size(200, 300)), true);
    expect(tightConstraints.isSatisfiedBy(const Size(400, 500)), false);
    expect(tightConstraints / 2, ViewConstraints.tight(const Size(100, 150)));
  });

  test('ViewConstraints unconstrained', () {
    const defaultValues = ViewConstraints();
    expect(defaultValues.minWidth, 0);
    expect(defaultValues.maxWidth, double.infinity);
    expect(defaultValues.minHeight, 0);
    expect(defaultValues.maxHeight, double.infinity);

    expect(defaultValues.isTight, false);
    expect(defaultValues.isSatisfiedBy(const Size(200, 300)), true);
    expect(defaultValues.isSatisfiedBy(const Size(400, 500)), true);
    expect(defaultValues / 2, const ViewConstraints());
  });

  test('ViewConstraints', () {
    const constraints = ViewConstraints(
      minWidth: 100,
      maxWidth: 200,
      minHeight: 300,
      maxHeight: 400,
    );
    expect(constraints.minWidth, 100);
    expect(constraints.maxWidth, 200);
    expect(constraints.minHeight, 300);
    expect(constraints.maxHeight, 400);

    expect(constraints.isTight, false);
    expect(constraints.isSatisfiedBy(const Size(200, 300)), true);
    expect(constraints.isSatisfiedBy(const Size(400, 500)), false);
    expect(
      constraints / 2,
      const ViewConstraints(minWidth: 50, maxWidth: 100, minHeight: 150, maxHeight: 200),
    );
  });

  test('scheduleWarmupFrame should call both callbacks and flush microtasks', () async {
    var microtaskFlushed = false;
    var beginFrameCalled = false;
    final drawFrameCalled = Completer<void>();
    PlatformDispatcher.instance.scheduleWarmUpFrame(
      beginFrame: () {
        expect(microtaskFlushed, false);
        expect(drawFrameCalled.isCompleted, false);
        expect(beginFrameCalled, false);
        beginFrameCalled = true;
        scheduleMicrotask(() {
          expect(microtaskFlushed, false);
          expect(drawFrameCalled.isCompleted, false);
          microtaskFlushed = true;
        });
        expect(microtaskFlushed, false);
      },
      drawFrame: () {
        expect(beginFrameCalled, true);
        expect(microtaskFlushed, true);
        expect(drawFrameCalled.isCompleted, false);
        drawFrameCalled.complete();
      },
    );
    await drawFrameCalled.future;
    expect(beginFrameCalled, true);
    expect(drawFrameCalled.isCompleted, true);
    expect(microtaskFlushed, true);
  });
}
