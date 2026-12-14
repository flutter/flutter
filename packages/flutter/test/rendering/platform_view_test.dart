// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'rendering_tester.dart';

void main() {
  final TestRenderingFlutterBinding binding = TestRenderingFlutterBinding.ensureInitialized();

  tearDown(() {
    // Lay out a dummy RenderBox to make sure that anything that was laid out
    // during the test gets detached.
    final RenderBox emptyRenderBox = RenderCustomPaint(painter: _EmptyPainter());
    layout(emptyRenderBox);
  });

  group('PlatformViewRenderBox', () {
    late FakePlatformViewController fakePlatformViewController;
    late PlatformViewRenderBox platformViewRenderBox;
    setUp(() {
      fakePlatformViewController = FakePlatformViewController(0);
      platformViewRenderBox = PlatformViewRenderBox(
        controller: fakePlatformViewController,
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
          Factory<VerticalDragGestureRecognizer>(() {
            return VerticalDragGestureRecognizer();
          }),
        },
      );
    });

    test('layout should size to max constraint', () {
      layout(platformViewRenderBox);
      platformViewRenderBox.layout(
        const BoxConstraints(minWidth: 50, minHeight: 50, maxWidth: 100, maxHeight: 100),
      );
      expect(platformViewRenderBox.size, const Size(100, 100));
    });

    test('send semantics update if id is changed', () {
      final tree = RenderConstrainedBox(
        additionalConstraints: const BoxConstraints.tightFor(height: 20.0, width: 20.0),
        child: platformViewRenderBox,
      );
      var semanticsUpdateCount = 0;
      final SemanticsHandle semanticsHandle = TestRenderingFlutterBinding.instance
          .ensureSemantics();
      TestRenderingFlutterBinding.instance.pipelineOwner.semanticsOwner!.addListener(() {
        ++semanticsUpdateCount;
      });
      layout(tree, phase: EnginePhase.flushSemantics);
      // Initial semantics update
      expect(semanticsUpdateCount, 1);

      semanticsUpdateCount = 0;

      // Request semantics update even though nothing changed.
      platformViewRenderBox.markNeedsSemanticsUpdate();
      pumpFrame(phase: EnginePhase.flushSemantics);
      expect(semanticsUpdateCount, 0);

      semanticsUpdateCount = 0;

      final updatedFakePlatformViewController = FakePlatformViewController(10);
      platformViewRenderBox.controller = updatedFakePlatformViewController;
      pumpFrame(phase: EnginePhase.flushSemantics);
      // Update id should update the semantics.
      expect(semanticsUpdateCount, 1);

      semanticsHandle.dispose();
    });

    test('mouse hover events are dispatched via PlatformViewController.dispatchPointerEvent', () {
      layout(platformViewRenderBox);
      pumpFrame(phase: EnginePhase.flushSemantics);

      RendererBinding.instance.platformDispatcher.onPointerDataPacket!(
        ui.PointerDataPacket(
          data: <ui.PointerData>[
            _pointerData(ui.PointerChange.add, Offset.zero),
            _pointerData(ui.PointerChange.hover, const Offset(10, 10)),
            _pointerData(ui.PointerChange.remove, const Offset(10, 10)),
          ],
        ),
      );

      expect(fakePlatformViewController.dispatchedPointerEvents, isNotEmpty);
    });

    test('touch hover events are dispatched via PlatformViewController.dispatchPointerEvent', () {
      layout(platformViewRenderBox);
      pumpFrame(phase: EnginePhase.flushSemantics);

      RendererBinding.instance.platformDispatcher.onPointerDataPacket!(
        ui.PointerDataPacket(
          data: <ui.PointerData>[
            _pointerData(ui.PointerChange.add, Offset.zero),
            _pointerData(ui.PointerChange.hover, const Offset(10, 10)),
            _pointerData(ui.PointerChange.remove, const Offset(10, 10)),
          ],
        ),
      );

      expect(fakePlatformViewController.dispatchedPointerEvents, isNotEmpty);
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/69431
  test('multi-finger touch test', () {
    final viewsController = FakeAndroidPlatformViewsController();
    viewsController.registerViewType('webview');
    final AndroidViewController viewController = PlatformViewsService.initAndroidView(
      id: 0,
      viewType: 'webview',
      layoutDirection: TextDirection.rtl,
    );
    final platformViewRenderBox = PlatformViewRenderBox(
      controller: viewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<VerticalDragGestureRecognizer>(() => VerticalDragGestureRecognizer()),
      },
    );
    layout(platformViewRenderBox);
    pumpFrame(phase: EnginePhase.flushSemantics);

    viewController.pointTransformer = (Offset offset) =>
        platformViewRenderBox.globalToLocal(offset);

    FakeAsync().run((FakeAsync async) {
      // Put one pointer down.
      RendererBinding.instance.platformDispatcher.onPointerDataPacket!(
        ui.PointerDataPacket(
          data: <ui.PointerData>[
            _pointerData(
              ui.PointerChange.add,
              Offset.zero,
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.down,
              const Offset(10, 10),
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.remove,
              const Offset(10, 10),
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
          ],
        ),
      );
      async.flushMicrotasks();

      // Put another pointer down and then cancel it.
      RendererBinding.instance.platformDispatcher.onPointerDataPacket!(
        ui.PointerDataPacket(
          data: <ui.PointerData>[
            _pointerData(
              ui.PointerChange.add,
              Offset.zero,
              pointer: 2,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.down,
              const Offset(20, 10),
              pointer: 2,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.cancel,
              const Offset(20, 10),
              pointer: 2,
              kind: PointerDeviceKind.touch,
            ),
          ],
        ),
      );
      async.flushMicrotasks();

      // The first pointer can still moving without crashing.
      RendererBinding.instance.platformDispatcher.onPointerDataPacket!(
        ui.PointerDataPacket(
          data: <ui.PointerData>[
            _pointerData(
              ui.PointerChange.add,
              Offset.zero,
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.move,
              const Offset(10, 10),
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
            _pointerData(
              ui.PointerChange.remove,
              const Offset(10, 10),
              pointer: 1,
              kind: PointerDeviceKind.touch,
            ),
          ],
        ),
      );
      async.flushMicrotasks();
    });

    // Passes if no crashes.
  });

  test('created callback is reset when controller is changed', () {
    final viewsController = FakeAndroidPlatformViewsController();
    viewsController.registerViewType('webview');
    final AndroidViewController firstController = PlatformViewsService.initAndroidView(
      id: 0,
      viewType: 'webview',
      layoutDirection: TextDirection.rtl,
    );
    final renderBox = RenderAndroidView(
      viewController: firstController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    layout(renderBox);
    pumpFrame(phase: EnginePhase.flushSemantics);

    expect(firstController.createdCallbacks, isNotEmpty);
    expect(firstController.createdCallbacks.length, 1);

    final AndroidViewController secondController = PlatformViewsService.initAndroidView(
      id: 0,
      viewType: 'webview',
      layoutDirection: TextDirection.rtl,
    );
    // Reset controller.
    renderBox.controller = secondController;

    expect(firstController.createdCallbacks, isEmpty);
    expect(secondController.createdCallbacks, isNotEmpty);
    expect(secondController.createdCallbacks.length, 1);
  });

  test('render object changed its visual appearance after texture is created', () {
    FakeAsync().run((FakeAsync async) {
      final AndroidViewController viewController = PlatformViewsService.initAndroidView(
        id: 0,
        viewType: 'webview',
        layoutDirection: TextDirection.rtl,
      );
      final renderBox = RenderAndroidView(
        viewController: viewController,
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
      );

      final viewCreation = Completer<void>();
      const channel = MethodChannel('flutter/platform_views');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall methodCall,
      ) async {
        assert(methodCall.method == 'create', 'Unexpected method call');
        await viewCreation.future;
        return /*textureId=*/ 0;
      });

      layout(renderBox);
      pumpFrame(phase: EnginePhase.paint);

      expect(renderBox.debugLayer, isNotNull);
      expect(renderBox.debugLayer!.hasChildren, isFalse);
      expect(viewController.isCreated, isFalse);
      expect(renderBox.debugNeedsPaint, isFalse);

      viewCreation.complete();
      async.flushMicrotasks();

      expect(viewController.isCreated, isTrue);
      expect(renderBox.debugNeedsPaint, isTrue);
      expect(renderBox.debugLayer!.hasChildren, isFalse);

      pumpFrame(phase: EnginePhase.paint);
      expect(renderBox.debugLayer!.hasChildren, isTrue);
      expect(renderBox.debugLayer!.firstChild, isA<TextureLayer>());
    });
  });

  test('RenderAndroidView marks RenderView for compositing without scheduling a frame when a texture frame is available', () async {
    final renderBox = RenderAndroidView(
      viewController: FakeAndroidViewController(0),
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    await _layoutAndPaintRenderAndroidView(renderBox);

    binding.handleTextureFrameAvailable(0);

    expect(renderBox.debugNeedsPaint, isFalse);
    expect(binding.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('RenderAndroidView ignores frames for other textures', () async {
    final renderBox = RenderAndroidView(
      viewController: FakeAndroidViewController(0),
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    await _layoutAndPaintRenderAndroidView(renderBox);

    binding.handleTextureFrameAvailable(1);

    expect(renderBox.debugNeedsPaint, isFalse);
    expect(binding.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('RenderAndroidView unregisters texture frame callback on detach', () async {
    final renderBox = RenderAndroidView(
      viewController: FakeAndroidViewController(0),
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    await _layoutAndPaintRenderAndroidView(renderBox);

    layout(RenderCustomPaint(painter: _EmptyPainter()), phase: EnginePhase.composite);
    // Run through EnginePhase.composite so RenderView.compositeFrame() clears
    // needsCompositeFrame, and use pumpCompleteFrame() so handleBeginFrame/handleDrawFrame
    // clears binding.hasScheduledFrame.
    binding.phase = EnginePhase.composite;
    binding.pumpCompleteFrame();
    expect(renderBox.attached, isFalse);
    expect(binding.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(0);

    expect(renderBox.debugNeedsPaint, isFalse);
    expect(binding.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('RenderAndroidView ignores texture frames when view composition is required', () async {
    final renderBox = RenderAndroidView(
      viewController: FakeAndroidViewController(0, requiresViewComposition: true, textureId: null),
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    await _layoutAndPaintRenderAndroidView(renderBox);

    binding.handleTextureFrameAvailable(0);

    expect(renderBox.debugNeedsPaint, isFalse);
    expect(binding.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('markNeedsPaint does not get called on a disposed RO', () async {
    FakeAsync().run((FakeAsync async) {
      final AndroidViewController viewController = PlatformViewsService.initAndroidView(
        id: 0,
        viewType: 'webview',
        layoutDirection: TextDirection.rtl,
      );
      final renderBox = RenderAndroidView(
        viewController: viewController,
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
      );

      final viewCreation = Completer<void>();
      const channel = MethodChannel('flutter/platform_views');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall methodCall,
      ) async {
        assert(methodCall.method == 'create', 'Unexpected method call');
        await viewCreation.future;
        return /*textureId=*/ 0;
      });

      layout(renderBox);
      pumpFrame(phase: EnginePhase.paint);

      expect(renderBox.debugLayer, isNotNull);
      expect(renderBox.debugLayer!.hasChildren, isFalse);
      expect(viewController.isCreated, isFalse);
      expect(renderBox.debugNeedsPaint, isFalse);

      renderBox.dispose();
      viewCreation.complete();
      async.flushMicrotasks();

      expect(viewController.isCreated, isTrue);
      expect(renderBox.debugNeedsPaint, isFalse);
      expect(renderBox.debugLayer, isNull);

      pumpFrame(phase: EnginePhase.paint);
      expect(renderBox.debugLayer, isNull);
    });
  });

  // Regression test for https://github.com/flutter/flutter/issues/190833.
  test('RenderAndroidView does not set the platform view offset when not laid out', () {
    final viewController = FakeAndroidViewController(0);
    final renderBox = RenderAndroidView(
      viewController: viewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    // Attached but not laid out, the state the render box is in when the
    // platform view is mounted while a route transition is still in flight.
    renderBox.attach(TestRenderingFlutterBinding.instance.pipelineOwner);
    expect(renderBox.debugNeedsLayout, isTrue);

    binding.pumpCompleteFrame();

    // The post frame callback ran and left the platform view alone, because
    // the render box has no position on screen to report yet.
    expect(viewController.offsets, isEmpty);

    renderBox.detach();
    layout(renderBox);
    binding.pumpCompleteFrame();

    expect(viewController.offsets, <Offset>[Offset.zero]);

    renderBox.dispose();
  });

  // Regression test for https://github.com/flutter/flutter/issues/190833.
  test('RenderAndroidView does not size the platform view when not laid out', () async {
    final renderBox = RenderAndroidView(
      viewController: FakeAndroidViewController(0),
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );
    // Attached but not laid out, the state the render box is in when the
    // platform view is mounted while a route transition is still in flight.
    renderBox.attach(TestRenderingFlutterBinding.instance.pipelineOwner);
    expect(renderBox.debugNeedsLayout, isTrue);

    final viewController = FakeAndroidViewController(1);
    renderBox.controller = viewController;
    // The setter does not await the future it starts, so let it complete here.
    await null;

    // Swapping the controller left the platform view unsized, because the
    // render box has no size to give it yet.
    expect(viewController.sizes, isEmpty);

    renderBox.detach();
    layout(renderBox);

    // performResize does the initial sizing once there is a size to send.
    expect(viewController.sizes, <Size>[const Size(800, 600)]);

    renderBox.dispose();
  });

  test('markNeedsPaint does not get called when setting the same viewController', () {
    FakeAsync().run((FakeAsync async) {
      final viewCreation = Completer<void>();
      const channel = MethodChannel('flutter/platform_views');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall methodCall,
      ) async {
        assert(methodCall.method == 'create', 'Unexpected method call');
        await viewCreation.future;
        return /*textureId=*/ 0;
      });

      var futureCallbackRan = false;

      PlatformViewsService.initUiKitView(
        id: 0,
        viewType: 'webview',
        layoutDirection: TextDirection.ltr,
      ).then((UiKitViewController viewController) {
        final renderBox = RenderUiKitView(
          viewController: viewController,
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
        );

        layout(renderBox);
        pumpFrame(phase: EnginePhase.paint);
        expect(renderBox.debugNeedsPaint, isFalse);

        renderBox.viewController = viewController;

        expect(renderBox.debugNeedsPaint, isFalse);

        futureCallbackRan = true;
      });

      viewCreation.complete();
      async.flushMicrotasks();
      expect(futureCallbackRan, true);
    });
  });

  group('RenderDarwinPlatformView', () {
    const channel = MethodChannel('flutter/platform_views');
    late int gestureRejections;
    late Completer<void> viewCreation;

    setUp(() {
      gestureRejections = 0;
      viewCreation = Completer<void>();

      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall methodCall,
      ) async {
        switch (methodCall.method) {
          case 'create':
            await viewCreation.future;
          case 'rejectGesture':
            gestureRejections++;
          default:
            throw UnsupportedError('Unexpected method call ${methodCall.method}.');
        }
        return /*textureId=*/ 0;
      });
    });

    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    // Regression test for https://github.com/flutter/flutter/issues/83481.
    test('RenderUiKitView does not handle pointer events when not laid out', () async {
      await FakeAsync().run((FakeAsync async) {
        PlatformViewsService.initUiKitView(
          id: 0,
          viewType: 'webview',
          layoutDirection: TextDirection.ltr,
        ).then((UiKitViewController viewController) {
          final renderBox = RenderUiKitView(
            viewController: viewController,
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
          );
          renderBox.attach(TestRenderingFlutterBinding.instance.pipelineOwner);

          expect(renderBox.debugNeedsLayout, isTrue);
          expect(gestureRejections, 0);

          const event = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event);

          // Didn't receive the gesture because the RenderBox is not laid out,
          // even though it's attached.
          expect(gestureRejections, 0);

          renderBox.detach();
        });

        viewCreation.complete();
        async.flushMicrotasks();
      });
    });

    test('RenderUiKitView handles pointer events when laid out', () async {
      await FakeAsync().run((FakeAsync async) {
        PlatformViewsService.initUiKitView(
          id: 0,
          viewType: 'webview',
          layoutDirection: TextDirection.ltr,
        ).then((UiKitViewController viewController) {
          final renderBox = RenderUiKitView(
            viewController: viewController,
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
          );

          expect(renderBox.debugNeedsLayout, isTrue);
          expect(gestureRejections, 0);

          const event = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event);

          // Didn't receive the gesture because the RenderBox is not laid out.
          expect(gestureRejections, 0);

          layout(renderBox);
          pumpFrame(phase: EnginePhase.flushSemantics);
          expect(renderBox.debugNeedsLayout, isFalse);

          const event2 = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event2);

          // Now that the RenderBox is laid out, received the gesture.
          expect(gestureRejections, 1);
        });

        viewCreation.complete();
        async.flushMicrotasks();
      });
    });

    // Regression test for https://github.com/flutter/flutter/issues/83481.
    test('RenderAppKitView does not handle pointer events when not laid out', () async {
      await FakeAsync().run((FakeAsync async) {
        PlatformViewsService.initAppKitView(
          id: 0,
          viewType: 'webview',
          layoutDirection: TextDirection.ltr,
        ).then((AppKitViewController viewController) {
          final renderBox = RenderAppKitView(
            viewController: viewController,
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
          );
          renderBox.attach(TestRenderingFlutterBinding.instance.pipelineOwner);

          expect(renderBox.debugNeedsLayout, isTrue);
          expect(gestureRejections, 0);

          const event = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event);

          // Didn't receive the gesture because the RenderBox is not laid out.
          expect(gestureRejections, 0);

          renderBox.detach();
        });

        viewCreation.complete();
        async.flushMicrotasks();
      });
    });

    // Regression test for https://github.com/flutter/flutter/issues/83481.
    test('RenderAppKitView handles pointer events when laid out', () async {
      await FakeAsync().run((FakeAsync async) {
        PlatformViewsService.initAppKitView(
          id: 0,
          viewType: 'webview',
          layoutDirection: TextDirection.ltr,
        ).then((AppKitViewController viewController) {
          final renderBox = RenderAppKitView(
            viewController: viewController,
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
          );

          expect(renderBox.debugNeedsLayout, isTrue);
          expect(gestureRejections, 0);

          const event = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event);

          // Didn't receive the gesture because the RenderBox is not laid out.
          expect(gestureRejections, 0);

          layout(renderBox);
          pumpFrame(phase: EnginePhase.flushSemantics);
          expect(renderBox.debugNeedsLayout, isFalse);

          const event2 = PointerDownEvent(position: Offset(10, 10));
          GestureBinding.instance.pointerRouter.route(event2);

          // Now that the RenderBox is laid out, received the gesture.
          expect(gestureRejections, 1);
        });

        viewCreation.complete();
        async.flushMicrotasks();
      });
    });
  });

  test('PlatformViewRenderBox has transparent hitTestBehavior in semantics', () {
    final controller = FakePlatformViewController(0);
    final renderBox = PlatformViewRenderBox(
      controller: controller,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{},
    );

    final config = SemanticsConfiguration();
    renderBox.describeSemanticsConfiguration(config);

    expect(config.hitTestBehavior, ui.SemanticsHitTestBehavior.transparent);
    expect(config.isSemanticBoundary, true);
    expect(config.platformViewId, 0);
  });

  test('rejectGesture invokes rejectGesture on the controller', () {
    final viewController = FakePlatformViewController(0);
    final renderBox = PlatformViewRenderBox(
      controller: viewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<VerticalDragGestureRecognizer>(() => VerticalDragGestureRecognizer()),
      },
    );
    layout(renderBox);

    expect(viewController.rejectGestureCount, 0);

    // Compete in the arena: add a pointer down, then resolve the arena with rejection.
    renderBox.handleEvent(
      const PointerDownEvent(pointer: 1, position: Offset(10, 10), embedderId: 12345),
      BoxHitTestEntry(renderBox, const Offset(10, 10)),
    );

    // Close and reject the gesture for this pointer by having another member win.
    final GestureArenaEntry entry = GestureBinding.instance.gestureArena.add(
      1,
      _WinningGestureArenaMember(),
    );
    GestureBinding.instance.gestureArena.close(1);
    entry.resolve(GestureDisposition.accepted);

    expect(viewController.rejectGestureCount, 1);
    expect(viewController.lastRejectGestureId, 12345);
  });

  test('rejectGesture passes pointer embedderId to rejectGesture', () {
    final viewController = FakePlatformViewController(0);
    final renderBox = PlatformViewRenderBox(
      controller: viewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<VerticalDragGestureRecognizer>(() => VerticalDragGestureRecognizer()),
      },
    );
    layout(renderBox);

    // Finger 1 down with embedderId 101.
    renderBox.handleEvent(
      const PointerDownEvent(pointer: 1, position: Offset(10, 10), embedderId: 101),
      BoxHitTestEntry(renderBox, const Offset(10, 10)),
    );

    // Finger 1 wins the gesture arena (accepted).
    GestureBinding.instance.gestureArena.close(1);
    GestureBinding.instance.gestureArena.sweep(1);

    // Finger 2 down with embedderId 102 while Finger 1 is still down.
    renderBox.handleEvent(
      const PointerDownEvent(pointer: 2, position: Offset(20, 20), embedderId: 102),
      BoxHitTestEntry(renderBox, const Offset(20, 20)),
    );

    // Finger 2 is rejected by the arena (e.g. Flutter scroll wins).
    final GestureArenaEntry entry = GestureBinding.instance.gestureArena.add(
      2,
      _WinningGestureArenaMember(),
    );
    GestureBinding.instance.gestureArena.close(2);
    entry.resolve(GestureDisposition.accepted);

    // The rejectGesture call passes the pointer's embedderId (102), which the
    // platform embedder resolves to the native stream's downTime via MotionEventTracker.
    expect(viewController.rejectGestureCount, 1);
    expect(viewController.lastRejectGestureId, 102);
  });

  test('rejectGesture does not invoke controller when embedderId is 0', () {
    final viewController = FakePlatformViewController(0);
    final renderBox = PlatformViewRenderBox(
      controller: viewController,
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<VerticalDragGestureRecognizer>(() => VerticalDragGestureRecognizer()),
      },
    );
    layout(renderBox);

    // Compete in the arena: pointer down with default embedderId (0).
    renderBox.handleEvent(
      const PointerDownEvent(pointer: 1, position: Offset(10, 10)),
      BoxHitTestEntry(renderBox, const Offset(10, 10)),
    );

    // Reject gesture for this pointer.
    final GestureArenaEntry entry = GestureBinding.instance.gestureArena.add(
      1,
      _WinningGestureArenaMember(),
    );
    GestureBinding.instance.gestureArena.close(1);
    entry.resolve(GestureDisposition.accepted);

    expect(viewController.rejectGestureCount, 0);
  });
}

class _WinningGestureArenaMember extends GestureArenaMember {
  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {}
}

ui.PointerData _pointerData(
  ui.PointerChange change,
  Offset logicalPosition, {
  int device = 0,
  PointerDeviceKind kind = PointerDeviceKind.mouse,
  int pointer = 0,
}) {
  final double devicePixelRatio =
      RendererBinding.instance.platformDispatcher.implicitView!.devicePixelRatio;
  return ui.PointerData(
    pointerIdentifier: pointer,
    embedderId: pointer,
    change: change,
    physicalX: logicalPosition.dx * devicePixelRatio,
    physicalY: logicalPosition.dy * devicePixelRatio,
    kind: kind,
    device: device,
  );
}

Future<void> _layoutAndPaintRenderAndroidView(RenderAndroidView renderBox) async {
  layout(renderBox, phase: EnginePhase.composite);
  await null;
  final TestRenderingFlutterBinding binding = TestRenderingFlutterBinding.instance;
  // Explicitly set phase to EnginePhase.composite so drawFrame() runs
  // RenderView.compositeFrame() and clears needsCompositeFrame.
  // Use pumpCompleteFrame() so handleBeginFrame/handleDrawFrame are called and
  // clear hasScheduledFrame.
  binding.phase = EnginePhase.composite;
  binding.pumpCompleteFrame();
  expect(renderBox.debugNeedsPaint, isFalse);
  expect(binding.renderView.needsCompositeFrame, isFalse);
  expect(binding.hasScheduledFrame, isFalse);
}

class _EmptyPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x00000000);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
