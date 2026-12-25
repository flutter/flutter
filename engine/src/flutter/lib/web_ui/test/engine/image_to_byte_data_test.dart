// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine/browser_detection.dart';
import 'package:ui/ui.dart';

import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  group('toByteData test', () {
    setUpUnitTests();

    Future<Image> createTestImageByColor(Color color) async {
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTRB(0, 0, 2, 2));
      canvas.drawColor(color, BlendMode.srcOver);
      final Picture testPicture = recorder.endRecording();
      final Image testImage = await testPicture.toImage(2, 2);
      return testImage;
    }

    test('Picture.toImage().toByteData()', () async {
      final Image testImage = await createTestImageByColor(const Color(0xFFCCDD00));

      final ByteData bytes = (await testImage.toByteData())!;
      expect(bytes.buffer.asUint32List(), <int>[0xFF00DDCC, 0xFF00DDCC, 0xFF00DDCC, 0xFF00DDCC]);

      final ByteData pngBytes = (await testImage.toByteData(format: ImageByteFormat.png))!;

      // PNG-encoding is browser-specific, but the header is standard. We only
      // test the header.
      final pngHeader = <int>[137, 80, 78, 71, 13, 10, 26, 10];
      expect(pngBytes.buffer.asUint8List().sublist(0, pngHeader.length), pngHeader);
    });

    test('Image.toByteData(format: ImageByteFormat.rawStraightRgba)', () async {
      final Image testImage = await createTestImageByColor(const Color(0xAAFFFF00));

      final ByteData bytes = (await testImage.toByteData(format: ImageByteFormat.rawStraightRgba))!;
      expect(bytes.buffer.asUint32List(), <int>[0xAA00FFFF, 0xAA00FFFF, 0xAA00FFFF, 0xAA00FFFF]);
    });

    test('Picture.toImage().toByteData() returns every pixel in order', () async {
      const width = 16;
      const height = 8;
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 16, 8));
      final expected = <int>[];
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final red = x * 16;
          final green = y * 32;
          final blue = y * width + x;
          canvas.drawRect(
            Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1),
            Paint()..color = Color.fromARGB(255, red, green, blue),
          );
          expected.addAll(<int>[red, green, blue, 255]);
        }
      }
      final Image testImage = await recorder.endRecording().toImage(width, height);

      final ByteData bytes = (await testImage.toByteData())!;
      expect(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), expected);
    });
    // Firefox does not support WebGL in headless mode.
  }, skip: isFirefox);
}
