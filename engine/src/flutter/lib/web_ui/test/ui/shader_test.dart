// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import '../common/test_initialization.dart';

Future<EngineImage> createTestImage({int width = 2, int height = 2}) async {
  final completer = Completer<EngineImage>();
  ui.decodeImageFromPixels(Uint8List(width * height * 4), width, height, ui.PixelFormat.rgba8888, (
    ui.Image image,
  ) {
    completer.complete(image as EngineImage);
  });
  return completer.future;
}

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpUnitTests(withImplicitView: true, setUpTestViewDimensions: false);

  group('ui.Shader', () {
    test('Sweep gradient', () {
      final gradient = ui.Gradient.sweep(ui.Offset.zero, testColors) as EngineGradient;
      expect(gradient.getBackendShader(ui.FilterQuality.none), isA<BackendGradient>());
      expect(gradient.getBackendShader(ui.FilterQuality.none).isGradient, isTrue);
    });

    test('Linear gradient', () {
      final gradient =
          ui.Gradient.linear(ui.Offset.zero, const ui.Offset(0, 1), testColors) as EngineGradient;
      expect(gradient.getBackendShader(ui.FilterQuality.none), isA<BackendGradient>());
      expect(gradient.getBackendShader(ui.FilterQuality.none).isGradient, isTrue);
    });

    test('Radial gradient', () {
      final gradient = ui.Gradient.radial(ui.Offset.zero, 10, testColors) as EngineGradient;
      expect(gradient.getBackendShader(ui.FilterQuality.none), isA<BackendGradient>());
      expect(gradient.getBackendShader(ui.FilterQuality.none).isGradient, isTrue);
    });

    test('Conical gradient', () {
      final gradient = ui.Gradient.radial(
        ui.Offset.zero,
        10,
        testColors,
        null,
        ui.TileMode.clamp,
        null,
        const ui.Offset(10, 10),
        40,
      ) as EngineGradient;
      expect(gradient.getBackendShader(ui.FilterQuality.none), isA<BackendGradient>());
      expect(gradient.getBackendShader(ui.FilterQuality.none).isGradient, isTrue);
    });

    test('Image shader isGradient is false', () async {
      final EngineImage image = await createTestImage();
      final imageShader = ui.ImageShader(
        image,
        ui.TileMode.clamp,
        ui.TileMode.repeated,
        Float64List.fromList(Matrix4.diagonal3Values(1, 2, 3).storage),
      ) as EngineImageShader;
      expect(imageShader.getBackendShader(ui.FilterQuality.none), isA<BackendImageShader>());
      expect(imageShader.getBackendShader(ui.FilterQuality.none).isGradient, isFalse);
      imageShader.dispose();
    });

    test('Image shader filterQuality delegate caching', () async {
      final EngineImage image = await createTestImage();
      final imageShader = ui.ImageShader(
        image,
        ui.TileMode.clamp,
        ui.TileMode.repeated,
        Float64List.fromList(Matrix4.diagonal3Values(1, 2, 3).storage),
      ) as EngineImageShader;
      final BackendShader backendShader1 = imageShader.getBackendShader(ui.FilterQuality.none);
      expect(backendShader1, isA<BackendImageShader>());

      // Request the same quality as the default quality (none).
      final BackendShader backendShader2 = imageShader.getBackendShader(ui.FilterQuality.none);
      expect(backendShader1, same(backendShader2));

      // Change quality to medium.
      final BackendShader backendShader3 = imageShader.getBackendShader(ui.FilterQuality.medium);
      expect(backendShader1, isNot(same(backendShader3)));

      // Ask for medium again.
      final BackendShader backendShader4 = imageShader.getBackendShader(ui.FilterQuality.medium);
      expect(backendShader3, same(backendShader4));

      // Done with the shader.
      imageShader.dispose();
    });

    test('Image shader initialize/dispose cycle', () async {
      final EngineImage image = await createTestImage();
      final imageShader = ui.ImageShader(
        image,
        ui.TileMode.clamp,
        ui.TileMode.repeated,
        Float64List.fromList(Matrix4.diagonal3Values(1, 2, 3).storage),
      ) as EngineImageShader;
      final backendShader =
          imageShader.getBackendShader(ui.FilterQuality.none) as BackendImageShader;

      expect(backendShader.debugDisposed, isFalse);
      expect(imageShader.getBackendShader(ui.FilterQuality.none), same(backendShader));
      expect(image.debugDisposed, isFalse);
      imageShader.dispose();
      expect(backendShader.debugDisposed, isTrue);
      expect(image.debugDisposed, isFalse);

      // Disposing again should be a no-op and not crash.
      imageShader.dispose();
      expect(backendShader.debugDisposed, isTrue);
      expect(image.debugDisposed, isFalse);
    });

    test('FragmentShader isGradient is false', () {
      final program = EngineFragmentProgram.fromBytes('test', utf8.encode(_kSolidRedShaderJson));
      final fragmentShader = program.fragmentShader() as EngineFragmentShader;
      expect(fragmentShader.getBackendShader(ui.FilterQuality.none).isGradient, isFalse);
      fragmentShader.dispose();
      program.dispose();
    });

    test('FragmentShader sampler lifecycle and cleanup', () async {
      final program = EngineFragmentProgram.fromBytes(
        'texture_test',
        utf8.encode(_kTextureShaderJson),
      );
      expect(program.floatCount, 2);
      expect(program.textureCount, 1);
      final fragmentShader = program.fragmentShader() as EngineFragmentShader;
      expect(
        reason: 'Room is reserved after the uniforms for each sampler width and height',
        fragmentShader.debugFloats,
        hasLength(4),
      );

      expect(
        () => fragmentShader.backendShader,
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'toString()',
            startsWith('Exception: Invalid uniform data for shader texture_test'),
          ),
        ),
        reason: 'A backend shader cannot be built while a sampler is unbound',
      );

      final EngineImage image1 = await createTestImage();
      final EngineImage image2 = await createTestImage();

      expect(() => fragmentShader.setFloat(2, 1), throwsRangeError);
      expect(() => fragmentShader.setImageSampler(1, image1), throwsRangeError);

      fragmentShader.setImageSampler(0, image1);
      final BackendImageShader sampler1 = fragmentShader.debugImageSamplers[0]!;
      expect(sampler1.debugDisposed, isFalse);
      expect(fragmentShader.debugFloats.sublist(2), <double>[2, 2]);
      final BackendShader backendShader1 = fragmentShader.backendShader;
      expect(fragmentShader.backendShader, same(backendShader1));

      // Overwriting sampler at index 0 should dispose the old sampler and the
      // backend shader that was built with it.
      fragmentShader.setImageSampler(0, image2);
      final BackendImageShader sampler2 = fragmentShader.debugImageSamplers[0]!;
      expect(sampler1.debugDisposed, isTrue);
      expect(sampler2.debugDisposed, isFalse);
      expect(backendShader1.debugDisposed, isTrue);
      expect(fragmentShader.cachedBackendShader, isNull);
      final BackendShader backendShader2 = fragmentShader.backendShader;

      // Disposing fragmentShader should dispose sampler2 and the backend shader.
      fragmentShader.dispose();
      expect(sampler2.debugDisposed, isTrue);
      expect(backendShader2.debugDisposed, isTrue);
      expect(fragmentShader.debugImageSamplers, isEmpty);
      expect(() => fragmentShader.setImageSampler(0, image1), throwsA(isA<AssertionError>()));

      image1.dispose();
      image2.dispose();
      program.dispose();
    });

    test('FragmentShader stores each sampler size at its own offset after the uniforms', () async {
      final program = EngineFragmentProgram.fromBytes(
        'two_samplers',
        utf8.encode(_kTwoSamplerShaderJson),
      );
      expect(program.floatCount, 2);
      expect(program.textureCount, 2);
      final fragmentShader = program.fragmentShader() as EngineFragmentShader;
      final EngineImage wide = await createTestImage(width: 3, height: 1);
      final EngineImage tall = await createTestImage(width: 1, height: 4);

      fragmentShader.setFloat(0, 5);
      fragmentShader.setFloat(1, 6);
      // Bind the second sampler first, so its size must not depend on call order.
      fragmentShader.setImageSampler(1, tall);
      expect(fragmentShader.debugImageSamplers.keys, orderedEquals(<int>[1]));
      expect(fragmentShader.debugFloats, <double>[5, 6, 0, 0, 1, 4]);
      expect(
        () => fragmentShader.backendShader,
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'toString()',
            contains('image sampler 0 has not been set'),
          ),
        ),
      );

      fragmentShader.setImageSampler(0, wide);
      expect(fragmentShader.debugImageSamplers.keys, orderedEquals(<int>[0, 1]));
      expect(fragmentShader.debugFloats, <double>[5, 6, 3, 1, 1, 4]);
      expect(fragmentShader.backendShader.debugDisposed, isFalse);

      fragmentShader.dispose();
      expect(fragmentShader.debugImageSamplers, isEmpty);
      wide.dispose();
      tall.dispose();
      program.dispose();
    });

    test('Gradient validates color stops count', () {
      final threeColors = <ui.Color>[
        const ui.Color(0xFF000000),
        const ui.Color(0xFF888888),
        const ui.Color(0xFFFFFFFF),
      ];
      final twoStops = <double>[0.0, 1.0];

      // Throws if colorStops is omitted but colors does not have length 2.
      expect(
        () => ui.Gradient.linear(ui.Offset.zero, const ui.Offset(0, 1), threeColors),
        throwsArgumentError,
      );
      expect(() => ui.Gradient.radial(ui.Offset.zero, 10, threeColors), throwsArgumentError);
      expect(() => ui.Gradient.sweep(ui.Offset.zero, threeColors), throwsArgumentError);

      // Throws if colors and colorStops have mismatched lengths.
      expect(
        () => ui.Gradient.linear(ui.Offset.zero, const ui.Offset(0, 1), threeColors, twoStops),
        throwsArgumentError,
      );
      expect(
        () => ui.Gradient.radial(ui.Offset.zero, 10, threeColors, twoStops),
        throwsArgumentError,
      );
      expect(() => ui.Gradient.sweep(ui.Offset.zero, threeColors, twoStops), throwsArgumentError);
    });
  });
}

const List<ui.Color> testColors = <ui.Color>[ui.Color(0xFFFFFF00), ui.Color(0xFFFFFFFF)];

const String _kSolidRedShaderJson = r'''
{
  "sksl": {
    "entrypoint": "main",
    "shader": "half4 main(float2 fragCoord) {return half4(1.0, 0.0, 0.0, 1.0);}",
    "stage": 1,
    "uniforms": []
  }
}
''';

const String _kTextureShaderJson = r'''
{
  "format_version": 1,
  "sksl": {
    "entrypoint": "texture_fragment_main",
    "shader": "// This SkSL shader is autogenerated by spirv-cross.\n\nfloat4 flutter_FragCoord;\n\nuniform vec2 u_size;\nuniform shader u_texture;\nuniform half2 u_texture_size;\n\nvec4 frag_color;\n\nvec2 FLT_flutter_local_FlutterFragCoord()\n{\n    return flutter_FragCoord.xy;\n}\n\nvoid FLT_main()\n{\n    frag_color = u_texture.eval(u_texture_size * ( FLT_flutter_local_FlutterFragCoord() / u_size));\n}\n\nhalf4 main(float2 iFragCoord)\n{\n      flutter_FragCoord = float4(iFragCoord, 0, 0);\n      FLT_main();\n      return frag_color;\n}\n",
    "stage": 1,
    "uniforms": [
      {
        "array_elements": 0,
        "bit_width": 32,
        "columns": 1,
        "location": 0,
        "name": "u_size",
        "rows": 2,
        "type": 10
      },
      {
        "array_elements": 0,
        "bit_width": 0,
        "columns": 1,
        "location": 1,
        "name": "u_texture",
        "rows": 1,
        "type": 12
      }
    ]
  }
}
''';

const String _kTwoSamplerShaderJson = r'''
{
  "sksl": {
    "entrypoint": "main",
    "shader": "uniform vec2 u_scale;\nuniform shader u_first;\nuniform shader u_second;\nuniform half2 u_first_size;\nuniform half2 u_second_size;\n\nhalf4 main(float2 fragCoord) {\n  return u_first.eval(fragCoord * u_scale / float2(u_first_size)) + u_second.eval(fragCoord * u_scale / float2(u_second_size));\n}\n",
    "stage": 1,
    "uniforms": [
      {
        "array_elements": 0,
        "bit_width": 32,
        "columns": 1,
        "location": 0,
        "name": "u_scale",
        "rows": 2,
        "type": 10
      },
      {
        "array_elements": 0,
        "bit_width": 0,
        "columns": 1,
        "location": 1,
        "name": "u_first",
        "rows": 1,
        "type": 12
      },
      {
        "array_elements": 0,
        "bit_width": 0,
        "columns": 1,
        "location": 2,
        "name": "u_second",
        "rows": 1,
        "type": 12
      }
    ]
  }
}
''';
