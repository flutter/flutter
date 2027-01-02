// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import 'utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests(setUpTestViewDimensions: false);

  test('Codec gives correct repetition count for GIFs', () async {
    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
      Uri(path: '/test_images/required.gif'),
    );
    expect(codec.repetitionCount, 0);
    codec.dispose();
  });

  test('renderer.createAnimatedImage throws ImageCodecException on invalid bytes', () {
    expect(
      () => renderer.createAnimatedImage(Uint8List.fromList(<int>[1, 2, 3, 4, 5])),
      throwsA(isA<ImageCodecException>()),
    );
  });

  test('parseMimeType parses and cleans Content-Type headers', () {
    expect(parseMimeType('image/png'), 'image/png');
    expect(parseMimeType('image/jpeg'), 'image/jpeg');
    expect(parseMimeType('IMAGE/PNG'), 'image/png');
    expect(parseMimeType('image/jpeg; charset=utf-8'), 'image/jpeg');
    expect(parseMimeType('  image/gif  ; boundary=abc'), 'image/gif');
    expect(parseMimeType('image/webp;foo=bar;baz=qux'), 'image/webp');
    expect(parseMimeType(''), '');
    expect(parseMimeType(null), isNull);
  });

  test('ui.Image.toByteData(format: ui.ImageByteFormat.png) works without crashing', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
    final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();
    final ui.Codec codec = await renderer.instantiateImageCodec(pngBytes);
    final ui.FrameInfo frame = await codec.getNextFrame();
    final ui.Image image = frame.image;

    final ByteData? pngByteData = await image.toByteData(format: ui.ImageByteFormat.png);
    expect(pngByteData, isNotNull);
    expect(pngByteData!.lengthInBytes, isNonZero);

    final Uint8List resultBytes = pngByteData.buffer.asUint8List();
    expect(resultBytes.length, greaterThan(8));
    expect(resultBytes[0], 0x89);
    expect(resultBytes[1], 0x50);
    expect(resultBytes[2], 0x4E);
    expect(resultBytes[3], 0x47);

    image.dispose();
    codec.dispose();
  });

  test('instantiateImageCodecFromUrl works with generic application/octet-stream MIME type via data URL', () async {
    const dataUrl =
        'data:application/octet-stream;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(Uri.parse(dataUrl));
    expect(codec.frameCount, 1);

    final ui.FrameInfo frame = await codec.getNextFrame();
    expect(frame.image.width, 1);
    expect(frame.image.height, 1);

    frame.image.dispose();
    codec.dispose();
  });

  // Regression test for https://github.com/flutter/flutter/issues/197891
  test('instantiateImageCodecFromUrl decodes PNG served with mismatched image/jpeg Content-Type', () async {
    const dataUrl =
        'data:image/jpeg;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(Uri.parse(dataUrl));
    addTearDown(codec.dispose);
    expect(codec.frameCount, 1);

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 1);
    expect(frame.image.height, 1);
  });

  test('instantiateImageCodecFromUrl decodes JPEG served with mismatched image/png and image/jpg Content-Types', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/b78329453.jpeg');
    final Uint8List jpegBytes = (await response.payload.asByteBuffer()).asUint8List();
    final String encoded = base64Encode(jpegBytes);

    for (final mimeType in const <String>['image/png', 'image/jpg']) {
      final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
        Uri.parse('data:$mimeType;base64,$encoded'),
      );
      addTearDown(codec.dispose);
      expect(codec.frameCount, 1);

      final ui.FrameInfo frame = await codec.getNextFrame();
      addTearDown(frame.image.dispose);
      expect(frame.image.width, greaterThan(0));
      expect(frame.image.height, greaterThan(0));
    }
  });

  test('instantiateImageCodecFromUrl decodes animated GIF served with mismatched image/jpeg Content-Type', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/flightAnim.gif');
    final Uint8List gifBytes = (await response.payload.asByteBuffer()).asUint8List();
    final String encoded = base64Encode(gifBytes);

    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
      Uri.parse('data:image/jpeg;base64,$encoded'),
    );
    addTearDown(codec.dispose);
    expect(codec.frameCount, greaterThan(1));

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, greaterThan(0));
    expect(frame.image.height, greaterThan(0));
  }, skip: !browserSupportsImageDecoder);

  test('instantiateImageCodecFromUrl decodes APNG served as image/apng and image/jpeg', () async {
    final HttpFetchResponse response = await httpFetch(
      '/test_images/apng-test-suite--dispose-ops--none-basic.png',
    );
    final Uint8List apngBytes = (await response.payload.asByteBuffer()).asUint8List();
    final String encoded = base64Encode(apngBytes);

    for (final mimeType in const <String>['image/apng', 'image/jpeg']) {
      final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
        Uri.parse('data:$mimeType;base64,$encoded'),
      );
      addTearDown(codec.dispose);
      expect(codec.frameCount, 3);

      final ui.FrameInfo frame = await codec.getNextFrame();
      addTearDown(frame.image.dispose);
      expect(frame.image.width, greaterThan(0));
      expect(frame.image.height, greaterThan(0));
    }
  }, skip: !browserSupportsImageDecoder);

  test(
    'instantiateImageCodecFromUrl with chunkCallback decodes PNG served as image/jpeg',
    () async {
      final HttpFetchResponse realResponse = await httpFetch('/test_images/1x1.png');
      final Uint8List pngBytes = (await realResponse.payload.asByteBuffer()).asUint8List();

      mockHttpFetchResponseFactory = (String url) async {
        return _TestStreamingMockResponse(
          url: url,
          contentType: 'image/jpeg',
          contentLength: pngBytes.length,
          stream: _createChunkedStream(<Uint8List>[pngBytes]),
          byteBuffer: pngBytes.buffer,
        );
      };
      addTearDown(() {
        mockHttpFetchResponseFactory = null;
      });

      var lastLoaded = 0;
      var lastTotal = 0;
      final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
        Uri.parse('https://example.test/mismatched.png'),
        chunkCallback: (int loaded, int total) {
          lastLoaded = loaded;
          lastTotal = total;
        },
      );
      addTearDown(codec.dispose);

      final ui.FrameInfo frame = await codec.getNextFrame();
      addTearDown(frame.image.dispose);
      expect(frame.image.width, 1);
      expect(frame.image.height, 1);
      expect(lastLoaded, pngBytes.length);
      expect(lastTotal, pngBytes.length);
    },
  );

  test(
    'instantiateImageCodecFromUrl with chunkCallback cleans up cleanly on stream error',
    () async {
      mockHttpFetchResponseFactory = (String url) async {
        final source = JSObject();
        source['pull'] = ((JSObject controller) {
          controller.callMethod('error'.toJS, 'network failure'.toJS);
        }).toJS;
        return _TestStreamingMockResponse(
          url: url,
          contentType: 'image/png',
          contentLength: 100,
          stream: _TestReadableStream(source),
          byteBuffer: Uint8List(0).buffer,
        );
      };
      addTearDown(() => mockHttpFetchResponseFactory = null);

      await expectLater(
        renderer.instantiateImageCodecFromUrl(
          Uri.parse('https://example.test/failing.png'),
          chunkCallback: (int loaded, int total) {},
        ),
        throwsA(isA<ImageCodecException>()),
      );
      // Allow any unhandled async cancellation rejections to surface in the
      // test zone before the test completes.
      await Future<void>.delayed(Duration.zero);
    },
    skip: !browserSupportsImageDecoder,
  );

  test(
    'instantiateImageCodecFromUrl with chunkCallback cancels underlying stream on sniff error',
    () async {
      var underlyingCanceled = false;
      var pulled = false;
      mockHttpFetchResponseFactory = (String url) async {
        final source = JSObject();
        source['pull'] = ((JSObject controller) {
          if (!pulled) {
            pulled = true;
            controller.callMethod('enqueue'.toJS, JSObject());
          }
        }).toJS;
        source['cancel'] = (() {
          underlyingCanceled = true;
        }).toJS;
        return _TestStreamingMockResponse(
          url: url,
          contentType: 'image/png',
          contentLength: 100,
          stream: _TestReadableStream(source),
          byteBuffer: Uint8List(0).buffer,
        );
      };
      addTearDown(() => mockHttpFetchResponseFactory = null);

      await expectLater(
        renderer.instantiateImageCodecFromUrl(
          Uri.parse('https://example.test/non-bytes.png'),
          chunkCallback: (int loaded, int total) {},
        ),
        throwsA(isA<ImageCodecException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(underlyingCanceled, isTrue);
    },
    skip: !browserSupportsImageDecoder,
  );

  test('instantiateImageCodecFromUrl falls back to HTTP Content-Type when sniff returns null', () async {
    var detectorCalled = false;
    debugImageTypeDetector = (Uint8List bytes) {
      detectorCalled = true;
      expect(bytes.length, lessThanOrEqualTo(kImageHeaderSniffLength));
      return null;
    };
    addTearDown(() => debugImageTypeDetector = null);

    const dataUrl =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(Uri.parse(dataUrl));
    addTearDown(codec.dispose);
    expect(detectorCalled, isTrue);
    expect(codec.frameCount, 1);

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 1);
    expect(frame.image.height, 1);
  }, skip: !browserSupportsImageDecoder);

  test('instantiateImageCodecFromUrl cancels stream when ImageDecoder rejects MIME type', () async {
    var underlyingCanceled = false;
    var pulled = false;
    mockHttpFetchResponseFactory = (String url) async {
      final source = JSObject();
      source['pull'] = ((JSObject controller) {
        if (!pulled) {
          pulled = true;
          controller.callMethod('enqueue'.toJS, Uint8List(32).toJS);
        }
      }).toJS;
      source['cancel'] = (() {
        underlyingCanceled = true;
      }).toJS;
      return _TestStreamingMockResponse(
        url: url,
        contentType: 'image/x-icon',
        contentLength: 32,
        stream: _TestReadableStream(source),
        byteBuffer: Uint8List(32).buffer,
      );
    };
    addTearDown(() => mockHttpFetchResponseFactory = null);

    await expectLater(
      renderer.instantiateImageCodecFromUrl(Uri.parse('https://example.test/unsupported.ico')),
      throwsA(isA<ImageCodecException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(underlyingCanceled, isTrue);
  }, skip: !browserSupportsImageDecoder);

  group('sniffImageStream', () {
    test('detects image type across 1-byte chunks and preserves full stream', () async {
      final HttpFetchResponse response = await httpFetch('/test_images/dog.avif');
      final Uint8List avifBytes = (await response.payload.asByteBuffer()).asUint8List();

      // Split the header into 1-byte chunks followed by the remainder.
      final chunks = <Uint8List>[
        for (var i = 0; i < 24; i++) Uint8List.fromList(<int>[avifBytes[i]]),
        avifBytes.sublist(24),
      ];
      final DomReadableStream input = _createChunkedStream(chunks);

      final ({String? mimeType, DomReadableStream stream}) result = await sniffImageStream(input);
      expect(result.mimeType, 'image/avif');

      final Uint8List outputBytes = await _drainStream(result.stream);
      expect(outputBytes, avifBytes);
    });

    test('returns null for unrecognized header and preserves full stream', () async {
      final icoBytes = Uint8List.fromList(<int>[
        0x00,
        0x00,
        0x01,
        0x00,
        0x01,
        0x00,
        0x10,
        0x10,
        0x00,
        0x00,
        0x01,
        0x00,
        0x20,
        0x00,
        0x68,
        0x04,
        0x00,
        0x00,
        0x16,
        0x00,
        0x00,
        0x00,
      ]);
      final ({String? mimeType, DomReadableStream stream}) result = await sniffImageStream(
        _createChunkedStream(<Uint8List>[icoBytes]),
      );
      expect(result.mimeType, isNull);
      expect(await _drainStream(result.stream), icoBytes);
    });

    test('handles empty and short streams without padding', () async {
      final ({String? mimeType, DomReadableStream stream}) emptyResult = await sniffImageStream(
        _createChunkedStream(const <Uint8List>[]),
      );
      expect(emptyResult.mimeType, isNull);
      expect(await _drainStream(emptyResult.stream), isEmpty);

      final shortJpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF]);
      final ({String? mimeType, DomReadableStream stream}) shortResult = await sniffImageStream(
        _createChunkedStream(<Uint8List>[shortJpeg]),
      );
      expect(shortResult.mimeType, 'image/jpeg');
      expect(await _drainStream(shortResult.stream), shortJpeg);
    });

    test('propagates stream errors cleanly', () async {
      final source = JSObject();
      source['pull'] = ((JSObject controller) {
        controller.callMethod('error'.toJS, 'network failure'.toJS);
      }).toJS;
      final DomReadableStream failingStream = _TestReadableStream(source);

      await expectLater(sniffImageStream(failingStream), throwsA(anything));
    });

    test('cancels sniff branch so cancelling returned stream cancels underlying source', () async {
      var underlyingCanceled = false;
      final source = JSObject();
      source['pull'] = ((JSObject controller) {
        controller.callMethod('enqueue'.toJS, Uint8List(32).toJS);
      }).toJS;
      source['cancel'] = (() {
        underlyingCanceled = true;
      }).toJS;

      final ({String? mimeType, DomReadableStream stream}) result = await sniffImageStream(
        _TestReadableStream(source),
      );
      await result.stream.cancel();
      expect(underlyingCanceled, isTrue);
    });

    test('cancels both branches without deadlocking on non-stream error', () async {
      var underlyingCanceled = false;
      final source = JSObject();
      source['pull'] = ((JSObject controller) {
        controller.callMethod('enqueue'.toJS, JSObject());
      }).toJS;
      source['cancel'] = (() {
        underlyingCanceled = true;
      }).toJS;

      await expectLater(sniffImageStream(_TestReadableStream(source)), throwsA(anything));
      expect(underlyingCanceled, isTrue);
    });

    test('cancels both branches when detectImageType throws', () async {
      var underlyingCanceled = false;
      final source = JSObject();
      source['pull'] = ((JSObject controller) {
        controller.callMethod('enqueue'.toJS, Uint8List(32).toJS);
      }).toJS;
      source['cancel'] = (() {
        underlyingCanceled = true;
      }).toJS;

      debugImageTypeDetector = (Uint8List _) => throw StateError('detector failure');
      addTearDown(() => debugImageTypeDetector = null);

      await expectLater(sniffImageStream(_TestReadableStream(source)), throwsA(isA<StateError>()));
      expect(underlyingCanceled, isTrue);
    });
  });

  test('BrowserImageDecoder closes native decoder if disposed during initialization', () async {
    if (!browserSupportsImageDecoder) {
      return;
    }

    final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
    final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();

    final decoder = BrowserImageDecoder(
      contentType: 'image/png',
      dataSource: pngBytes.toJS,
      debugSource: 'test',
    );

    final Future<void> initFuture = decoder.initialize();
    decoder.dispose();
    await initFuture;

    expect(decoder.debugCachedWebDecoder, isNull);
  });

  // Regression test for https://github.com/flutter/flutter/issues/160600
  test('ImageDecoder-based codec decodes still AVIF images', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/dog.avif');
    final Uint8List avifBytes = (await response.payload.asByteBuffer()).asUint8List();

    final ui.Codec codec = await renderer.instantiateImageCodec(avifBytes);
    addTearDown(codec.dispose);
    expect(codec.frameCount, 1);

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 180);
    expect(frame.image.height, 180);
  }, skip: !browserSupportsImageDecoder);

  test('ImageDecoder-based codec reports multiple frames for animated AVIF images', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/alphabetAnim.avif');
    final Uint8List avifBytes = (await response.payload.asByteBuffer()).asUint8List();

    final ui.Codec codec = await renderer.instantiateImageCodec(avifBytes);
    addTearDown(codec.dispose);
    expect(codec.frameCount, greaterThan(1));

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 100);
    expect(frame.image.height, 100);
  }, skip: !browserSupportsImageDecoder);

  test('ImageDecoder-based codec decodes still AVIF images loaded from a URL', () async {
    // The test server serves .avif files as image/avif, so the response body
    // is streamed to ImageDecoder instead of being fully buffered.
    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
      Uri(path: '/test_images/dog.avif'),
    );
    addTearDown(codec.dispose);
    expect(codec.frameCount, 1);

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 180);
    expect(frame.image.height, 180);
  }, skip: !browserSupportsImageDecoder);

  test('ImageDecoder-based codec decodes animated AVIF images loaded from a URL', () async {
    final ui.Codec codec = await renderer.instantiateImageCodecFromUrl(
      Uri(path: '/test_images/alphabetAnim.avif'),
    );
    addTearDown(codec.dispose);
    expect(codec.frameCount, greaterThan(1));

    final ui.FrameInfo frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 100);
    expect(frame.image.height, 100);
  }, skip: !browserSupportsImageDecoder);

  test(
    '_BrowserEngineCodec.getNextFrame() throws StateError and cleans up if disposed during decode',
    () async {
      if (!browserSupportsImageDecoder) {
        return;
      }

      final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
      final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();

      final ui.Codec codec = await renderer.instantiateImageCodec(pngBytes);
      final Future<ui.FrameInfo> frameFuture = codec.getNextFrame();
      codec.dispose();

      expect(frameFuture, throwsA(isA<StateError>()));
    },
  );

  test(
    '_SkiaEngineCodec.getNextFrame() throws StateError and cleans up if disposed during decode',
    () async {
      if (isSkwasm) {
        // Skwasm does not compile animated image decoders in the Wasm fallback path
        // (it relies entirely on the browser's native ImageDecoder).
        return;
      }

      final HttpFetchResponse response = await httpFetch('/test_images/flightAnim.gif');
      final Uint8List gifBytes = (await response.payload.asByteBuffer()).asUint8List();

      final bool originalDecoderSupport = browserSupportsImageDecoder;
      browserSupportsImageDecoder = false;
      try {
        final ui.Codec codec = await renderer.instantiateImageCodec(gifBytes);
        final Future<ui.FrameInfo> frameFuture = codec.getNextFrame();
        codec.dispose();

        expect(frameFuture, throwsA(isA<StateError>()));
      } finally {
        browserSupportsImageDecoder = originalDecoderSupport;
      }
    },
  );

  test('handleProgressAndGetStream bypasses stream teeing when chunkCallback is null', () async {
    final mockBody = JSObject();

    final mockResponse = _TestHttpFetchResponse(stream: mockBody as DomReadableStream);

    final DomReadableStream result = await handleProgressAndGetStream(mockResponse, null);
    expect(result, mockBody);
  });

  test(
    'handleProgressAndGetStream bypasses stream teeing when Content-Length is missing',
    () async {
      final mockBody = JSObject();

      final mockResponse = _TestHttpFetchResponse(stream: mockBody as DomReadableStream);

      final DomReadableStream result = await handleProgressAndGetStream(
        mockResponse,
        (int loaded, int total) {},
      );
      expect(result, mockBody);
    },
  );

  test(
    'handleProgressAndGetStream tees the stream when chunkCallback and Content-Length are present',
    () async {
      final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
      final DomReadableStream originalBody = response.payload.stream;

      var callbackCalled = false;
      final DomReadableStream result = await handleProgressAndGetStream(response, (
        int loaded,
        int total,
      ) {
        callbackCalled = true;
      });

      expect(result, isNot(originalBody));

      // Read the result stream to trigger the progress callback on the teed stream
      final DomStreamReader reader = result.getReader();
      while (true) {
        final DomStreamChunk chunk = await reader.read();
        if (chunk.done) {
          break;
        }
      }

      expect(callbackCalled, isTrue);
    },
  );

  test('ImageDecoder.dispose is robust against throwing callbacks', () async {
    if (!browserSupportsImageDecoder) {
      return;
    }

    final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
    final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();

    final decoder = BrowserImageDecoder(
      contentType: 'image/png',
      dataSource: pngBytes.toJS,
      debugSource: 'test',
    );

    await decoder.initialize();
    expect(decoder.debugCachedWebDecoder, isNotNull);

    var secondCallbackCalled = false;
    decoder.addDisposeCallback(() {
      throw Exception('Callback failure');
    });
    decoder.addDisposeCallback(() {
      secondCallbackCalled = true;
    });

    decoder.dispose();

    expect(secondCallbackCalled, isTrue);
    expect(decoder.debugCachedWebDecoder, isNull);
  });

  test('BrowserImageDecoder calls dispose callbacks on initialization failure', () async {
    if (!browserSupportsImageDecoder) {
      return;
    }

    final decoder = BrowserImageDecoder(
      contentType: 'image/png',
      // Providing invalid/empty data will cause initialization/decoding to fail
      dataSource: Uint8List(0).toJS,
      debugSource: 'test',
    );

    var disposeCalled = false;
    decoder.addDisposeCallback(() {
      disposeCalled = true;
    });

    try {
      await decoder.initialize();
      fail('initialize should have thrown an exception');
    } catch (e) {
      decoder.dispose();
      expect(e, isA<ImageCodecException>());
    }

    expect(disposeCalled, isTrue);
  });

  test('BrowserImageDecoder.decodeFirstFrameSize keeps the first frame for getNextFrame', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
    final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();
    final decoder = BrowserImageDecoder(
      contentType: 'image/png',
      dataSource: pngBytes.toJS,
      debugSource: 'test',
    );
    addTearDown(decoder.dispose);
    await decoder.initialize();

    final BitmapSize size = await decoder.decodeFirstFrameSize();
    expect(size.width, 1);
    expect(size.height, 1);
    final VideoFrame keptFrame = decoder.debugPendingFrame!;

    final VideoFrame frame = await decoder.getNextFrame();
    addTearDown(() => frame.close());
    expect(frame, same(keptFrame));
    expect(decoder.debugPendingFrame, isNull);
    expect(frame.displayWidth, 1);
    expect(frame.displayHeight, 1);
  }, skip: !browserSupportsImageDecoder);

  test('BrowserImageDecoder.dispose closes the frame kept by decodeFirstFrameSize', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/1x1.png');
    final Uint8List pngBytes = (await response.payload.asByteBuffer()).asUint8List();
    final decoder = BrowserImageDecoder(
      contentType: 'image/png',
      dataSource: pngBytes.toJS,
      debugSource: 'test',
    );
    await decoder.initialize();
    await decoder.decodeFirstFrameSize();
    final VideoFrame pendingFrame = decoder.debugPendingFrame!;

    decoder.dispose();

    expect(decoder.debugPendingFrame, isNull);
    // A closed VideoFrame has no format.
    expect(pendingFrame.format, isNull);
  }, skip: !browserSupportsImageDecoder);

  test('instantiateImageCodecWithSize returns the frames of an animated image in order', () async {
    final HttpFetchResponse response = await httpFetch('/test_images/randPixelsAnim.gif');
    final Uint8List gifBytes = (await response.payload.asByteBuffer()).asUint8List();

    Future<List<Duration>> readFrameDurations(ui.Codec codec, {required int width}) async {
      final durations = <Duration>[];
      for (var i = 0; i < codec.frameCount; i++) {
        final ui.FrameInfo frame = await codec.getNextFrame();
        expect(frame.image.width, width);
        durations.add(frame.duration);
        frame.image.dispose();
      }
      return durations;
    }

    final ui.Codec unsizedCodec = await renderer.instantiateImageCodec(gifBytes);
    addTearDown(unsizedCodec.dispose);
    final ui.Codec sizedCodec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(gifBytes),
      getTargetSize: (int width, int height) => ui.TargetImageSize(width: width * 2),
    );
    addTearDown(sizedCodec.dispose);

    expect(sizedCodec.frameCount, greaterThan(1));
    expect(sizedCodec.frameCount, unsizedCodec.frameCount);
    expect(
      await readFrameDurations(sizedCodec, width: 32),
      await readFrameDurations(unsizedCodec, width: 16),
    );
  }, skip: !browserSupportsImageDecoder);

  // Exercises the decode routing used when the browser has no `ImageDecoder`.
  // This is the path Safari and Firefox take, and the only place
  // `Renderer.supportsAnimatedImages` is consulted.
  //
  // `supportsAnimatedImages` is a property of the build under test rather than
  // something a test can set: it is true for CanvasKit and false for the skwasm
  // variants whose animated codecs are stubbed out. Each test below therefore
  // asserts the behavior appropriate to the build it is running in, and CI
  // covers both sides (`chrome-dart2js-canvaskit-ui` for true,
  // `chrome-coi-dart2wasm-skwasm-ui` and `chrome-dart2wasm-wimp-ui` for false).
  //
  // These tests assert on `frameCount` rather than on the decoded pixels or
  // dimensions. `frameCount` is what distinguishes the two routes (1 for the
  // still-image path, >1 for a backend animated codec) and, unlike the decoded
  // image, it is reliable today.
  // TODO(gaaclarke): Assert the decoded dimensions as well once images decoded
  // through `createImageBitmap` stop reporting a size of 0x0 under skwasm.
  group('decode routing when ImageDecoder is unavailable', () {
    setUp(() {
      browserSupportsImageDecoder = false;
    });

    tearDown(() {
      debugResetBrowserSupportsImageDecoder();
      debugDisableCreateImageBitmapSupport = false;
    });

    Future<Uint8List> fetchBytes(String path) async {
      final HttpFetchResponse response = await httpFetch(path);
      return (await response.payload.asByteBuffer()).asUint8List();
    }

    test('static image decodes via createImageBitmap', () async {
      if (!browserSupportsCreateImageBitmap) {
        return;
      }
      final Uint8List pngBytes = await fetchBytes('/test_images/1x1.png');

      final ui.Codec codec = await renderer.instantiateImageCodec(pngBytes);
      final ui.FrameInfo frame = await codec.getNextFrame();

      expect(codec.frameCount, 1);

      frame.image.dispose();
      codec.dispose();
    });

    test('animated image uses the backend codec only when it has one', () async {
      if (!browserSupportsCreateImageBitmap) {
        return;
      }
      final Uint8List gifBytes = await fetchBytes('/test_images/flightAnim.gif');

      final ui.Codec codec = await renderer.instantiateImageCodec(gifBytes);
      final ui.FrameInfo frame = await codec.getNextFrame();

      if (renderer.supportsAnimatedImages) {
        expect(codec.frameCount, greaterThan(1));
      } else {
        // Degrades to a still of the first frame via createImageBitmap rather
        // than failing.
        expect(codec.frameCount, 1);
      }

      frame.image.dispose();
      codec.dispose();
    });

    test('animated image throws when nothing can decode it', () async {
      // Regression test for the routing this change touches: with no
      // `ImageDecoder` and no `createImageBitmap`, the backend codec is the
      // only thing left. A backend that has one must still be reached, and a
      // backend that does not must fail explicitly rather than silently.
      debugDisableCreateImageBitmapSupport = true;
      final Uint8List gifBytes = await fetchBytes('/test_images/flightAnim.gif');

      if (renderer.supportsAnimatedImages) {
        final ui.Codec codec = await renderer.instantiateImageCodec(gifBytes);
        expect(codec.frameCount, greaterThan(1));
        codec.dispose();
        return;
      }

      await expectLater(
        renderer.instantiateImageCodec(gifBytes),
        throwsA(isA<ImageCodecException>()),
      );
    });

    test('static image throws when nothing can decode it', () async {
      // A backend without builtin codecs can't decode static images either, so
      // it must not be used as a fallback for them.
      //
      // The case where the backend *does* have a codec is skipped on purpose.
      // CanvasKit Chromium reports `supportsAnimatedImages == true` but is
      // built without the PNG, JPEG and WebP decoders, so it fails that case
      // while still handling GIF. Covering it needs a real capability probe on
      // the CanvasKit renderer.
      if (renderer.supportsAnimatedImages) {
        return;
      }
      debugDisableCreateImageBitmapSupport = true;
      final Uint8List pngBytes = await fetchBytes('/test_images/1x1.png');

      await expectLater(
        renderer.instantiateImageCodec(pngBytes),
        throwsA(isA<ImageCodecException>()),
      );
    });
  });
}

class _TestHttpFetchResponse implements HttpFetchResponse {
  _TestHttpFetchResponse({required this.stream});

  final DomReadableStream stream;

  @override
  final int? contentLength = null;

  @override
  bool get hasPayload => true;

  @override
  HttpFetchPayload get payload => _TestHttpFetchPayload(stream);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestHttpFetchPayload implements HttpFetchPayload {
  _TestHttpFetchPayload(this.stream, {ByteBuffer? byteBuffer}) : _byteBuffer = byteBuffer;

  @override
  final DomReadableStream stream;

  final ByteBuffer? _byteBuffer;

  @override
  Future<ByteBuffer> asByteBuffer() async => _byteBuffer!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestStreamingMockResponse extends MockHttpFetchResponse {
  _TestStreamingMockResponse({
    required super.url,
    required this.contentType,
    required super.contentLength,
    required DomReadableStream stream,
    required ByteBuffer byteBuffer,
  }) : super(status: 200, payload: _TestHttpFetchPayload(stream, byteBuffer: byteBuffer));

  final String contentType;

  @override
  String? header(String name) {
    if (name.toLowerCase() == 'content-type') {
      return contentType;
    }
    return super.header(name);
  }
}

@JS('ReadableStream')
extension type _TestReadableStream._(JSObject _) implements DomReadableStream {
  external factory _TestReadableStream(JSObject underlyingSource);
}

DomReadableStream _createChunkedStream(List<Uint8List> chunks) {
  var index = 0;
  final source = JSObject();
  source['pull'] = ((JSObject controller) {
    if (index < chunks.length) {
      controller.callMethod('enqueue'.toJS, chunks[index++].toJS);
    } else {
      controller.callMethod('close'.toJS);
    }
  }).toJS;
  return _TestReadableStream(source);
}

Future<Uint8List> _drainStream(DomReadableStream stream) async {
  final DomStreamReader reader = stream.getReader();
  final builder = BytesBuilder(copy: false);
  while (true) {
    final DomStreamChunk chunk = await reader.read();
    if (chunk.done) {
      break;
    }
    final JSAny? value = chunk.value;
    if (value != null) {
      builder.add((value as JSUint8Array).toDart);
    }
  }
  return builder.takeBytes();
}
