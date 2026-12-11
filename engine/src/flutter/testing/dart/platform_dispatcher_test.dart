// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:test/test.dart';

void main() {
  test('PlatformDispatcher.onKeyData unpacks the device type', () async {
    // The fixed-length head of a KeyDataPacket is the character length followed by the six fields
    // of `KeyData`, eight bytes each. See lib/ui/window/key_data_packet.h and
    // lib/ui/window/key_data.h for the layout and the field order.
    ByteData buildPacket(int deviceType) {
      final packet = ByteData(7 * 8);
      var slot = 0;
      void put(int value) => packet.setInt64(8 * slot++, value, Endian.little);
      put(0); // character length
      put(0x11); // timestamp
      put(0); // type: down
      put(0x22); // physical
      put(0x33); // logical
      put(0); // synthesized
      put(deviceType); // device_type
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

    // The flutter/keydata channel holds a single message, so each packet has to be drained before
    // the next one is pushed.
    Future<KeyData> pushPacket(int deviceType) async {
      channelBuffers.push('flutter/keydata', buildPacket(deviceType), (ByteData? _) {});
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      return events.removeAt(0);
    }

    final KeyData fromDirectionalPad = await pushPacket(1);
    expect(fromDirectionalPad.deviceType, KeyEventDeviceType.directionalPad);
    expect(fromDirectionalPad.physical, 0x22);
    expect(fromDirectionalPad.logical, 0x33);

    // A device type this version of dart:ui does not know about.
    final KeyData fromFuture = await pushPacket(99);
    expect(fromFuture.deviceType, KeyEventDeviceType.keyboard);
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
