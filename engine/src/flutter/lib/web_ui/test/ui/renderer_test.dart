// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:web_engine_tester/golden_tester.dart';

import '../common/test_initialization.dart';

const ui.Color black = ui.Color(0xFF000000);
const ui.Color red = ui.Color(0xFFFF0000);
const ui.Color green = ui.Color(0xFF00FF00);
const ui.Color blue = ui.Color(0xFF0000FF);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpUnitTests();

  setUp(() {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1.0);
  });

  test('can render into multiple views', () async {
    const rect = ui.Rect.fromLTRB(0, 0, 180, 120);

    final DomElement host1 = createHostElement(rect);
    final view1 = EngineFlutterView(EnginePlatformDispatcher.instance, host1);
    EnginePlatformDispatcher.instance.viewManager.registerView(view1);

    final DomElement host2 = createHostElement(rect);
    final view2 = EngineFlutterView(EnginePlatformDispatcher.instance, host2);
    EnginePlatformDispatcher.instance.viewManager.registerView(view2);

    final DomElement host3 = createHostElement(rect);
    final view3 = EngineFlutterView(EnginePlatformDispatcher.instance, host3);
    EnginePlatformDispatcher.instance.viewManager.registerView(view3);

    await Future.wait([
      renderer.renderScene(paintRect(rect, red), view1, size: view1.physicalSize),
      renderer.renderScene(paintRect(rect, green), view2, size: view2.physicalSize),
      renderer.renderScene(paintRect(rect, blue), view3, size: view3.physicalSize),
    ]);

    await matchGoldenFile(
      'ui_multiview_rects.png',
      region: ui.Rect.fromLTRB(0, 0, rect.width, rect.height * 3),
    );

    EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view1.viewId);
    EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view2.viewId);
    EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view3.viewId);
    host1.remove();
    host2.remove();
    host3.remove();
  });

  group('dumpDebugInfo', () {
    const skwasmLiveObjectCountKeys = <String>{
      'lineBreakBufferCount',
      'unicodePositionBufferCount',
      'lineMetricsCount',
      'textBoxListCount',
      'paragraphBuilderCount',
      'paragraphCount',
      'strutStyleCount',
      'textStyleCount',
      'animatedImageCount',
      'contourMeasureIterCount',
      'contourMeasureCount',
      'dataCount',
      'colorFilterCount',
      'imageFilterCount',
      'maskFilterCount',
      'typefaceCount',
      'fontCollectionCount',
      'imageCount',
      'paintCount',
      'pathCount',
      'pictureCount',
      'pictureRecorderCount',
      'shaderCount',
      'runtimeEffectCount',
      'stringCount',
      'string16Count',
      'surfaceCount',
      'verticesCount',
    };

    final registeredViews = <EngineFlutterView>[];
    final hostElements = <DomElement>[];
    final createdScenes = <ui.Scene>[];

    EngineFlutterView registerTestView(ui.Rect rect) {
      final DomElement host = createHostElement(rect);
      hostElements.add(host);
      final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      EnginePlatformDispatcher.instance.viewManager.registerView(view);
      registeredViews.add(view);
      return view;
    }

    tearDown(() {
      debugDownloadDebugInfoOverride = null;
      for (final view in registeredViews) {
        EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view.viewId);
      }
      registeredViews.clear();
      for (final host in hostElements) {
        host.remove();
      }
      hostElements.clear();
      for (final scene in createdScenes) {
        scene.dispose();
      }
      createdScenes.clear();
    });

    test('dumps sequential scene payloads and skips unrendered views', () async {
      final dumps = <(String, Map<String, dynamic>)>[];
      debugDownloadDebugInfoOverride = (String filePrefix, Map<String, dynamic> json) {
        dumps.add((filePrefix, json));
      };

      const rect = ui.Rect.fromLTRB(0, 0, 100, 100);
      final EngineFlutterView renderedView1 = registerTestView(rect);
      // Registered but never rendered; its ViewRasterizer.dumpDebugInfo() returns null.
      registerTestView(rect);
      final EngineFlutterView renderedView2 = registerTestView(rect);

      // Before rendering any scenes, no flutter-scene* entries are emitted.
      renderer.dumpDebugInfo();
      if (renderer.rendererTag == 'skwasm') {
        expect(dumps.map((entry) => entry.$1), <String>['live_object_counts']);
      } else {
        expect(dumps, isEmpty);
      }
      dumps.clear();

      final ui.Scene scene1 = paintRect(rect, red);
      final ui.Scene scene2 = paintRect(rect, blue);
      createdScenes
        ..add(scene1)
        ..add(scene2);

      await Future.wait(<Future<void>>[
        renderer.renderScene(scene1, renderedView1, size: renderedView1.physicalSize),
        renderer.renderScene(scene2, renderedView2, size: renderedView2.physicalSize),
      ]);

      renderer.dumpDebugInfo();

      if (renderer.rendererTag == 'skwasm') {
        expect(dumps.map((entry) => entry.$1), <String>[
          'live_object_counts',
          'flutter-scene0',
          'flutter-scene1',
        ]);
        final Map<String, dynamic> counts = dumps[0].$2;
        expect(counts.keys.toSet(), skwasmLiveObjectCountKeys);
        expect(counts.values, everyElement(isA<int>()));
        expect(dumps[1].$2['type'], 'root');
        expect(dumps[1].$2['children'], isNotEmpty);
        expect(dumps[2].$2['type'], 'root');
        expect(dumps[2].$2['children'], isNotEmpty);
      } else {
        expect(renderer.rendererTag, 'canvaskit');
        expect(dumps.map((entry) => entry.$1), <String>['flutter-scene0', 'flutter-scene1']);
        expect(dumps[0].$2['type'], 'root');
        expect(dumps[0].$2['children'], isNotEmpty);
        expect(dumps[1].$2['type'], 'root');
        expect(dumps[1].$2['children'], isNotEmpty);
      }
    });
  });
}

DomElement createHostElement(ui.Rect rect) {
  final DomElement host = createDomElement('div');
  host.style
    ..width = '${rect.width}px'
    ..height = '${rect.height}px';
  domDocument.body!.append(host);
  return host;
}

ui.Scene paintRect(ui.Rect rect, ui.Color color) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, rect);

  // Leave some padding.
  rect = rect.deflate(5.0);

  // Draw a black border of 5px thickness.
  canvas.drawRect(
    rect,
    ui.Paint()
      ..color = black
      ..style = ui.PaintingStyle.fill,
  );
  rect = rect.deflate(5.0);

  // Fill the inner rect with the given color.
  canvas.drawRect(
    rect,
    ui.Paint()
      ..color = color
      ..style = ui.PaintingStyle.fill,
  );

  final ui.Picture picture = recorder.endRecording();
  final sb = ui.SceneBuilder();
  sb.pushOffset(0, 0);
  sb.addPicture(ui.Offset.zero, picture);
  return sb.build();
}
