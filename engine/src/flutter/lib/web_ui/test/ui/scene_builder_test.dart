// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:web_engine_tester/golden_tester.dart';

import '../common/rendering.dart';
import '../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests(withImplicitView: true, setUpTestViewDimensions: false);

  group('${ui.SceneBuilder}', () {
    const region = ui.Rect.fromLTWH(0, 0, 300, 300);
    test('Test offset layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushOffset(150, 150);
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(ui.Offset.zero, 50, ui.Paint()..color = const ui.Color(0xFF00FF00));
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_centered_circle.png', region: region);
    });

    test('Test transform layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      final transform = Matrix4.identity();

      // Push the identity matrix.
      sceneBuilder.pushTransform(transform.toFloat64());
      transform.translate(150, 150);
      transform.rotate(kUnitZ, math.pi / 3);
      sceneBuilder.pushTransform(transform.toFloat64());
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawRRect(
            ui.RRect.fromRectAndRadius(
              ui.Rect.fromCircle(center: ui.Offset.zero, radius: 50),
              const ui.Radius.circular(10),
            ),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_rotated_rounded_square.png', region: region);
    });

    test('Test clipRect layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(0, 0, 150, 150));
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(150, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_circle_clip_rect.png', region: region);
    });

    test('clipRect layer anti-aliases unless clipBehavior is hardEdge', () async {
      for (final (ui.Clip clipBehavior, bool antiAliased) in <(ui.Clip, bool)>[
        (ui.Clip.antiAlias, true),
        (ui.Clip.antiAliasWithSaveLayer, true),
        (ui.Clip.hardEdge, false),
      ]) {
        final sceneBuilder = ui.SceneBuilder();
        sceneBuilder.pushClipRect(
          const ui.Rect.fromLTRB(5.5, 5.5, 34.5, 34.5),
          clipBehavior: clipBehavior,
        );
        sceneBuilder.addPicture(
          ui.Offset.zero,
          drawPicture((ui.Canvas canvas) {
            canvas.drawColor(const ui.Color(0xFFFF0000), ui.BlendMode.srcOver);
          }),
        );
        sceneBuilder.pop();
        final ui.Scene scene = sceneBuilder.build();
        final ByteData pixels;
        try {
          final ui.Image image = await scene.toImage(40, 40);
          try {
            pixels = (await image.toByteData())!;
          } finally {
            image.dispose();
          }
        } finally {
          scene.dispose();
        }

        // Alpha of pixel (5, 20), which the left clip edge half-covers.
        expect(
          pixels.getUint8((20 * 40 + 5) * 4 + 3),
          antiAliased ? allOf(greaterThan(0), lessThan(255)) : anyOf(0, 255),
          reason: '$clipBehavior',
        );
        // Alpha of pixel (20, 20), inside the clip.
        expect(pixels.getUint8((20 * 40 + 20) * 4 + 3), 255, reason: '$clipBehavior');
      }
    });

    test('Devtools rendering regression test', () async {
      // This is a regression test for https://github.com/flutter/devtools/issues/8401
      final sceneBuilder = ui.SceneBuilder();

      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(12.0, 0.0, 300.0, 27.0));
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawOval(
            const ui.Rect.fromLTRB(15.0, 5.0, 64.0, 21.0),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_oval_clip_rect.png', region: region);
    });

    test('Test clipRRect layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushClipRRect(
        ui.RRect.fromRectAndRadius(
          const ui.Rect.fromLTRB(0, 0, 150, 150),
          const ui.Radius.circular(25),
        ),
        clipBehavior: ui.Clip.antiAlias,
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(150, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF00FF),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_circle_clip_rrect.png', region: region);
    });

    test('Test clipPath layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      final path = ui.Path();
      path.addOval(ui.Rect.fromCircle(center: const ui.Offset(150, 150), radius: 60));
      sceneBuilder.pushClipPath(path);
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            ui.Rect.fromCircle(center: const ui.Offset(150, 150), radius: 50),
            ui.Paint()..color = const ui.Color(0xFF00FFFF),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_rectangle_clip_circular_path.png', region: region);
    });

    test('Test opacity layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            ui.Rect.fromCircle(center: const ui.Offset(150, 150), radius: 50),
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      sceneBuilder.pushOpacity(0x7F, offset: const ui.Offset(150, 150));
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          final paint = ui.Paint()..color = const ui.Color(0xFFFF0000);
          canvas.drawCircle(const ui.Offset(-25, 0), 50, paint);
          canvas.drawCircle(const ui.Offset(25, 0), 50, paint);
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_opacity_circles_on_square.png', region: region);
    });

    test('shader mask layer', () async {
      final sceneBuilder = ui.SceneBuilder();

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          final paint = ui.Paint()..color = const ui.Color(0xFFFF0000);
          canvas.drawCircle(const ui.Offset(125, 150), 50, paint);
          canvas.drawCircle(const ui.Offset(175, 150), 50, paint);
        }),
      );

      final ui.Shader shader = ui.Gradient.linear(
        ui.Offset.zero,
        const ui.Offset(50, 50),
        <ui.Color>[const ui.Color(0xFFFFFFFF), const ui.Color(0x00000000)],
      );
      sceneBuilder.pushShaderMask(
        shader,
        const ui.Rect.fromLTRB(125, 125, 175, 175),
        ui.BlendMode.srcATop,
      );

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawRect(
            ui.Rect.fromCircle(center: const ui.Offset(150, 150), radius: 50),
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_shader_mask.png', region: region);
    });

    test('backdrop filter layer', () async {
      final sceneBuilder = ui.SceneBuilder();

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          // Create a red and blue checkerboard pattern
          final redPaint = ui.Paint()..color = const ui.Color(0xFFFF0000);
          final bluePaint = ui.Paint()..color = const ui.Color(0xFF0000FF);
          for (double y = 0; y < 300; y += 10) {
            for (double x = 0; x < 300; x += 10) {
              final paint = ((x + y) % 20 == 0) ? redPaint : bluePaint;
              canvas.drawRect(ui.Rect.fromLTWH(x, y, 10, 10), paint);
            }
          }
        }),
      );

      sceneBuilder.pushBackdropFilter(ui.ImageFilter.blur(sigmaX: 3.0, sigmaY: 3.0));

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(150, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_backdrop_filter.png', region: region);
    });

    test('empty backdrop filter layer with clip', () async {
      final sceneBuilder = ui.SceneBuilder();

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          // Create a red and blue checkerboard pattern
          final redPaint = ui.Paint()..color = const ui.Color(0xFFFF0000);
          final bluePaint = ui.Paint()..color = const ui.Color(0xFF0000FF);
          for (double y = 0; y < 300; y += 10) {
            for (double x = 0; x < 300; x += 10) {
              final paint = ((x + y) % 20 == 0) ? redPaint : bluePaint;
              canvas.drawRect(ui.Rect.fromLTWH(x, y, 10, 10), paint);
            }
          }
        }),
      );

      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(100, 100, 200, 200));

      sceneBuilder.pushBackdropFilter(ui.ImageFilter.blur(sigmaX: 3.0, sigmaY: 3.0));
      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_empty_backdrop_filter_with_clip.png', region: region);
    });

    test('blur image filter layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushImageFilter(ui.ImageFilter.blur(sigmaX: 5.0, sigmaY: 5.0));

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(150, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_image_filter.png', region: region);
    });

    test('matrix image filter layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushOffset(50.0, 50.0);

      final matrix = Matrix4.rotationZ(math.pi / 18);
      final matrixFilter = ui.ImageFilter.matrix(toMatrix64(matrix.storage));
      sceneBuilder.pushImageFilter(matrixFilter);
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawRect(region, ui.Paint()..color = const ui.Color(0xFF00FF00));
        }),
      );
      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_matrix_image_filter.png', region: region);
    });

    // Regression test for https://github.com/flutter/flutter/issues/154303
    test('image filter layer with offset', () async {
      final sceneBuilder = ui.SceneBuilder();

      sceneBuilder.pushClipRect(const ui.Rect.fromLTWH(100, 100, 100, 100));
      sceneBuilder.pushImageFilter(
        ui.ImageFilter.blur(sigmaX: 5.0, sigmaY: 5.0),
        offset: const ui.Offset(100, 100),
      );

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(50, 50),
            25,
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_image_filter_with_offset.png', region: region);
    });

    test('color filter layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      const sepia = ui.ColorFilter.matrix(<double>[
        0.393,
        0.769,
        0.189,
        0,
        0,
        0.349,
        0.686,
        0.168,
        0,
        0,
        0.272,
        0.534,
        0.131,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
      ]);
      sceneBuilder.pushColorFilter(sepia);

      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(150, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFF00FF00),
          );
        }),
      );

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_color_filter.png', region: region);
    });

    test('overlapping pictures in opacity layer', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushOpacity(128);
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(100, 150),
            100,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(200, 150),
            100,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_overlapping_pictures_in_opacity.png', region: region);
    });

    test('picture clipped out in final scene', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(0, 0, 125, 300));
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(50, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(200, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();

      await renderScene(sceneBuilder.build());
      await matchGoldenFile('scene_builder_picture_clipped_out.png', region: region);
    });

    test('picture clipped but scrolls back in', () async {
      // Frame 1: Clip out the right circle
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(0, 0, 125, 300));
      // Save this offsetLayer to add back in so we are using the same
      // picture layers on the next scene.
      final ui.OffsetEngineLayer offsetLayer = sceneBuilder.pushOffset(0, 0);
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(50, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(200, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();
      sceneBuilder.pop();
      await renderScene(sceneBuilder.build());

      // Frame 2: Clip out the left circle
      final sceneBuilder2 = ui.SceneBuilder();
      sceneBuilder2.pushClipRect(const ui.Rect.fromLTRB(150, 0, 300, 300));
      sceneBuilder2.addRetained(offsetLayer);
      sceneBuilder2.pop();
      await renderScene(sceneBuilder2.build());

      // Frame 3: Clip out the right circle again
      final sceneBuilder3 = ui.SceneBuilder();
      sceneBuilder3.pushClipRect(const ui.Rect.fromLTRB(0, 0, 125, 300));
      sceneBuilder3.addRetained(offsetLayer);
      sceneBuilder3.pop();
      await renderScene(sceneBuilder3.build());

      await matchGoldenFile(
        'scene_builder_picture_clipped_out_then_clipped_in.png',
        region: region,
      );
    });

    test('shader mask parent of clipped out picture', () async {
      final sceneBuilder = ui.SceneBuilder();
      final ui.Shader shader = ui.Gradient.linear(
        ui.Offset.zero,
        const ui.Offset(50, 50),
        <ui.Color>[const ui.Color(0xFFFFFFFF), const ui.Color(0x00000000)],
      );
      sceneBuilder.pushClipRect(const ui.Rect.fromLTRB(0, 0, 125, 300));
      sceneBuilder.pushShaderMask(
        shader,
        const ui.Rect.fromLTRB(25, 125, 75, 175),
        ui.BlendMode.srcATop,
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(50, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();
      sceneBuilder.pushShaderMask(
        shader,
        const ui.Rect.fromLTRB(175, 125, 225, 175),
        ui.BlendMode.srcATop,
      );
      sceneBuilder.addPicture(
        ui.Offset.zero,
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(200, 150),
            50,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();
      sceneBuilder.pop();
      await renderScene(sceneBuilder.build());

      await matchGoldenFile('scene_builder_shader_mask_clipped_out.png', region: region);
    });

    test('opacity layer with transformed children', () async {
      final sceneBuilder = ui.SceneBuilder();
      sceneBuilder.pushOffset(0, 0);
      sceneBuilder.pushOpacity(128);
      // Push some complex transforms
      final transform1 = Float64List.fromList([
        1.00,
        0.00,
        0.00,
        0.00,
        0.06,
        1.00,
        -0.88,
        0.00,
        -0.03,
        0.60,
        0.47,
        -0.00,
        -4.58,
        257.03,
        63.11,
        0.81,
      ]);
      final transform2 = Float64List.fromList([
        1.00,
        0.00,
        0.00,
        0.00,
        0.07,
        0.90,
        -0.94,
        0.00,
        -0.02,
        0.75,
        0.33,
        -0.00,
        -3.28,
        309.29,
        45.20,
        0.86,
      ]);
      sceneBuilder.pushTransform(Matrix4.identity().scaled(0.3, 0.3).toFloat64());
      sceneBuilder.pushTransform(transform1);
      sceneBuilder.pushTransform(transform2);

      sceneBuilder.addPicture(
        const ui.Offset(20, 20),
        drawPicture((ui.Canvas canvas) {
          canvas.drawCircle(
            const ui.Offset(25, 75),
            25,
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
        }),
      );
      sceneBuilder.pop();
      sceneBuilder.pop();
      sceneBuilder.pop();
      sceneBuilder.pop();
      sceneBuilder.pop();
      await renderScene(sceneBuilder.build());

      await matchGoldenFile(
        'scene_builder_opacity_layer_with_transformed_children.png',
        region: region,
      );
    });

    test('backdrop layer with default blur tile mode', () async {
      final ui.Scene scene = backdropBlurWithTileMode(null, 10, 50);
      await renderScene(scene);

      await matchGoldenFile(
        'scene_builder_backdrop_filter_blur_default_tile_mode.png',
        region: const ui.Rect.fromLTWH(0, 0, 10 * 50, 10 * 50),
      );
    });

    test('backdrop layer with clamp blur tile mode', () async {
      final ui.Scene scene = backdropBlurWithTileMode(ui.TileMode.clamp, 10, 50);
      await renderScene(scene);

      await matchGoldenFile(
        'scene_builder_backdrop_filter_blur_clamp_tile_mode.png',
        region: const ui.Rect.fromLTWH(0, 0, 10 * 50, 10 * 50),
      );
    });

    test('backdrop layer with mirror blur tile mode', () async {
      final ui.Scene scene = backdropBlurWithTileMode(ui.TileMode.mirror, 10, 50);
      await renderScene(scene);

      await matchGoldenFile(
        'scene_builder_backdrop_filter_blur_mirror_tile_mode.png',
        region: const ui.Rect.fromLTWH(0, 0, 10 * 50, 10 * 50),
      );
    });

    test('backdrop layer with repeated blur tile mode', () async {
      final ui.Scene scene = backdropBlurWithTileMode(ui.TileMode.repeated, 10, 50);
      await renderScene(scene);

      await matchGoldenFile(
        'scene_builder_backdrop_filter_blur_repeated_tile_mode.png',
        region: const ui.Rect.fromLTWH(0, 0, 10 * 50, 10 * 50),
      );
    });

    test('backdrop layer with decal blur tile mode', () async {
      final ui.Scene scene = backdropBlurWithTileMode(ui.TileMode.decal, 10, 50);
      await renderScene(scene);

      await matchGoldenFile(
        'scene_builder_backdrop_filter_blur_decal_tile_mode.png',
        region: const ui.Rect.fromLTWH(0, 0, 10 * 50, 10 * 50),
      );
    });

    test('push pop balance enforcement is consistent', () async {
      final sceneBuilder = ui.SceneBuilder();
      // Normally pop() must follow a previously non-popped layer push. However,
      // the Flutter engine chooses to be lenient and allows calling pop() with
      // no layers.
      sceneBuilder.pop();

      // Just checking that a scene can be built without crashing after a stray
      // pop() from above.
      sceneBuilder.build();
    });

    test('constructs LayerSceneBuilder and builds LayerScene directly', () {
      final sceneBuilder = ui.SceneBuilder();
      expect(sceneBuilder, isA<LayerSceneBuilder>());

      final ui.OffsetEngineLayer offsetLayer = sceneBuilder.pushOffset(10, 20);
      expect(offsetLayer, isA<OffsetEngineLayer>());
      sceneBuilder.pop();

      final ui.Scene scene = sceneBuilder.build();
      expect(scene, isA<LayerScene>());
      final layerScene = scene as LayerScene;
      expect(layerScene.layerTree.rootLayer.children, <Layer>[offsetLayer as Layer]);
      offsetLayer.dispose();
      scene.dispose();
    });
  });
}

ui.Picture drawPicture(void Function(ui.Canvas) drawCommands) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  drawCommands(canvas);
  return recorder.endRecording();
}

ui.Scene backdropBlurWithTileMode(ui.TileMode? tileMode, double rectSize, int count) {
  final double imgSize = rectSize * count;

  const white = ui.Color(0xFFFFFFFF);
  const purple = ui.Color(0xFFFF00FF);
  const blue = ui.Color(0xFF0000FF);
  const green = ui.Color(0xFF00FF00);
  const yellow = ui.Color(0xFFFFFF00);
  const red = ui.Color(0xFFFF0000);

  final ui.Picture blueGreenGridPicture = drawPicture((ui.Canvas canvas) {
    canvas.drawColor(white, ui.BlendMode.src);
    for (var i = 0; i < count; i++) {
      for (var j = 0; j < count; j++) {
        final rectOdd = (i + j) & 1 == 0;
        final fg = (i < count / 2)
            ? ((j < count / 2) ? green : blue)
            : ((j < count / 2) ? yellow : red);
        canvas.drawRect(
          ui.Rect.fromLTWH(i * rectSize, j * rectSize, rectSize, rectSize),
          ui.Paint()..color = rectOdd ? fg : white,
        );
      }
    }
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, imgSize, 1), ui.Paint()..color = purple);
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, 1, imgSize), ui.Paint()..color = purple);
    canvas.drawRect(ui.Rect.fromLTWH(0, imgSize - 1, imgSize, 1), ui.Paint()..color = purple);
    canvas.drawRect(ui.Rect.fromLTWH(imgSize - 1, 0, 1, imgSize), ui.Paint()..color = purple);
  });

  final sceneBuilder = ui.SceneBuilder();
  // We push a clipRect layer with the SaveLayer behavior so that it creates
  // a layer of predetermined size in which the backdrop filter will apply
  // its filter to show the edge effects on predictable edges.
  sceneBuilder.pushClipRect(
    ui.Rect.fromLTWH(0, 0, imgSize, imgSize),
    clipBehavior: ui.Clip.antiAliasWithSaveLayer,
  );
  sceneBuilder.addPicture(ui.Offset.zero, blueGreenGridPicture);
  sceneBuilder.pushBackdropFilter(ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20, tileMode: tileMode));
  // The following picture prevents the saveLayer in the backdrop filter from
  // being completely ignored on the skwasm backend due to an interaction with
  // SkPictureRecorder eliminating saveLayer entries with no content even if
  // they have a backdrop filter. It draws nothing because the pixels below
  // it are opaque and dstOver is a NOP in that case, but it is unlikely that
  // a recording process would be able to figure that out without extensive
  // analysis between the pictures and layers.
  sceneBuilder.addPicture(
    ui.Offset.zero,
    drawPicture((ui.Canvas canvas) {
      canvas.drawRect(
        ui.Rect.fromLTWH(imgSize * 0.5 - 10, imgSize * 0.5 - 10, 20, 20),
        ui.Paint()
          ..color = purple
          ..blendMode = ui.BlendMode.dstOver,
      );
    }),
  );
  sceneBuilder.pop();
  sceneBuilder.pop();

  return sceneBuilder.build();
}
