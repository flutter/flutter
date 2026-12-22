// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../rendering/rendering_tester.dart';
import 'mocks_for_image_cache.dart';

void main() {
  TestRenderingFlutterBinding.ensureInitialized();

  tearDown(() {
    imageCache
      ..clear()
      ..clearLiveImages()
      ..maximumSize = 1000
      ..maximumSizeBytes = 10485760;
  });

  test('maintains cache size', () async {
    imageCache.maximumSize = 3;

    final a = await extractOneFrame(
      TestImageProvider(1, 1, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(a.value, equals(1));
    final b = await extractOneFrame(
      TestImageProvider(1, 2, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(b.value, equals(1));
    final c = await extractOneFrame(
      TestImageProvider(1, 3, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(c.value, equals(1));
    final d = await extractOneFrame(
      TestImageProvider(1, 4, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(d.value, equals(1));
    final e = await extractOneFrame(
      TestImageProvider(1, 5, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(e.value, equals(1));
    final f = await extractOneFrame(
      TestImageProvider(1, 6, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(f.value, equals(1));

    expect(f, equals(a));

    // cache still only has one entry in it: 1(1)

    final g = await extractOneFrame(
      TestImageProvider(2, 7, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(g.value, equals(7));

    // cache has two entries in it: 1(1), 2(7)

    final h = await extractOneFrame(
      TestImageProvider(1, 8, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(h.value, equals(1));

    // cache still has two entries in it: 2(7), 1(1)

    final i = await extractOneFrame(
      TestImageProvider(3, 9, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(i.value, equals(9));

    // cache has three entries in it: 2(7), 1(1), 3(9)

    final j = await extractOneFrame(
      TestImageProvider(1, 10, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(j.value, equals(1));

    // cache still has three entries in it: 2(7), 3(9), 1(1)

    final k = await extractOneFrame(
      TestImageProvider(4, 11, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(k.value, equals(11));

    // cache has three entries: 3(9), 1(1), 4(11)

    final l = await extractOneFrame(
      TestImageProvider(1, 12, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(l.value, equals(1));

    // cache has three entries: 3(9), 4(11), 1(1)

    final m = await extractOneFrame(
      TestImageProvider(2, 13, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(m.value, equals(13));

    // cache has three entries: 4(11), 1(1), 2(13)

    final n = await extractOneFrame(
      TestImageProvider(3, 14, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(n.value, equals(14));

    // cache has three entries: 1(1), 2(13), 3(14)

    final o = await extractOneFrame(
      TestImageProvider(4, 15, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(o.value, equals(15));

    // cache has three entries: 2(13), 3(14), 4(15)

    final p = await extractOneFrame(
      TestImageProvider(1, 16, image: await createTestImage()).resolve(ImageConfiguration.empty),
    ) as TestImageInfo;
    expect(p.value, equals(16));

    // cache has three entries: 3(14), 4(15), 1(16)
  });

  test('clear removes all images and resets cache size', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    expect(imageCache.currentSize, 0);
    expect(imageCache.currentSizeBytes, 0);

    await extractOneFrame(
      TestImageProvider(1, 1, image: testImage).resolve(ImageConfiguration.empty),
    );
    await extractOneFrame(
      TestImageProvider(2, 2, image: testImage).resolve(ImageConfiguration.empty),
    );

    expect(imageCache.currentSize, 2);
    expect(imageCache.currentSizeBytes, 256 * 2);

    imageCache.clear();

    expect(imageCache.currentSize, 0);
    expect(imageCache.currentSizeBytes, 0);
  });

  test('evicts individual images', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);
    await extractOneFrame(
      TestImageProvider(1, 1, image: testImage).resolve(ImageConfiguration.empty),
    );
    await extractOneFrame(
      TestImageProvider(2, 2, image: testImage).resolve(ImageConfiguration.empty),
    );

    expect(imageCache.currentSize, 2);
    expect(imageCache.currentSizeBytes, 256 * 2);
    expect(imageCache.evict(1), true);
    expect(imageCache.currentSize, 1);
    expect(imageCache.currentSizeBytes, 256);
  });

  test('Do not cache large images', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    imageCache.maximumSizeBytes = 1;
    await extractOneFrame(
      TestImageProvider(1, 1, image: testImage).resolve(ImageConfiguration.empty),
    );
    expect(imageCache.currentSize, 0);
    expect(imageCache.currentSizeBytes, 0);
    expect(imageCache.maximumSizeBytes, 1);
  });

  test('Returns null if an error is caught resolving an image', () {
    Future<ui.Codec> basicDecoder(
      ui.ImmutableBuffer bytes, {
      int? cacheWidth,
      int? cacheHeight,
      bool? allowUpscaling,
    }) {
      return PaintingBinding.instance.instantiateImageCodecFromBuffer(
        bytes,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        allowUpscaling: allowUpscaling ?? false,
      );
    }

    final errorImage = ErrorImageProvider();
    expect(
      () =>
          imageCache.putIfAbsent(errorImage, () => errorImage.loadBuffer(errorImage, basicDecoder)),
      throwsA(isA<Error>()),
    );
    var caughtError = false;
    final ImageStreamCompleter? result = imageCache.putIfAbsent(
      errorImage,
      () => errorImage.loadBuffer(errorImage, basicDecoder),
      onError: (dynamic error, StackTrace? stackTrace) {
        caughtError = true;
      },
    );
    expect(result, null);
    expect(caughtError, true);
  });

  test('already pending image is returned when it is put into the cache again', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();
    final completer2 = TestImageStreamCompleter();

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;
    final resultingCompleter2 =
        imageCache.putIfAbsent(testImage, () {
              return completer2;
            })!
            as TestImageStreamCompleter;

    expect(resultingCompleter1, completer1);
    expect(resultingCompleter2, completer1);
  });

  test('pending image is removed when cache is cleared', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();
    final completer2 = TestImageStreamCompleter();

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;

    // Make the image seem live.
    final listener = ImageStreamListener((_, _) {});
    completer1.addListener(listener);

    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    imageCache.clear();
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    imageCache.clearLiveImages();
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, false);

    final resultingCompleter2 =
        imageCache.putIfAbsent(testImage, () {
              return completer2;
            })!
            as TestImageStreamCompleter;

    expect(resultingCompleter1, completer1);
    expect(resultingCompleter2, completer2);
  });

  test('pending image is removed when image is evicted', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();
    final completer2 = TestImageStreamCompleter();

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;

    imageCache.evict(testImage);

    final resultingCompleter2 =
        imageCache.putIfAbsent(testImage, () {
              return completer2;
            })!
            as TestImageStreamCompleter;

    expect(resultingCompleter1, completer1);
    expect(resultingCompleter2, completer2);
  });

  test("failed image can successfully be removed from the cache's pending images", () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    FailingTestImageProvider(1, 1, image: testImage)
        .resolve(ImageConfiguration.empty)
        .addListener(
          ImageStreamListener(
            (ImageInfo image, bool synchronousCall) {
              fail('Image should not complete successfully');
            },
            onError: (dynamic exception, StackTrace? stackTrace) {
              final bool evictionResult = imageCache.evict(1);
              expect(evictionResult, isTrue);
            },
          ),
        );
    // yield an event turn so that async work can complete.
    await null;
  });

  test('containsKey - pending', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;

    expect(resultingCompleter1, completer1);
    expect(imageCache.containsKey(testImage), true);
  });

  test('containsKey - completed', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;

    // Mark as complete
    completer1.testSetImage(testImage);

    expect(resultingCompleter1, completer1);
    expect(imageCache.containsKey(testImage), true);
  });

  test('putIfAbsent updates LRU properties of a live image', () async {
    imageCache.maximumSize = 1;
    final ui.Image testImage = await createTestImage(width: 8, height: 8);
    final ui.Image testImage2 = await createTestImage(width: 10, height: 10);

    final completer1 = TestImageStreamCompleter()..testSetImage(testImage);
    final completer2 = TestImageStreamCompleter()..testSetImage(testImage2);

    completer1.addListener(ImageStreamListener((ImageInfo info, bool syncCall) {}));

    final resultingCompleter1 =
        imageCache.putIfAbsent(testImage, () {
              return completer1;
            })!
            as TestImageStreamCompleter;

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).keepAlive, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage2).untracked, true);
    final resultingCompleter2 =
        imageCache.putIfAbsent(testImage2, () {
              return completer2;
            })!
            as TestImageStreamCompleter;

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).keepAlive, false); // evicted
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage2).pending, false);
    expect(imageCache.statusForKey(testImage2).keepAlive, true); // took the LRU spot.
    expect(imageCache.statusForKey(testImage2).live, false); // no listeners

    expect(resultingCompleter1, completer1);
    expect(resultingCompleter2, completer2);
  });

  test('Live image cache avoids leaks of unlistened streams', () async {
    imageCache.maximumSize = 3;

    TestImageProvider(1, 1, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(2, 2, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(3, 3, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(4, 4, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(5, 5, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(6, 6, image: await createTestImage()).resolve(ImageConfiguration.empty);

    // wait an event loop to let image resolution process.
    await null;

    expect(imageCache.currentSize, 3);
    expect(imageCache.liveImageCount, 0);
  });

  test('Disabled image cache does not leak live images', () async {
    imageCache.maximumSize = 0;

    TestImageProvider(1, 1, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(2, 2, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(3, 3, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(4, 4, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(5, 5, image: await createTestImage()).resolve(ImageConfiguration.empty);
    TestImageProvider(6, 6, image: await createTestImage()).resolve(ImageConfiguration.empty);

    // wait an event loop to let image resolution process.
    await null;

    expect(imageCache.currentSize, 0);
    expect(imageCache.liveImageCount, 0);
  });

  test('Clearing image cache does not leak live images', () async {
    imageCache.maximumSize = 1;

    final ui.Image testImage1 = await createTestImage(width: 8, height: 8);
    final ui.Image testImage2 = await createTestImage(width: 10, height: 10);

    final completer1 = TestImageStreamCompleter();
    final completer2 = TestImageStreamCompleter()..testSetImage(testImage2);

    imageCache.putIfAbsent(testImage1, () => completer1);
    expect(imageCache.statusForKey(testImage1).pending, true);
    expect(imageCache.statusForKey(testImage1).live, true);

    imageCache.clear();
    expect(imageCache.statusForKey(testImage1).pending, false);
    expect(imageCache.statusForKey(testImage1).live, false);

    completer1.testSetImage(testImage1);
    expect(imageCache.statusForKey(testImage1).keepAlive, false);
    expect(imageCache.statusForKey(testImage1).live, false);

    imageCache.putIfAbsent(testImage2, () => completer2);
    expect(imageCache.statusForKey(testImage1).tracked, false); // evicted
    expect(imageCache.statusForKey(testImage2).tracked, true);
  });

  test('Evicting a pending image clears the live image by default', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);

    imageCache.evict(testImage);
    expect(imageCache.statusForKey(testImage).untracked, true);
  });

  test('Evicting a pending image does clear the live image when includeLive is false and only cache listening', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);

    imageCache.evict(testImage, includeLive: false);
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, false);
    expect(imageCache.statusForKey(testImage).keepAlive, false);
  });

  test('Evicting a pending image does clear the live image when includeLive is false and some other listener', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);

    completer1.addListener(ImageStreamListener((_, _) {}));
    imageCache.evict(testImage, includeLive: false);
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);
  });

  test('Evicting a completed image does clear the live image by default', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter()
      ..testSetImage(testImage)
      ..addListener(ImageStreamListener((ImageInfo info, bool syncCall) {}));

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);

    imageCache.evict(testImage);
    expect(imageCache.statusForKey(testImage).untracked, true);
  });

  test(
    'Evicting a completed image does not clear the live image when includeLive is set to false',
    () async {
      final ui.Image testImage = await createTestImage(width: 8, height: 8);

      final completer1 = TestImageStreamCompleter()
        ..testSetImage(testImage)
        ..addListener(ImageStreamListener((ImageInfo info, bool syncCall) {}));

      imageCache.putIfAbsent(testImage, () => completer1);
      expect(imageCache.statusForKey(testImage).pending, false);
      expect(imageCache.statusForKey(testImage).live, true);
      expect(imageCache.statusForKey(testImage).keepAlive, true);

      imageCache.evict(testImage, includeLive: false);
      expect(imageCache.statusForKey(testImage).pending, false);
      expect(imageCache.statusForKey(testImage).live, true);
      expect(imageCache.statusForKey(testImage).keepAlive, false);
    },
  );

  test('Clearing liveImages removes callbacks', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final listener = ImageStreamListener((ImageInfo info, bool syncCall) {});

    final completer1 = TestImageStreamCompleter()
      ..testSetImage(testImage)
      ..addListener(listener);

    final completer2 = TestImageStreamCompleter()
      ..testSetImage(testImage)
      ..addListener(listener);

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);

    imageCache.clear();
    imageCache.clearLiveImages();
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, false);
    expect(imageCache.statusForKey(testImage).keepAlive, false);

    imageCache.putIfAbsent(testImage, () => completer2);
    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);

    completer1.removeListener(listener);

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);
  });

  test('Live image gets size updated', () async {
    // Add an image to the cache in pending state
    // Complete it once it is in there as live
    // Evict it but leave the live one.
    // Add it again.
    // If the live image did not track the size properly, the last line of
    // this test will fail.

    final ui.Image testImage = await createTestImage(width: 8, height: 8);
    const int testImageSize = 8 * 8 * 4;

    final listener = ImageStreamListener((ImageInfo info, bool syncCall) {});

    final completer1 = TestImageStreamCompleter()..addListener(listener);

    imageCache.putIfAbsent(testImage, () => completer1);
    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);
    expect(imageCache.currentSizeBytes, 0);

    completer1.testSetImage(testImage);

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);
    expect(imageCache.currentSizeBytes, testImageSize);

    imageCache.evict(testImage, includeLive: false);

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);
    expect(imageCache.currentSizeBytes, 0);

    imageCache.putIfAbsent(testImage, () => completer1);

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, true);
    expect(imageCache.currentSizeBytes, testImageSize);
  });

  test('Image is obtained and disposed of properly for cache', () async {
    const key = 1;
    final ui.Image testImage = await createTestImage(width: 8, height: 8, cache: false);
    expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);

    late ImageInfo imageInfo;
    final listener = ImageStreamListener((ImageInfo info, bool syncCall) {
      imageInfo = info;
    });

    final completer = TestImageStreamCompleter();

    completer.addListener(listener);
    imageCache.putIfAbsent(key, () => completer);

    expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);

    // This should cause keepAlive to be set to true.
    completer.testSetImage(testImage);
    expect(imageInfo, isNotNull);
    // +1 ImageStreamCompleter
    expect(testImage.debugGetOpenHandleStackTraces()!.length, 2);

    completer.removeListener(listener);

    // Force us to the end of the frame.
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;

    expect(testImage.debugGetOpenHandleStackTraces()!.length, 2);

    expect(imageCache.evict(key), true);

    // Force us to the end of the frame.
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;

    // -1 _CachedImage
    // -1 ImageStreamCompleter
    expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);

    imageInfo.dispose();
    expect(testImage.debugGetOpenHandleStackTraces()!.length, 0);
  });

  test(
    'Image is obtained and disposed of properly for cache when listener is still active',
    () async {
      const key = 1;
      final ui.Image testImage = await createTestImage(width: 8, height: 8, cache: false);
      expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);

      late ImageInfo imageInfo;
      final listener = ImageStreamListener((ImageInfo info, bool syncCall) {
        imageInfo = info;
      });

      final completer = TestImageStreamCompleter();

      completer.addListener(listener);
      imageCache.putIfAbsent(key, () => completer);

      expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);

      // This should cause keepAlive to be set to true.
      completer.testSetImage(testImage);
      expect(imageInfo, isNotNull);
      // Just our imageInfo and the completer.
      expect(testImage.debugGetOpenHandleStackTraces()!.length, 2);

      expect(imageCache.evict(key), true);

      // Force us to the end of the frame.
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;

      // Live image still around since there's still a listener, and the listener
      // should be holding a handle.
      expect(testImage.debugGetOpenHandleStackTraces()!.length, 2);
      completer.removeListener(listener);

      expect(testImage.debugGetOpenHandleStackTraces()!.length, 1);
      imageInfo.dispose();
      expect(testImage.debugGetOpenHandleStackTraces()!.length, 0);
    },
  );

  test(
    'handleMemoryPressure disposes cached image handle without waiting for a frame when idle',
    () async {
      final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
      final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

      imageCache.putIfAbsent('idle_clear', () => completer);
      // Flush the initial _LiveImage disposal microtask queued by putIfAbsent so
      // only the _CachedImage handle remains under test.
      await Future<void>.microtask(() {});
      expect(imageCache.currentSize, 1);
      expect(cachedImage.debugDisposed, isFalse);

      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.idle);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      expect(SchedulerBinding.instance.framesEnabled, isTrue);

      var postFrameCallbackRan = false;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        postFrameCallbackRan = true;
      });
      addTearDown(() async {
        SchedulerBinding.instance.scheduleFrame();
        await SchedulerBinding.instance.endOfFrame;
      });

      PaintingBinding.instance.handleMemoryPressure();
      expect(imageCache.currentSize, 0);
      // Disposal is deferred to a microtask so synchronous callers can still attach listeners.
      expect(cachedImage.debugDisposed, isFalse);

      await Future<void>.microtask(() {});

      expect(cachedImage.debugDisposed, isTrue);
      expect(postFrameCallbackRan, isFalse);
    },
  );

  test('handleMemoryPressure disposes cached image handle when frames are disabled even if a frame was scheduled', () async {
    final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
    final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

    imageCache.putIfAbsent('paused_clear', () => completer);
    await Future<void>.microtask(() {});
    expect(imageCache.currentSize, 1);
    expect(cachedImage.debugDisposed, isFalse);

    addTearDown(() async {
      SchedulerBinding.instance.resetInternalState();
      if (SchedulerBinding.instance.hasScheduledFrame) {
        await SchedulerBinding.instance.endOfFrame;
      }
    });

    SchedulerBinding.instance.scheduleFrame();
    // ignore: invalid_use_of_protected_member
    SchedulerBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.idle);
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
    expect(SchedulerBinding.instance.framesEnabled, isFalse);

    var postFrameCallbackRan = false;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      postFrameCallbackRan = true;
    });

    PaintingBinding.instance.handleMemoryPressure();
    expect(imageCache.currentSize, 0);
    expect(cachedImage.debugDisposed, isFalse);

    await Future<void>.microtask(() {});

    expect(cachedImage.debugDisposed, isTrue);
    expect(postFrameCallbackRan, isFalse);
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
  });

  test(
    'clear defers disposal until end of frame when a frame is scheduled and frames are enabled',
    () async {
      final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
      final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

      imageCache.putIfAbsent('scheduled_frame_clear', () => completer);
      await Future<void>.microtask(() {});
      expect(imageCache.currentSize, 1);
      expect(cachedImage.debugDisposed, isFalse);

      addTearDown(() async {
        if (SchedulerBinding.instance.hasScheduledFrame) {
          await SchedulerBinding.instance.endOfFrame;
        }
      });

      SchedulerBinding.instance.scheduleFrame();
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.idle);
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
      expect(SchedulerBinding.instance.framesEnabled, isTrue);

      imageCache.clear();
      expect(imageCache.currentSize, 0);
      await Future<void>.microtask(() {});
      // Only the _CachedImage handle remains and must wait for the scheduled frame.
      expect(cachedImage.debugDisposed, isFalse);

      await SchedulerBinding.instance.endOfFrame;
      expect(cachedImage.debugDisposed, isTrue);
    },
  );

  test(
    'clear defers disposal until end of frame when called mid-frame with no next frame scheduled',
    () async {
      final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
      final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

      imageCache.putIfAbsent('mid_frame_clear', () => completer);
      await Future<void>.microtask(() {});
      expect(imageCache.currentSize, 1);
      expect(cachedImage.debugDisposed, isFalse);

      var transientCallbackRan = false;
      SchedulerBinding.instance.scheduleFrameCallback((_) {
        transientCallbackRan = true;
        expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.transientCallbacks);
        expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
        imageCache.clear();
      }, scheduleNewFrame: false);

      addTearDown(() {
        if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
          SchedulerBinding.instance.handleDrawFrame();
        }
      });

      SchedulerBinding.instance.handleBeginFrame(null);
      expect(transientCallbackRan, isTrue);
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.midFrameMicrotasks);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      await Future<void>.microtask(() {});
      expect(cachedImage.debugDisposed, isFalse);

      SchedulerBinding.instance.handleDrawFrame();
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.idle);
      expect(cachedImage.debugDisposed, isTrue);
    },
  );

  test('synchronous listener prevents idle microtask disposal and removing it disposes without a frame', () async {
    // Case 1: maximumSize = 0 disposes _CachedImage and _LiveImage via microtasks
    // inside putIfAbsent, but a synchronous listener attached immediately after
    // putIfAbsent returns must keep the stream alive.
    imageCache.maximumSize = 0;
    final ui.Image uncachedImage = await createTestImage(width: 8, height: 8, cache: false);
    final uncachedCompleter = TestImageStreamCompleter()..testSetImage(uncachedImage);

    imageCache.putIfAbsent('zero_cache_sync_listener', () => uncachedCompleter);
    var listenerCalled = false;
    final uncachedListener = ImageStreamListener((ImageInfo info, bool syncCall) {
      listenerCalled = true;
      info.dispose();
    });
    uncachedCompleter.addListener(uncachedListener);
    expect(listenerCalled, isTrue);

    await Future<void>.microtask(() {});
    expect(uncachedImage.debugDisposed, isFalse);

    uncachedCompleter.removeListener(uncachedListener);
    expect(uncachedImage.debugDisposed, isTrue);

    // Case 2: _LiveImage disposal via last-listener removal completes via
    // microtask without waiting for a frame when idle.
    imageCache.maximumSize = 1000;
    final ui.Image liveImage = await createTestImage(width: 8, height: 8, cache: false);
    final liveCompleter = TestImageStreamCompleter()..testSetImage(liveImage);
    final liveListener = ImageStreamListener((ImageInfo info, bool syncCall) {
      info.dispose();
    });
    liveCompleter.addListener(liveListener);
    imageCache.putIfAbsent('live_idle_dispose', () => liveCompleter);
    expect(imageCache.evict('live_idle_dispose', includeLive: false), isTrue);
    await Future<void>.microtask(() {});
    expect(imageCache.statusForKey('live_idle_dispose').live, isTrue);
    expect(liveImage.debugDisposed, isFalse);

    liveCompleter.removeListener(liveListener);
    // _LiveImage.dispose() defers to a microtask so a synchronous listener could reattach.
    expect(liveImage.debugDisposed, isFalse);
    await Future<void>.microtask(() {});
    expect(liveImage.debugDisposed, isTrue);

    // Case 3: evict() with default includeLive: true disposes both _CachedImage
    // and _LiveImage handles via microtask when idle.
    final ui.Image evictedImage = await createTestImage(width: 8, height: 8, cache: false);
    final evictedCompleter = TestImageStreamCompleter()..testSetImage(evictedImage);
    final evictedListener = ImageStreamListener((ImageInfo info, bool syncCall) {
      info.dispose();
    });
    evictedCompleter.addListener(evictedListener);
    imageCache.putIfAbsent('evict_live_idle', () => evictedCompleter);
    expect(imageCache.evict('evict_live_idle'), isTrue);
    await Future<void>.microtask(() {});
    expect(evictedImage.debugDisposed, isFalse);
    evictedCompleter.removeListener(evictedListener);
    expect(evictedImage.debugDisposed, isTrue);

    // Case 4: clearLiveImages() when idle disposes _LiveImage handle via microtask.
    final ui.Image clearLiveImage = await createTestImage(width: 8, height: 8, cache: false);
    final clearLiveCompleter = TestImageStreamCompleter()..testSetImage(clearLiveImage);
    final clearLiveListener = ImageStreamListener((ImageInfo info, bool syncCall) {
      info.dispose();
    });
    clearLiveCompleter.addListener(clearLiveListener);
    imageCache.putIfAbsent('clear_live_idle', () => clearLiveCompleter);
    expect(imageCache.evict('clear_live_idle', includeLive: false), isTrue);
    await Future<void>.microtask(() {});

    imageCache.clearLiveImages();
    await Future<void>.microtask(() {});
    expect(clearLiveImage.debugDisposed, isFalse);
    clearLiveCompleter.removeListener(clearLiveListener);
    expect(clearLiveImage.debugDisposed, isTrue);
  });

  test(
    'errors thrown during idle microtask handle disposal are reported via FlutterError',
    () async {
      final FlutterExceptionHandler? oldOnError = FlutterError.onError;
      final errors = <FlutterErrorDetails>[];
      FlutterError.onError = errors.add;
      addTearDown(() {
        FlutterError.onError = oldOnError;
      });

      final ui.Image throwingImage = await createTestImage(width: 8, height: 8, cache: false);
      final throwingCompleter = _ThrowingOnDisposedImageStreamCompleter()
        ..testSetImage(throwingImage);
      final ui.Image siblingImage = await createTestImage(width: 8, height: 8, cache: false);
      final siblingCompleter = TestImageStreamCompleter()..testSetImage(siblingImage);

      imageCache.putIfAbsent('throwing_dispose', () => throwingCompleter);
      imageCache.putIfAbsent('sibling_dispose', () => siblingCompleter);
      await Future<void>.microtask(() {});
      expect(errors, isEmpty);

      imageCache.clear();
      await Future<void>.microtask(() {});

      expect(errors, hasLength(1));
      expect(errors.single.exception, isA<StateError>());
      expect(errors.single.library, 'image resource service');
      expect(throwingImage.debugDisposed, isTrue);
      expect(siblingImage.debugDisposed, isTrue);
    },
  );

  test(
    'idle disposal scheduled in an unflushed FakeAsync zone is drained on the next frame',
    () async {
      final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
      final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

      imageCache.putIfAbsent('unflushed_fake_async', () => completer);
      await Future<void>.microtask(() {});
      expect(cachedImage.debugDisposed, isFalse);

      // Drain any previously registered post-frame fallback so this test
      // verifies that FakeAsync registers the fallback itself.
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
      expect(cachedImage.debugDisposed, isFalse);

      FakeAsync().run((FakeAsync async) {
        imageCache.clear();
        // Deliberately exit without calling async.flushMicrotasks().
      });

      // The microtask was scheduled in the abandoned FakeAsync zone, so a real-zone
      // microtask does not flush it; the post-frame fallback must still drain it.
      await Future<void>.microtask(() {});
      expect(cachedImage.debugDisposed, isFalse);

      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
      expect(cachedImage.debugDisposed, isTrue);
    },
  );

  test('clear defers disposal until next frame when called during postFrameCallbacks', () async {
    final ui.Image cachedImage = await createTestImage(width: 8, height: 8, cache: false);
    final completer = TestImageStreamCompleter()..testSetImage(cachedImage);

    imageCache.putIfAbsent('post_frame_clear', () => completer);
    await Future<void>.microtask(() {});
    expect(cachedImage.debugDisposed, isFalse);

    var postFrameRan = false;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      postFrameRan = true;
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.postFrameCallbacks);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      imageCache.clear();
    });

    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    expect(postFrameRan, isTrue);

    await Future<void>.microtask(() {});
    // Disposals during postFrameCallbacks must wait for the next frame.
    expect(cachedImage.debugDisposed, isFalse);

    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    expect(cachedImage.debugDisposed, isTrue);
  });

  test(
    'idle microtask disposal isolates zones so nested FakeAsync does not drain outer handles',
    () async {
      imageCache.maximumSize = 0;
      final ui.Image outerImage = await createTestImage(width: 8, height: 8, cache: false);
      final outerCompleter = TestImageStreamCompleter()..testSetImage(outerImage);
      final ui.Image innerImage = await createTestImage(width: 8, height: 8, cache: false);
      final innerCompleter = TestImageStreamCompleter()..testSetImage(innerImage);

      // Queue idle disposal in the outer zone without yielding the synchronous turn.
      imageCache.putIfAbsent('outer_zone_image', () => outerCompleter);

      FakeAsync().run((FakeAsync async) {
        imageCache.putIfAbsent('inner_zone_image', () => innerCompleter);
        async.flushMicrotasks();
      });

      // Only the inner FakeAsync zone's handle should have been disposed.
      expect(innerImage.debugDisposed, isTrue);
      expect(outerImage.debugDisposed, isFalse);

      // A synchronous listener attached in the outer zone after FakeAsync exits
      // must still keep the outer stream alive across the outer microtask flush.
      final outerListener = ImageStreamListener((ImageInfo info, bool syncCall) {
        info.dispose();
      });
      outerCompleter.addListener(outerListener);

      await Future<void>.microtask(() {});
      expect(outerImage.debugDisposed, isFalse);

      outerCompleter.removeListener(outerListener);
      expect(outerImage.debugDisposed, isTrue);
    },
  );

  test('idle microtask disposal runs onDisposed in its originating zone', () async {
    final ui.Image imageA = await createTestImage(width: 8, height: 8, cache: false);
    final ui.Image imageB = await createTestImage(width: 8, height: 8, cache: false);
    final completerA = _ZoneRecordingImageStreamCompleter()..testSetImage(imageA);
    final completerB = _ZoneRecordingImageStreamCompleter()..testSetImage(imageB);

    imageCache.putIfAbsent('zone_a', () => completerA);
    imageCache.putIfAbsent('zone_b', () => completerB);
    await Future<void>.microtask(() {});

    final Zone zoneA = Zone.current.fork();
    final Zone zoneB = Zone.current.fork();
    zoneA.run(() {
      expect(imageCache.evict('zone_a'), isTrue);
    });
    zoneB.run(() {
      expect(imageCache.evict('zone_b'), isTrue);
    });

    await Future<void>.microtask(() {});
    expect(imageA.debugDisposed, isTrue);
    expect(imageB.debugDisposed, isTrue);
    expect(completerA.disposedInZone, same(zoneA));
    expect(completerB.disposedInZone, same(zoneB));
  });

  test('pending OneFrameImageStreamCompleter completing after idle memory pressure disposes image without throwing', () async {
    final FlutterExceptionHandler? oldOnError = FlutterError.onError;
    final flutterErrors = <FlutterErrorDetails>[];
    FlutterError.onError = flutterErrors.add;
    addTearDown(() {
      FlutterError.onError = oldOnError;
    });

    final imageFuture = Completer<ImageInfo>();
    final completer = OneFrameImageStreamCompleter(imageFuture.future);
    final listener = ImageStreamListener((ImageInfo info, bool syncCall) {
      info.dispose();
    });
    completer.addListener(listener);
    imageCache.putIfAbsent('pending_one_frame', () => completer);
    completer.removeListener(listener);

    PaintingBinding.instance.handleMemoryPressure();
    await Future<void>.microtask(() {});

    final ui.Image lateImage = await createTestImage(width: 8, height: 8, cache: false);
    final uncaughtErrors = <Object>[];
    await runZonedGuarded<Future<void>>(
      () async {
        imageFuture.complete(ImageInfo(image: lateImage));
        await Future<void>.microtask(() {});
      },
      (Object error, StackTrace stack) {
        uncaughtErrors.add(error);
      },
    );

    expect(uncaughtErrors, isEmpty);
    expect(flutterErrors, isEmpty);
    expect(lateImage.debugDisposed, isTrue);
  });

  test('pending MultiFrameImageStreamCompleter codec arriving after idle memory pressure is disposed once without decoding', () async {
    final codecFuture = Completer<ui.Codec>();
    final completer = MultiFrameImageStreamCompleter(codec: codecFuture.future, scale: 1.0);
    final listener = ImageStreamListener((ImageInfo info, bool syncCall) {
      info.dispose();
    });
    completer.addListener(listener);
    imageCache.putIfAbsent('pending_multi_frame', () => completer);
    completer.removeListener(listener);

    PaintingBinding.instance.handleMemoryPressure();
    await Future<void>.microtask(() {});

    final fakeCodec = _CountingFakeCodec();
    codecFuture.complete(fakeCodec);
    await Future<void>.microtask(() {});

    expect(fakeCodec.disposeCount, 1);
    expect(fakeCodec.getNextFrameCount, 0);

    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    expect(fakeCodec.disposeCount, 1);
  });

  test('clear does not leave pending images stuck', () async {
    final ui.Image testImage = await createTestImage(width: 8, height: 8);

    final completer1 = TestImageStreamCompleter();

    imageCache.putIfAbsent(testImage, () {
      return completer1;
    });

    expect(imageCache.statusForKey(testImage).pending, true);
    expect(imageCache.statusForKey(testImage).live, true);
    expect(imageCache.statusForKey(testImage).keepAlive, false);

    imageCache.clear();

    // No one else is listening to the completer. It should not be considered
    // live anymore.

    expect(imageCache.statusForKey(testImage).pending, false);
    expect(imageCache.statusForKey(testImage).live, false);
    expect(imageCache.statusForKey(testImage).keepAlive, false);
  });
}

class _ThrowingOnDisposedImageStreamCompleter extends TestImageStreamCompleter {
  @override
  void onDisposed() {
    super.onDisposed();
    throw StateError('onDisposed failure');
  }
}

class _ZoneRecordingImageStreamCompleter extends TestImageStreamCompleter {
  Zone? disposedInZone;

  @override
  void onDisposed() {
    disposedInZone = Zone.current;
    super.onDisposed();
  }
}

class _CountingFakeCodec implements ui.Codec {
  int disposeCount = 0;
  int getNextFrameCount = 0;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    getNextFrameCount += 1;
    throw StateError('getNextFrame should not be called on a disposed completer');
  }

  @override
  void dispose() {
    disposeCount += 1;
  }
}
