// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../widgets/clipboard_utils.dart';

void main() {
  final mockClipboard = MockClipboard();
  TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    mockClipboard.handleMethodCall,
  );

  test('Clipboard.getData returns text', () async {
    mockClipboard.clipboardData = <String, dynamic>{'text': 'Hello world'};

    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);

    expect(data, isNotNull);
    expect(data!.text, equals('Hello world'));
  });

  test('Clipboard.getData returns null', () async {
    mockClipboard.clipboardData = null;

    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);

    expect(data, isNull);
  });

  test('Clipboard.getData throws if text is missing', () async {
    mockClipboard.clipboardData = <String, dynamic>{};

    expect(() => Clipboard.getData(Clipboard.kTextPlain), throwsA(isA<TypeError>()));
  });

  test('Clipboard.getData throws if text is null', () async {
    mockClipboard.clipboardData = <String, dynamic>{'text': null};

    expect(() => Clipboard.getData(Clipboard.kTextPlain), throwsA(isA<TypeError>()));
  });

  test('Clipboard.setData sets text', () async {
    await Clipboard.setData(const ClipboardData(text: 'Hello world'));

    expect(mockClipboard.clipboardData, <String, dynamic>{'text': 'Hello world'});
  });

  test('Clipboard.getData returns rich image data', () async {
    final pngBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
    mockClipboard.clipboardData = <String, dynamic>{
      'data': pngBytes,
      'format': Clipboard.kImagePng,
    };

    final ClipboardData? data = await Clipboard.getData(Clipboard.kImagePng);

    expect(data, isNotNull);
    expect(data!.data, equals(pngBytes));
    expect(data.format, equals(Clipboard.kImagePng));
    expect(data.text, isNull);
  });

  test('Clipboard.getData decodes List<dynamic> byte array', () async {
    mockClipboard.clipboardData = <String, dynamic>{
      'data': <dynamic>[137, 80, 78, 71],
    };

    final ClipboardData? data = await Clipboard.getData(Clipboard.kImagePng);

    expect(data, isNotNull);
    expect(data!.data, equals(Uint8List.fromList(<int>[137, 80, 78, 71])));
    expect(data.format, equals(Clipboard.kImagePng));
  });

  test('Clipboard.getData decodes base64 String payload', () async {
    final pngBytes = Uint8List.fromList(<int>[137, 80, 78, 71]);
    mockClipboard.clipboardData = <String, dynamic>{'data': base64Encode(pngBytes)};

    final ClipboardData? data = await Clipboard.getData(Clipboard.kImagePng);

    expect(data, isNotNull);
    expect(data!.data, equals(pngBytes));
    expect(data.format, equals(Clipboard.kImagePng));
  });

  test('Clipboard.setData sets rich image data', () async {
    final pngBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
    await Clipboard.setData(ClipboardData(data: pngBytes, format: Clipboard.kImagePng));

    expect(mockClipboard.clipboardData, <String, dynamic>{
      'data': pngBytes,
      'format': Clipboard.kImagePng,
    });
  });

  test('Clipboard.hasData checks availability of rich format', () async {
    final pngBytes = Uint8List.fromList(<int>[137, 80, 78, 71]);
    mockClipboard.clipboardData = <String, dynamic>{
      'data': pngBytes,
      'format': Clipboard.kImagePng,
    };

    final bool hasImage = await Clipboard.hasData(Clipboard.kImagePng);
    final bool hasJpeg = await Clipboard.hasData(Clipboard.kImageJpeg);
    final bool hasStrings = await Clipboard.hasStrings();

    expect(hasImage, isTrue);
    expect(hasJpeg, isFalse);
    expect(hasStrings, isFalse);
  });

  test(
    'Clipboard.setData encodes UTF-8 data bytes for non-plain text formats when data is null',
    () async {
      const html = '<b>Hello HTML</b>';
      await Clipboard.setData(const ClipboardData(text: html, format: Clipboard.kTextHtml));

      expect(mockClipboard.clipboardData, <String, dynamic>{
        'data': utf8.encode(html),
        'format': Clipboard.kTextHtml,
      });
    },
  );

  test('Clipboard.setData preserves text key for kTextPlain format', () async {
    await Clipboard.setData(const ClipboardData(text: 'Plain hello', format: Clipboard.kTextPlain));

    expect(mockClipboard.clipboardData, <String, dynamic>{
      'text': 'Plain hello',
      'format': Clipboard.kTextPlain,
    });
  });

  test(
    'Clipboard.getData decodes UTF-8 bytes into text for text/* formats when text is omitted',
    () async {
      const html = '<p>Rich <em>content</em></p>';
      final Uint8List htmlBytes = utf8.encode(html);
      mockClipboard.clipboardData = <String, dynamic>{
        'data': htmlBytes,
        'format': Clipboard.kTextHtml,
      };

      final ClipboardData? data = await Clipboard.getData(Clipboard.kTextHtml);

      expect(data, isNotNull);
      expect(data!.text, equals(html));
      expect(data.data, equals(htmlBytes));
      expect(data.format, equals(Clipboard.kTextHtml));
    },
  );

  test('Clipboard.getData handles malformed UTF-8 bytes gracefully for text/* formats', () async {
    final malformedBytes = Uint8List.fromList(<int>[0x41, 0xFF, 0x42]);
    mockClipboard.clipboardData = <String, dynamic>{
      'data': malformedBytes,
      'format': Clipboard.kTextHtml,
    };

    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextHtml);

    expect(data, isNotNull);
    expect(data!.text, equals(utf8.decode(malformedBytes, allowMalformed: true)));
    expect(data.data, equals(malformedBytes));
    expect(data.format, equals(Clipboard.kTextHtml));
  });
}
