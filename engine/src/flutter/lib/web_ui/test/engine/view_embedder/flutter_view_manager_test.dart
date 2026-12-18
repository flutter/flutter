// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';

import '../../common/matchers.dart';

void main() {
  internalBootstrapBrowserTest(() => doTests);
}

Future<void> doTests() async {
  group('FlutterViewManager', () {
    final EnginePlatformDispatcher platformDispatcher = EnginePlatformDispatcher.instance;
    final viewManager = FlutterViewManager(platformDispatcher);

    group('registerView', () {
      test('can register view', () {
        final view = EngineFlutterView(platformDispatcher, createDomElement('div'));
        final int viewId = view.viewId;

        viewManager.registerView(view);

        expect(viewManager[viewId], view);
      });

      test('fails if the same viewId is already registered', () {
        final view = EngineFlutterView(platformDispatcher, createDomElement('div'));

        viewManager.registerView(view);

        expect(() {
          viewManager.registerView(view);
        }, throwsAssertionError);
      });

      test('stores JSOptions that getOptions can retrieve', () {
        final view = EngineFlutterView(platformDispatcher, createDomElement('div'));
        final int viewId = view.viewId;
        final expectedOptions = JsFlutterViewOptions(hostElement: createDomElement('div'));

        viewManager.registerView(view, jsViewOptions: expectedOptions);

        final JsFlutterViewOptions? storedOptions = viewManager.getOptions(viewId);
        expect(storedOptions, expectedOptions);
      });
    });

    group('unregisterView', () {
      test('unregisters a view', () {
        final view = EngineFlutterView(platformDispatcher, createDomElement('div'));
        final int viewId = view.viewId;

        viewManager.registerView(view);
        expect(viewManager[viewId], isNotNull);

        viewManager.unregisterView(viewId);
        expect(viewManager[viewId], isNull);
      });
    });

    group('onViewsChanged', () {
      // Prepares a "timed-out" version of the onViewsChanged Stream so tests
      // can't hang "forever" waiting for this to complete. This stream will close
      // after 100ms of inactivity, regardless of what the test or the code do.
      final Stream<int> onViewCreated = viewManager.onViewCreated.timeout(
        const Duration(milliseconds: 100),
        onTimeout: (EventSink<int> sink) {
          sink.close();
        },
      );

      final Stream<int> onViewDisposed = viewManager.onViewDisposed.timeout(
        const Duration(milliseconds: 100),
        onTimeout: (EventSink<int> sink) {
          sink.close();
        },
      );

      test('on view registered/unregistered - fires event', () async {
        final view = EngineFlutterView(platformDispatcher, createDomElement('div'));
        final int viewId = view.viewId;

        final Future<List<void>> viewCreatedEvents = onViewCreated.toList();
        final Future<List<void>> viewDisposedEvents = onViewDisposed.toList();
        viewManager.registerView(view);
        viewManager.unregisterView(viewId);

        expect(viewCreatedEvents, completes);
        expect(viewDisposedEvents, completes);

        final List<void> createdViewsList = await viewCreatedEvents;
        final List<void> disposedViewsList = await viewCreatedEvents;

        expect(
          createdViewsList,
          listEqual(<int>[viewId]),
          reason: 'Should fire creation event for view',
        );
        expect(
          disposedViewsList,
          listEqual(<int>[viewId]),
          reason: 'Should fire dispose event for view',
        );
      });
    });

    group('findViewForElement', () {
      test('finds view for root and descendant elements', () {
        final DomElement host = createDomElement('div');
        final view = EngineFlutterView(platformDispatcher, host);

        viewManager.registerView(view);

        final DomElement rootElement = view.dom.rootElement;
        final DomElement child1 = createDomElement('div');
        final DomElement child2 = createDomElement('div');
        final DomElement child3 = createDomElement('div');
        rootElement.append(child1);
        rootElement.append(child2);
        child2.append(child3);

        expect(viewManager.findViewForElement(rootElement), view);
        expect(viewManager.findViewForElement(child1), view);
        expect(viewManager.findViewForElement(child2), view);
        expect(viewManager.findViewForElement(child3), view);
      });

      test('returns null for host element', () {
        final DomElement host = createDomElement('div');
        final view = EngineFlutterView(platformDispatcher, host);
        viewManager.registerView(view);

        expect(viewManager.findViewForElement(host), isNull);
      });

      test("returns null for elements that don't belong to any view", () {
        final DomElement host = createDomElement('div');
        final view = EngineFlutterView(platformDispatcher, host);
        viewManager.registerView(view);

        final DomElement disconnectedElement = createDomElement('div');
        final DomElement childOfBody = createDomElement('div');

        domDocument.body!.append(childOfBody);

        expect(viewManager.findViewForElement(disconnectedElement), isNull);
        expect(viewManager.findViewForElement(childOfBody), isNull);
        expect(viewManager.findViewForElement(domDocument.body), isNull);
      });

      test('does not recognize elements from unregistered views', () {
        final DomElement host = createDomElement('div');
        final view = EngineFlutterView(platformDispatcher, host);
        viewManager.registerView(view);

        final DomElement rootElement = view.dom.rootElement;
        final DomElement child1 = createDomElement('div');
        final DomElement child2 = createDomElement('div');
        final DomElement child3 = createDomElement('div');
        rootElement.append(child1);
        rootElement.append(child2);
        child2.append(child3);

        expect(viewManager.findViewForElement(rootElement), view);
        expect(viewManager.findViewForElement(child1), view);
        expect(viewManager.findViewForElement(child2), view);
        expect(viewManager.findViewForElement(child3), view);

        viewManager.unregisterView(view.viewId);

        expect(viewManager.findViewForElement(rootElement), isNull);
        expect(viewManager.findViewForElement(child1), isNull);
        expect(viewManager.findViewForElement(child2), isNull);
        expect(viewManager.findViewForElement(child3), isNull);
      });
    });

    group('safeBlur', () {
      late DomElement host;
      late EngineFlutterView view;
      late DomHTMLInputElement input;
      late IOSTextEditingStrategy iosStrategy;

      setUpAll(() {
        iosStrategy = IOSTextEditingStrategy(textEditing);
        textEditing.debugTextEditingStrategyOverride = iosStrategy;
      });

      setUp(() {
        host = createDomElement('div');
        domDocument.body!.append(host);
        view = EngineFlutterView(platformDispatcher, host);
        viewManager.registerView(view);
        // The view root must be focusable to receive the focus. In an app,
        // ViewFocusBinding sets its tabindex.
        view.dom.rootElement.setAttribute('tabindex', '-1');
        input = createDomHTMLInputElement();
        view.dom.rootElement.append(input);
      });

      tearDown(() {
        textEditing.debugResetPendingTouchTap();
        if (textEditing.isEditing) {
          textEditing.stopEditing();
        }
        viewManager.disposeAndUnregisterView(view.viewId);
        host.remove();
      });

      test('transfers focus to the view root', () async {
        input.focusWithoutScroll();
        expect(domDocument.activeElement, input);

        await viewManager.safeBlur(input);

        expect(domDocument.activeElement, view.dom.rootElement);
      });

      test('keeps focus on an element that was refocused', () async {
        input.focusWithoutScroll();
        input.blur();
        expect(domDocument.activeElement, isNot(input));

        final Future<void> pending = viewManager.safeBlur(input);
        input.focusWithoutScroll();
        await pending;

        expect(domDocument.activeElement, input);
      });

      test('keeps focus when element remains the active text editing element without a new focus event', () async {
        final bool previousIsEditing = textEditing.isEditing;
        final DomHTMLElement? previousDomElement = textEditing.strategy.domElement;
        addTearDown(() {
          textEditing.isEditing = previousIsEditing;
          textEditing.strategy.domElement = previousDomElement;
        });

        input.focusWithoutScroll();
        expect(domDocument.activeElement, input);

        // Element stays focused (no blur / no new DOM focus event), and is
        // re-claimed as the active text editing element before safeBlur runs.
        final Future<void> pending = viewManager.safeBlur(input);
        textEditing.isEditing = true;
        textEditing.strategy.domElement = input;
        await pending;

        expect(domDocument.activeElement, input);
      });

      test(
        'defers safeBlur and safeRemove while a touch-tap text input focus is pending',
        () async {
          platformDispatcher.viewManager.registerView(view);
          addTearDown(() => platformDispatcher.viewManager.unregisterView(view.viewId));

          final DomHTMLInputElement input2 = createDomHTMLInputElement();
          view.dom.rootElement.append(input2);
          addTearDown(() => input2.remove());

          input.focusWithoutScroll();
          expect(domDocument.activeElement, input);

          textEditing.beginPendingTouchTap(view.viewId);
          textEditing.configuration = InputConfiguration(viewId: view.viewId);
          textEditing.isEditing = true;
          iosStrategy.enable(textEditing.configuration!, onChange: (_, _) {}, onAction: (_) {});
          expect(textEditing.hasPendingTapFocus, isTrue);

          // Both safeBlur and safeRemove defer while the next input awaits click.
          await Future.wait(<Future<void>>[
            viewManager.safeBlur(input),
            viewManager.safeRemove(input2),
          ]);
          expect(domDocument.activeElement, input);
          expect(input2.isConnected, isTrue);

          // Once handleViewClick focuses the new element, deferred cleanups
          // flush without stealing focus to the view root.
          final DomHTMLElement newEditingElement = iosStrategy.activeDomElement;
          textEditing.handleViewClick(
            view.viewId,
            createDomMouseEvent('click', <String, Object>{'bubbles': true}),
          );
          expect(domDocument.activeElement, newEditingElement);
          expect(input2.isConnected, isFalse);
        },
      );

      test('flushes deferred safeRemove when pending tap focus is cancelled by disable', () async {
        input.focusWithoutScroll();
        textEditing.beginPendingTouchTap(view.viewId);
        textEditing.configuration = InputConfiguration(viewId: view.viewId);
        textEditing.isEditing = true;
        iosStrategy.enable(textEditing.configuration!, onChange: (_, _) {}, onAction: (_) {});

        await viewManager.safeRemove(input);
        expect(input.isConnected, isTrue);

        textEditing.stopEditing();
        expect(input.isConnected, isFalse);
      });
    });
  });
}
