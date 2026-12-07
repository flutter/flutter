// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../../common/test_initialization.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpImplicitView();

  group('PlatformViewManager', () {
    const viewType = 'forTest';
    const viewId = 6;

    late PlatformViewManager contentManager;

    setUp(() {
      contentManager = PlatformViewManager();
    });

    group('knowsViewType', () {
      test('recognizes viewTypes after registering them', () async {
        expect(contentManager.knowsViewType(viewType), isFalse);

        contentManager.registerFactory(viewType, (int id) => createDomHTMLDivElement());

        expect(contentManager.knowsViewType(viewType), isTrue);
      });
    });

    group('knowsViewId', () {
      test('recognizes viewIds after *rendering* them', () async {
        expect(contentManager.knowsViewId(viewId), isFalse);

        contentManager.registerFactory(viewType, (int id) => createDomHTMLDivElement());

        expect(contentManager.knowsViewId(viewId), isFalse);

        contentManager.renderContent(viewType, viewId, null);

        expect(contentManager.knowsViewId(viewId), isTrue);
      });

      test('forgets viewIds after clearing them', () {
        contentManager.registerFactory(viewType, (int id) => createDomHTMLDivElement());
        final DomElement view = contentManager.renderContent(viewType, viewId, null);

        expect(contentManager.knowsViewId(viewId), isTrue);

        contentManager.clearPlatformView(viewId);

        expect(contentManager.knowsViewId(viewId), isFalse);
        expect(view.parentNode, isNull);
      });
    });

    group('clearPlatformView', () {
      late DomElement view;
      late DomElement host;
      late RenderQueue queue;
      late ui.Scene scene;

      setUp(() {
        contentManager.registerFactory(viewType, (int id) => createDomHTMLDivElement());
        view = contentManager.renderContent(viewType, viewId, null);
        host = createDomHTMLDivElement()..append(view);

        final flutterView = EngineFlutterView(
          EnginePlatformDispatcher.instance,
          createDomHTMLDivElement(),
        );
        addTearDown(flutterView.dispose);
        final rasterizer = _FakeViewRasterizer(flutterView);
        renderer.rasterizers[flutterView.viewId] = rasterizer;
        addTearDown(() => renderer.rasterizers.remove(flutterView.viewId));
        queue = rasterizer.queue;
        addTearDown(() {
          queue.current = null;
          queue.next = null;
        });
        scene = ui.SceneBuilder().build();
        addTearDown(scene.dispose);
      });

      RenderRequest request() =>
          (scene: scene, size: const ui.Size(10, 10), completer: Completer<void>(), recorder: null);

      // Finishes the current frame and starts the next one, the same way the
      // render loop does.
      Future<void> finishCurrentFrame() async {
        queue.current!.completer.complete();
        queue.current = queue.next;
        queue.next = null;
        await Future<void>.delayed(Duration.zero);
      }

      test('removes the content from the DOM once pending frames are rendered', () async {
        // Pretend a frame is being rendered, like the frame without the
        // platform view that the framework renders right before disposing it.
        queue.current = request();

        contentManager.clearPlatformView(viewId);

        expect(contentManager.knowsViewId(viewId), isFalse);
        expect(view.parentNode, host);

        await finishCurrentFrame();

        expect(view.parentNode, isNull);
      });

      test('removes the content right away when no frames are pending', () {
        contentManager.clearPlatformView(viewId);

        expect(view.parentNode, isNull);
      });

      test('waits for the frame queued after the one being rendered', () async {
        queue.current = request();
        queue.next = request();

        contentManager.clearPlatformView(viewId);

        await finishCurrentFrame();
        expect(view.parentNode, host);

        await finishCurrentFrame();
        expect(view.parentNode, isNull);
      });

      test('waits for the frame that replaced the queued frame', () async {
        queue.current = request();
        queue.next = request();

        contentManager.clearPlatformView(viewId);

        // A newer frame replaces the queued one, which completes without being
        // rendered, like in `renderScene`.
        final RenderRequest dropped = queue.next!;
        queue.next = request();
        dropped.completer.complete();
        await Future<void>.delayed(Duration.zero);
        expect(view.parentNode, host);

        await finishCurrentFrame();
        expect(view.parentNode, host);

        await finishCurrentFrame();
        expect(view.parentNode, isNull);
      });

      test('removes the content when a pending frame fails to render', () async {
        final RenderRequest pending = request();
        queue.current = pending;

        contentManager.clearPlatformView(viewId);

        pending.completer.completeError(Exception('Rendering failed'));
        queue.current = null;
        await Future<void>.delayed(Duration.zero);

        expect(view.parentNode, isNull);
      });

      test('does not wait for frames requested after the view is cleared', () async {
        queue.current = request();

        contentManager.clearPlatformView(viewId);
        expect(view.parentNode, host);

        // Keep rendering, like during an animation. The view is removed once
        // the frame that was pending when it was cleared is on screen.
        queue.next = request();
        await finishCurrentFrame();

        expect(queue.current, isNotNull);
        expect(view.parentNode, isNull);
      });
    });

    group('registerFactory', () {
      test('does NOT re-register factories', () async {
        contentManager.registerFactory(
          viewType,
          (int id) => createDomHTMLDivElement()..id = 'pass',
        );
        // this should be rejected
        contentManager.registerFactory(
          viewType,
          (int id) => createDomHTMLSpanElement()..id = 'fail',
        );

        final DomElement contents = contentManager.renderContent(viewType, viewId, null);

        expect(contents.querySelector('#pass'), isNotNull);
        expect(
          contents.querySelector('#fail'),
          isNull,
          reason: 'Factories cannot be overridden once registered',
        );
      });
    });

    group('renderContent', () {
      const unregisteredViewType = 'unregisteredForTest';
      const anotherViewType = 'anotherViewType';

      setUp(() {
        contentManager.registerFactory(viewType, (int id) {
          return createDomHTMLDivElement()..setAttribute('data-viewId', '$id');
        });

        contentManager.registerFactory(anotherViewType, (int id) {
          return createDomHTMLDivElement()
            ..setAttribute('data-viewId', '$id')
            ..style.height = 'auto'
            ..style.width = '55%';
        });
      });

      test('refuse to render views for unregistered factories', () async {
        expect(
          () => contentManager.renderContent(unregisteredViewType, viewId, null),
          throwsA(
            const TypeMatcher<AssertionError>().having(
              (AssertionError error) => error.message,
              'assertion message',
              contains(unregisteredViewType),
            ),
          ),
        );
      });

      test('rendered markup contains required attributes', () async {
        final DomElement content = contentManager.renderContent(viewType, viewId, null);
        expect(content.getAttribute('slot'), getPlatformViewSlotName(viewId));
        expect(content.getAttribute('id'), getPlatformViewDomId(viewId));

        final DomElement userContent = content.querySelector('div')!;
        expect(userContent.style.height, '100%');
        expect(userContent.style.width, '100%');
      });

      test('slot property has the same value as createPlatformViewSlot', () async {
        final DomElement content = contentManager.renderContent(viewType, viewId, null);
        final DomElement slot = createPlatformViewSlot(viewId);
        final DomElement innerSlot = slot.querySelector('slot')!;

        expect(
          content.getAttribute('slot'),
          innerSlot.getAttribute('name'),
          reason: 'The slot attribute of the rendered content must match the name attribute of the SLOT of a given viewId',
        );
      });

      test(
        'do not modify style.height / style.width if passed by the user (anotherViewType)',
        () async {
          final DomElement content = contentManager.renderContent(anotherViewType, viewId, null);
          final DomElement userContent = content.querySelector('div')!;
          expect(userContent.style.height, 'auto');
          expect(userContent.style.width, '55%');
        },
      );

      test('returns cached instances of already-rendered content', () async {
        final DomElement firstRender = contentManager.renderContent(viewType, viewId, null);
        final DomElement anotherRender = contentManager.renderContent(viewType, viewId, null);

        expect(firstRender, same(anotherRender));
      });
    });

    group('getViewById', () {
      test('finds created views', () async {
        final views1 = <int, DomElement>{
          1: createDomHTMLDivElement(),
          2: createDomHTMLDivElement(),
          5: createDomHTMLDivElement(),
        };
        final views2 = <int, DomElement>{
          3: createDomHTMLDivElement(),
          4: createDomHTMLDivElement(),
        };

        contentManager.registerFactory('forTest1', (int id) => views1[id]!);
        contentManager.registerFactory('forTest2', (int id) => views2[id]!);

        // Render all 5 views.
        for (final int id in views1.keys) {
          contentManager.renderContent('forTest1', id, null);
        }
        for (final int id in views2.keys) {
          contentManager.renderContent('forTest2', id, null);
        }

        // Check all 5 views.
        for (final int id in views1.keys) {
          expect(contentManager.getViewById(id), views1[id]);
        }
        for (final int id in views2.keys) {
          expect(contentManager.getViewById(id), views2[id]);
        }

        // Throws for unknown viewId.
        expect(() {
          contentManager.getViewById(99);
        }, throwsA(isA<AssertionError>()));
      });

      test('throws if view has been cleared', () {
        final DomHTMLDivElement view = createDomHTMLDivElement();
        contentManager.registerFactory(viewType, (int id) => view);

        // Throws before viewId is rendered.
        expect(() {
          contentManager.getViewById(viewId);
        }, throwsA(isA<AssertionError>()));

        contentManager.renderContent(viewType, viewId, null);
        // Succeeds after viewId is rendered.
        expect(contentManager.getViewById(viewId), view);

        contentManager.clearPlatformView(viewId);
        // Throws after viewId is cleared.
        expect(() {
          contentManager.getViewById(viewId);
        }, throwsA(isA<AssertionError>()));
      });
    });

    test('default factories', () {
      final DomElement content0 = contentManager.renderContent(
        ui_web.PlatformViewRegistry.defaultVisibleViewType,
        viewId,
        <dynamic, dynamic>{'tagName': 'table'},
      );
      expect(contentManager.getViewById(viewId), content0.querySelector('table'));
      expect(contentManager.isVisible(viewId), isTrue);
      expect(contentManager.isInvisible(viewId), isFalse);

      final DomElement content1 = contentManager.renderContent(
        ui_web.PlatformViewRegistry.defaultInvisibleViewType,
        viewId + 1,
        <dynamic, dynamic>{'tagName': 'script'},
      );
      expect(contentManager.getViewById(viewId + 1), content1.querySelector('script'));
      expect(contentManager.isVisible(viewId + 1), isFalse);
      expect(contentManager.isInvisible(viewId + 1), isTrue);

      final DomElement content2 = contentManager.renderContent(
        ui_web.PlatformViewRegistry.defaultVisibleViewType,
        viewId + 2,
        <dynamic, dynamic>{'tagName': 'p'},
      );
      expect(contentManager.getViewById(viewId + 2), content2.querySelector('p'));
      expect(contentManager.isVisible(viewId + 2), isTrue);
      expect(contentManager.isInvisible(viewId + 2), isFalse);
    });

    group('updatePlatformViewAccessibility', () {
      setUp(() {
        contentManager.registerFactory(viewType, (int id) => createDomHTMLDivElement());
      });

      test('sets aria-hidden attribute by default when rendering', () {
        final DomElement wrapper = contentManager.renderContent(viewType, viewId, null);

        expect(
          wrapper.getAttribute('aria-hidden'),
          'true',
          reason: 'Platform views should be aria-hidden by default for ExcludeSemantics support',
        );
      });

      test('hides platform view from accessibility when isHidden is true', () {
        final DomElement wrapper = contentManager.renderContent(viewType, viewId, null);

        wrapper.removeAttribute('aria-hidden');
        expect(wrapper.hasAttribute('aria-hidden'), isFalse);

        contentManager.updatePlatformViewAccessibility(viewId, true);

        expect(
          wrapper.getAttribute('aria-hidden'),
          'true',
          reason: 'aria-hidden should be set to true when isHidden is true',
        );
      });

      test('makes platform view accessible when isHidden is false', () {
        final DomElement wrapper = contentManager.renderContent(viewType, viewId, null);

        expect(
          wrapper.getAttribute('aria-hidden'),
          'true',
          reason: 'Platform view should start with aria-hidden=true',
        );

        contentManager.updatePlatformViewAccessibility(viewId, false);

        expect(
          wrapper.hasAttribute('aria-hidden'),
          isFalse,
          reason: 'aria-hidden should be removed when isHidden is false',
        );
      });

      test('handles toggle between hidden and accessible states', () {
        final DomElement wrapper = contentManager.renderContent(viewType, viewId, null);

        contentManager.updatePlatformViewAccessibility(viewId, false);
        expect(wrapper.hasAttribute('aria-hidden'), isFalse);

        contentManager.updatePlatformViewAccessibility(viewId, true);
        expect(wrapper.getAttribute('aria-hidden'), 'true');

        contentManager.updatePlatformViewAccessibility(viewId, false);
        expect(wrapper.hasAttribute('aria-hidden'), isFalse);
      });

      test('does nothing when viewId does not exist', () {
        expect(() => contentManager.updatePlatformViewAccessibility(999, true), returnsNormally);
        expect(() => contentManager.updatePlatformViewAccessibility(999, false), returnsNormally);
      });
    });
  });
}

class _FakeViewRasterizer extends ViewRasterizer {
  _FakeViewRasterizer(super.view);

  @override
  DisplayCanvasFactory<DisplayCanvas> get displayFactory => throw UnimplementedError();

  @override
  Future<void> prepareToDraw() async {}

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) async {}
}
