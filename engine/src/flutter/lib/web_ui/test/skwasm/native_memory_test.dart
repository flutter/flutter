// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';
import '../ui/utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

/// Reads the live native object count at [index] in `skwasmGetLiveObjectCounts`.
///
/// Indices match the order in `SkwasmRenderer.dumpDebugInfo`.
int _liveObjectCount(int index) => withStackScope((StackScope scope) {
  final Pointer<Uint32> counts = scope.allocUint32Array(28);
  skwasmGetLiveObjectCounts(counts);
  return counts[index];
});

int _liveTextStyleCount() => _liveObjectCount(7);
int _liveImageCount() => _liveObjectCount(17);
int _livePaintCount() => _liveObjectCount(18);
int _livePictureCount() => _liveObjectCount(20);
int _livePictureRecorderCount() => _liveObjectCount(21);
int _liveShaderCount() => _liveObjectCount(22);
int _liveRuntimeEffectCount() => _liveObjectCount(23);
int _liveStringCount() => _liveObjectCount(24);

String _shaderBundle(String source, {List<Object?> uniforms = const <Object?>[]}) =>
    jsonEncode(<String, Object?>{
      'sksl': <String, Object?>{
        'entrypoint': 'main',
        'shader': source,
        'stage': 1,
        'uniforms': uniforms,
      },
    });

void testMain() {
  setUpUnitTests(setUpTestViewDimensions: false);

  group('Skwasm native memory', () {
    test('EngineFragmentProgram.dispose releases its native runtime effect once', () {
      final int runtimeEffectsBefore = _liveRuntimeEffectCount();
      final program = EngineFragmentProgram.fromBytes(
        'valid',
        utf8.encode(_shaderBundle('half4 main(float2 fragCoord) { return half4(1.0); }')),
      );
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore + 1);

      program.dispose();
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);

      program.dispose();
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);
    });

    test('Rebuilding a FragmentShader after a uniform change releases the old native shader', () {
      final program = EngineFragmentProgram.fromBytes(
        'uniform',
        utf8.encode(
          _shaderBundle(
            'uniform float u_value;\nhalf4 main(float2 fragCoord) { return half4(u_value); }',
            uniforms: <Object?>[
              <String, Object?>{
                'array_elements': 0,
                'bit_width': 32,
                'columns': 1,
                'location': 0,
                'name': 'u_value',
                'rows': 1,
                'type': 10,
              },
            ],
          ),
        ),
      );
      final shader = program.fragmentShader() as EngineFragmentShader;
      final int shadersBefore = _liveShaderCount();

      for (var i = 0; i < 3; i++) {
        shader.setFloat(0, i.toDouble());
        expect(shader.backendShader.debugDisposed, isFalse);
        expect(_liveShaderCount(), shadersBefore + 1, reason: 'after rebuild $i');
      }

      shader.dispose();
      expect(_liveShaderCount(), shadersBefore);
      program.dispose();
    });

    test(
      'Invalid SkSL does not leak native runtime effects or strings',
      () {
        final int runtimeEffectsBefore = _liveRuntimeEffectCount();
        final int stringsBefore = _liveStringCount();
        expect(
          () => EngineFragmentProgram.fromBytes(
            'invalid',
            utf8.encode(_shaderBundle('half4 main(float2 fragCoord) { return undefinedColor; }')),
          ),
          throwsA(
            isA<Exception>().having(
              (Exception e) => e.toString(),
              'toString()',
              contains('\nSkSL Error:\n'),
            ),
          ),
        );
        expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);
        expect(_liveStringCount(), stringsBefore);
      },
      skip: isWimp, // https://github.com/flutter/flutter/issues/175431
    );

    test('SkwasmImage.clone share same handle and box', () {
      final pixels = Uint8List(4);
      final SkwasmImage backendImage = createSkwasmImageFromPixels(
        pixels,
        1,
        1,
        ui.PixelFormat.rgba8888,
      );
      final image = EngineImage(backendImage, 1, 1);

      final EngineImage clone = image.clone();
      expect(
        (clone.backendImage as SkwasmImage).handle,
        (image.backendImage as SkwasmImage).handle,
      );
      expect(clone.box, image.box);
      expect(image.box.refCount, 2);

      image.dispose();
      expect(clone.debugDisposed, isFalse);
      expect(clone.box.refCount, 1);

      clone.dispose();
      expect(clone.debugDisposed, isTrue);
      expect(clone.box.refCount, 0);
    });

    test('EnginePicture.clone shares the same SkwasmPicture handle and box', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 10, 10), ui.Paint());
      final picture = recorder.endRecording() as EnginePicture;

      final EnginePicture clone = picture.clone();
      expect(
        (clone.backendPicture as SkwasmPicture).handle,
        (picture.backendPicture as SkwasmPicture).handle,
      );
      expect(clone.box, picture.box);
      expect(picture.box.refCount, 2);

      picture.dispose();
      expect(clone.isDisposed, isFalse);
      expect(clone.box.refCount, 1);

      clone.dispose();
      expect(clone.isDisposed, isTrue);
      expect(clone.box.refCount, 0);
    });

    test('SkwasmImage.dispose is idempotent and does not underflow live image count', () {
      final int baseline = _liveImageCount();
      final SkwasmImage backendImage = createSkwasmImageFromPixels(
        Uint8List(4),
        1,
        1,
        ui.PixelFormat.rgba8888,
      );
      expect(_liveImageCount(), baseline + 1);

      backendImage.dispose();
      expect(_liveImageCount(), baseline);

      backendImage.dispose();
      expect(_liveImageCount(), baseline);
    });

    test('Undisposed EnginePicture collected by finalizer frees the native SkwasmPicture and ImageSource', () async {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _livePictureCount();

        // Plain picture with null imageTracker.
        final plainRecorder = ui.PictureRecorder();
        final plainCanvas = ui.Canvas(plainRecorder);
        plainCanvas.drawRect(const ui.Rect.fromLTRB(0, 0, 10, 10), ui.Paint());
        final plainPicture = plainRecorder.endRecording() as EnginePicture;
        expect(_livePictureCount(), baseline + 1);

        mockFinalizer.trigger(plainPicture.box);
        expect(_livePictureCount(), baseline);

        // Picture retaining an ImageSource via PictureImageTracker.
        final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
        final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
        final ImageSource source = image.imageSource!;

        final imageRecorder = ui.PictureRecorder();
        final imageCanvas = ui.Canvas(imageRecorder);
        imageCanvas.drawImage(image, ui.Offset.zero, ui.Paint());
        final trackedPicture = imageRecorder.endRecording() as EnginePicture;
        expect(_livePictureCount(), baseline + 1);

        image.dispose();
        expect(source.debugIsClosed, isFalse);

        mockFinalizer.trigger(trackedPicture.box);
        expect(_livePictureCount(), baseline);
        expect(source.debugIsClosed, isTrue);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test('Abandoned PictureRecorder releases retained ImageSource via finalizer', () async {
      final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
      final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
      final ImageSource source = image.imageSource!;

      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _livePictureRecorderCount();
        final recorder = ui.PictureRecorder();
        expect(_livePictureRecorderCount(), baseline);
        final canvas = ui.Canvas(recorder) as EngineCanvas;
        final BackendCanvas backendCanvas = canvas.backendCanvas;
        expect(_livePictureRecorderCount(), baseline + 1);
        canvas.drawImage(image, ui.Offset.zero, ui.Paint());

        image.dispose();
        expect(source.debugIsClosed, isFalse);

        expect(mockFinalizer.registeredPairs, hasLength(1));
        expect(mockFinalizer.registeredPairs.single.target, same(backendCanvas));
        expect(mockFinalizer.registeredPairs.single.value, isA<UniqueRef<Object?>>());

        mockFinalizer.trigger(backendCanvas);
        expect(_livePictureRecorderCount(), baseline);
        expect(source.debugIsClosed, isTrue);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test(
      'SkwasmPicture.toImageSync retains ImageSource after picture and source image disposal',
      () async {
        final DomImageData greenData = createBlankDomImageData(4, 4);
        for (var i = 0; i < greenData.data.length; i += 4) {
          greenData.data[i] = 0;
          greenData.data[i + 1] = 255;
          greenData.data[i + 2] = 0;
          greenData.data[i + 3] = 255;
        }
        final DomImageBitmap bitmap = await createImageBitmap(greenData);
        final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
        final ImageSource source = image.imageSource!;

        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawImage(image, ui.Offset.zero, ui.Paint());
        final ui.Picture picture = recorder.endRecording();

        // Dispose source image before converting picture to a deferred image.
        image.dispose();
        expect(source.debugIsClosed, isFalse);

        final snapshot = picture.toImageSync(4, 4) as EngineImage;
        // Disposing the intermediate picture (as Scene.toImageSync does) must not
        // close the ImageSource while the deferred snapshot still needs it.
        picture.dispose();
        expect(source.debugIsClosed, isFalse);

        // Drawing snapshot into a second picture propagates the retained ImageSource.
        final secondRecorder = ui.PictureRecorder();
        ui.Canvas(secondRecorder).drawImage(snapshot, ui.Offset.zero, ui.Paint());
        final ui.Picture secondPicture = secondRecorder.endRecording();

        final ByteData? pixels = await snapshot.toByteData();
        expect(pixels, isNotNull);
        expect(pixels!.getUint8(0), 0);
        expect(pixels.getUint8(1), 255);
        expect(pixels.getUint8(2), 0);
        expect(pixels.getUint8(3), 255);

        snapshot.dispose();
        expect(source.debugIsClosed, isFalse);

        secondPicture.dispose();
        expect(source.debugIsClosed, isTrue);
      },
    );

    test(
      'Undisposed EnginePicture.toImageSync image releases retained ImageSource on GC',
      () async {
        final Finalizer originalFinalizer = UniqueRef.finalizer;
        final mockFinalizer = _MockFinalizer();
        UniqueRef.finalizer = mockFinalizer;
        try {
          final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
          final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
          final ImageSource source = image.imageSource!;

          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawImage(image, ui.Offset.zero, ui.Paint());
          final picture = recorder.endRecording() as EnginePicture;
          final snapshot = picture.toImageSync(4, 4) as EngineImage;

          // Collect undisposed source image and dispose intermediate picture.
          mockFinalizer.trigger(image.box);
          picture.dispose();
          expect(source.debugIsClosed, isFalse);

          // Collecting the undisposed deferred snapshot releases the ImageSource.
          mockFinalizer.trigger(snapshot.box);
          expect(source.debugIsClosed, isTrue);
        } finally {
          UniqueRef.finalizer = originalFinalizer;
        }
      },
    );

    test('SkwasmParagraphBuilder disposes scratch native text style when style throws', () {
      final SkwasmFontCollection collection = (renderer as SkwasmRenderer).skwasmFontCollection;
      final int baseline = _liveTextStyleCount();

      final cases = <({String label, EngineParagraphStyle style})>[
        (label: 'getTextStyle throws', style: const _ThrowingParagraphStyle()),
        (
          label: 'EngineTextStyle getter throws',
          style: _ThrowingParagraphStyle(textStyle: _ThrowingTextStyle()),
        ),
      ];

      for (final (:String label, :EngineParagraphStyle style) in cases) {
        expect(() => SkwasmParagraphBuilder(style, collection), throwsStateError, reason: label);
        expect(_liveTextStyleCount(), baseline, reason: label);
      }
    });

    test(
      'SkwasmParagraphBuilder.pushStyle disposes scratch native text style when style throws',
      () {
        final SkwasmFontCollection collection = (renderer as SkwasmRenderer).skwasmFontCollection;
        final builder = SkwasmParagraphBuilder(const EngineParagraphStyle(), collection);
        addTearDown(builder.dispose);
        final int baseline = _liveTextStyleCount();

        expect(() => builder.pushStyle(_ThrowingTextStyle()), throwsStateError);
        expect(_liveTextStyleCount(), baseline);
      },
    );

    test('SkwasmParagraphBuilder disposes native style resources when later properties throw', () {
      final SkwasmFontCollection collection = (renderer as SkwasmRenderer).skwasmFontCollection;
      final int textStylesBefore = _liveTextStyleCount();
      final int paintsBefore = _livePaintCount();
      final int stringsBefore = _liveStringCount();

      final cases = <({String label, EngineParagraphStyle style})>[
        (
          label: 'hyphenCharacter throws after textStyle disposal',
          style: const _ThrowingParagraphStyle(ellipsis: '...', throwOnHyphenCharacter: true),
        ),
        (
          label: 'effectiveFontVariations throws after native paint and string properties',
          style: _ThrowingParagraphStyle(textStyle: _LateThrowingTextStyle()),
        ),
      ];

      for (final (:String label, :EngineParagraphStyle style) in cases) {
        expect(() => SkwasmParagraphBuilder(style, collection), throwsStateError, reason: label);
        expect(_liveTextStyleCount(), textStylesBefore, reason: label);
        expect(_livePaintCount(), paintsBefore, reason: label);
        expect(_liveStringCount(), stringsBefore, reason: label);
      }
    });

    test(
      'SkwasmParagraphBuilder stays usable and balanced after consecutive failing pushStyle calls',
      () {
        final SkwasmFontCollection collection = (renderer as SkwasmRenderer).skwasmFontCollection;
        final builder = SkwasmParagraphBuilder(
          const EngineParagraphStyle(fontSize: 16),
          collection,
        );
        addTearDown(builder.dispose);
        final int textStylesBefore = _liveTextStyleCount();
        final int paintsBefore = _livePaintCount();
        final int stringsBefore = _liveStringCount();

        for (final failingStyle in <EngineTextStyle>[
          _ThrowingTextStyle(),
          _ThrowingTextStyle(),
          _LateThrowingTextStyle(),
        ]) {
          expect(() => builder.pushStyle(failingStyle), throwsStateError);
          expect(_liveTextStyleCount(), textStylesBefore);
          expect(_livePaintCount(), paintsBefore);
          expect(_liveStringCount(), stringsBefore);
        }

        builder.pushStyle(EngineTextStyle(color: const ui.Color(0xFF000000)));
        builder.addText('hello');
        builder.pop();
        final SkwasmParagraph paragraph = builder.build();
        addTearDown(paragraph.dispose);
        paragraph.layout(200);

        expect(paragraph.maxIntrinsicWidth, greaterThan(0));
        expect(_liveTextStyleCount(), textStylesBefore);
        expect(_livePaintCount(), paintsBefore);
        expect(_liveStringCount(), stringsBefore);
      },
    );
  });
}

class _ThrowingParagraphStyle extends EngineParagraphStyle {
  const _ThrowingParagraphStyle({
    this.textStyle,
    this.throwOnHyphenCharacter = false,
    super.ellipsis,
  });

  final EngineTextStyle? textStyle;
  final bool throwOnHyphenCharacter;

  @override
  EngineTextStyle getTextStyle() {
    if (textStyle != null) {
      return textStyle!;
    }
    if (throwOnHyphenCharacter) {
      return super.getTextStyle();
    }
    throw StateError('getTextStyle failed');
  }

  @override
  String? get hyphenCharacter {
    if (throwOnHyphenCharacter) {
      throw StateError('hyphenCharacter failed');
    }
    return super.hyphenCharacter;
  }
}

class _ThrowingTextStyle implements EngineTextStyle {
  @override
  ui.Color? get color => throw StateError('color failed');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LateThrowingTextStyle implements EngineTextStyle {
  @override
  ui.Color? get color => null;

  @override
  ui.TextDecoration? get decoration => null;

  @override
  ui.Color? get decorationColor => null;

  @override
  ui.TextDecorationStyle? get decorationStyle => null;

  @override
  double? get decorationThickness => null;

  @override
  ui.FontWeight? get fontWeight => null;

  @override
  ui.FontStyle? get fontStyle => null;

  @override
  ui.TextBaseline? get textBaseline => null;

  @override
  List<String> get effectiveFontFamilies => const <String>[];

  @override
  double? get fontSize => null;

  @override
  double? get letterSpacing => null;

  @override
  double? get wordSpacing => null;

  @override
  double? get height => null;

  @override
  bool? get halfLeading => null;

  @override
  ui.Locale? get locale => const ui.Locale('en', 'US');

  @override
  ui.Paint? get background => ui.Paint()..color = const ui.Color(0xFFFF0000);

  @override
  ui.Paint? get foreground => null;

  @override
  List<ui.Shadow>? get shadows => null;

  @override
  List<ui.FontFeature>? get fontFeatures => const <ui.FontFeature>[ui.FontFeature.enable('liga')];

  @override
  List<ui.FontVariation> get effectiveFontVariations =>
      throw StateError('effectiveFontVariations failed');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockFinalizer extends NativeMemoryFinalizer {
  _MockFinalizer() : super((_) {});
  final List<({Object target, Object value, Object? detach})> registeredPairs =
      <({Object target, Object value, Object? detach})>[];

  @override
  void attach(Object target, Object value, {Object? detach}) {
    registeredPairs.add((target: target, value: value, detach: detach));
  }

  @override
  void detach(Object detach) {
    registeredPairs.removeWhere((pair) => identical(pair.detach, detach));
  }

  void trigger(Object target) {
    final List<({Object target, Object value, Object? detach})> matches = registeredPairs
        .where((pair) => identical(pair.target, target))
        .toList();
    for (final match in matches) {
      if (match.value is UniqueRef<Object?>) {
        (match.value as UniqueRef<Object?>).collect();
      }
    }
  }
}
