// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('chrome')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

@JS('Object.defineProperty')
external void _defineProperty(JSObject target, JSString prop, JSObject descriptor);

@JS('window.navigator')
external JSObject get _navigator;

void main() {
  late JSArray<JSAny?> storedItems;
  late String storedText;

  setUp(() {
    ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.production());
    TestWidgetsFlutterBinding.ensureInitialized();

    storedItems = <JSAny?>[].toJS;
    storedText = '';

    final fakeClipboard = JSObject();
    fakeClipboard['writeText'] = ((JSString text) {
      storedText = text.toDart;
      return Future<JSAny?>.value().toJS;
    }).toJS;
    fakeClipboard['readText'] = (() {
      return Future<JSString>.value(storedText.toJS).toJS;
    }).toJS;
    fakeClipboard['write'] = ((JSAny? items) {
      storedItems = items! as JSArray<JSAny?>;
      return Future<JSAny?>.value().toJS;
    }).toJS;
    fakeClipboard['read'] = (() {
      return Future<JSArray<JSAny?>>.value(storedItems).toJS;
    }).toJS;

    final descriptor = JSObject();
    descriptor['value'] = fakeClipboard;
    descriptor['configurable'] = true.toJS;
    _defineProperty(_navigator, 'clipboard'.toJS, descriptor);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      SystemChannels.platform.name,
      (ByteData? message) {
        final completer = Completer<ByteData?>();
        ui.PlatformDispatcher.instance.sendPlatformMessage(
          SystemChannels.platform.name,
          message,
          completer.complete,
        );
        return completer.future;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      SystemChannels.platform.name,
      null,
    );
  });

  test('Web clipboard plain text round trip', () async {
    await Clipboard.setData(const ClipboardData(text: 'hello web'));
    expect(await Clipboard.hasStrings(), isTrue);
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data, isNotNull);
    expect(data!.text, 'hello web');
  });

  test('Web clipboard rich binary data round trip', () async {
    final pngBytes = Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    await Clipboard.setData(ClipboardData(data: pngBytes, format: 'image/png'));

    expect(await Clipboard.hasData('image/png'), isTrue);
    expect(await Clipboard.hasData('image/gif'), isFalse);

    final ClipboardData? data = await Clipboard.getData('image/png');
    expect(data, isNotNull);
    expect(data!.data, equals(pngBytes));
    expect(data.format, 'image/png');
  });

  test('Web clipboard rich text/html round trip', () async {
    await Clipboard.setData(const ClipboardData(text: '<b>hello</b>', format: 'text/html'));

    expect(await Clipboard.hasData('text/html'), isTrue);
    expect(await Clipboard.hasData('image/png'), isFalse);

    final ClipboardData? data = await Clipboard.getData('text/html');
    expect(data, isNotNull);
    expect(data!.text, '<b>hello</b>');
    expect(data.format, 'text/html');
  });
}
