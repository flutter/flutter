// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Records the calls sent on the platform channel. The platform answers
  // `Magnifier.isSystemMagnifierSupported` with `supported` and
  // `Magnifier.showSystemMagnifier` with `showResult`.
  List<MethodCall> recordPlatformCalls({bool? supported = true, bool? showResult}) {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        calls.add(call);
        return switch (call.method) {
          'Magnifier.isSystemMagnifierSupported' => supported,
          'Magnifier.showSystemMagnifier' => showResult,
          _ => null,
        };
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    return calls;
  }

  // Runs the rest of the test as on `platform`.
  void setTargetPlatform(TargetPlatform platform) {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
  }

  // Gets the system magnifier as on iOS, from a platform that has one.
  Future<SystemMagnifier> getMagnifier() async {
    recordPlatformCalls();
    setTargetPlatform(TargetPlatform.iOS);
    return (await SystemMagnifier.instance)!;
  }

  test('instance is null and asks nothing on platforms other than iOS', () async {
    final List<MethodCall> calls = recordPlatformCalls();

    for (final TargetPlatform platform in TargetPlatform.values) {
      if (platform == TargetPlatform.iOS) {
        continue;
      }
      setTargetPlatform(platform);
      expect(await SystemMagnifier.instance, isNull);
    }

    expect(calls, isEmpty);
  });

  test('instance is null and asks nothing on the web', () async {
    final List<MethodCall> calls = recordPlatformCalls();
    setTargetPlatform(TargetPlatform.iOS);

    expect(await SystemMagnifier.instance, isNull);
    expect(calls, isEmpty);
  }, skip: !kIsWeb); // [intended] This tests the web, where there is no system magnifier.

  test('instance is null on iOS when the platform has no system magnifier', () async {
    final List<MethodCall> calls = recordPlatformCalls(supported: false);
    setTargetPlatform(TargetPlatform.iOS);

    expect(await SystemMagnifier.instance, isNull);
    expect(calls, <Matcher>[isMethodCall('Magnifier.isSystemMagnifierSupported', arguments: null)]);
  }, skip: kIsWeb); // [intended] The web has no system magnifier.

  test('instance is the same system magnifier on iOS when the platform has one', () async {
    recordPlatformCalls();
    setTargetPlatform(TargetPlatform.iOS);

    final SystemMagnifier? first = await SystemMagnifier.instance;
    final SystemMagnifier? second = await SystemMagnifier.instance;

    expect(first, isNotNull);
    expect(second, same(first));
  }, skip: kIsWeb); // [intended] The web has no system magnifier.

  test('show sends the gesture position and caret rect', () async {
    final SystemMagnifier magnifier = await getMagnifier();
    final List<MethodCall> calls = recordPlatformCalls(showResult: true);

    await magnifier.show(
      gesturePosition: const Offset(10, 20),
      caretRect: const Rect.fromLTWH(8, 12, 2, 18),
    );

    expect(calls, <Matcher>[
      isMethodCall(
        'Magnifier.showSystemMagnifier',
        arguments: <String, Object>{
          'position': <String, double>{'x': 10, 'y': 20},
          'caretRect': <String, double>{'x': 8, 'y': 12, 'width': 2, 'height': 18},
        },
      ),
    ]);
  }, skip: kIsWeb); // [intended] The web has no system magnifier.

  test('show maps the platform result', () async {
    final SystemMagnifier magnifier = await getMagnifier();
    Future<bool> show() {
      return magnifier.show(
        gesturePosition: const Offset(10, 20),
        caretRect: const Rect.fromLTWH(8, 12, 2, 18),
      );
    }

    recordPlatformCalls(showResult: true);
    expect(await show(), isTrue);

    recordPlatformCalls(showResult: false);
    expect(await show(), isFalse);

    recordPlatformCalls();
    expect(await show(), isFalse);
  }, skip: kIsWeb); // [intended] The web has no system magnifier.

  test('hide sends the hide call', () async {
    final SystemMagnifier magnifier = await getMagnifier();
    final List<MethodCall> calls = recordPlatformCalls();

    await magnifier.hide();

    expect(calls, <Matcher>[isMethodCall('Magnifier.hideSystemMagnifier', arguments: null)]);
  }, skip: kIsWeb); // [intended] The web has no system magnifier.
}
