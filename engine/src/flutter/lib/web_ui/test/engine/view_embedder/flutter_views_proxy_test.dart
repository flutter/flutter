// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui_web/src/ui_web.dart';

import '../../common/matchers.dart';

void main() {
  internalBootstrapBrowserTest(() => doTests);
}

Future<void> doTests() async {
  group('FlutterViewManagerProxy', () {
    final EnginePlatformDispatcher platformDispatcher = EnginePlatformDispatcher.instance;
    final viewManager = FlutterViewManager(platformDispatcher);
    final views = FlutterViewManagerProxy(viewManager: viewManager);

    late EngineFlutterView view;
    late int viewId;
    late DomElement hostElement;

    int registerViewWithOptions(FlutterViewOptions options) {
      viewManager.registerView(view, viewOptions: options);
      return viewId;
    }

    setUp(() {
      hostElement = createDomElement('div');
      view = EngineFlutterView(platformDispatcher, hostElement);
      viewId = view.viewId;
    });

    tearDown(() {
      viewManager.unregisterView(viewId);
    });

    group('getHostElement', () {
      test('null when viewId is unknown', () {
        final JSAny? element = views.getHostElement(33930);
        expect(element, isNull);
      });

      test('can retrieve hostElement for a known view', () {
        final int viewId = registerViewWithOptions(FlutterViewOptions(hostElement: hostElement));

        final JSAny? element = views.getHostElement(viewId);

        expect(element, hostElement);
      });

      test('can retrieve hostElement for an implicit view with default host element', () {
        final EngineFlutterWindow view = EngineFlutterView.implicit(platformDispatcher, null);
        final int viewId = view.viewId;
        viewManager.registerView(view);
        addTearDown(() => viewManager.unregisterView(viewId));

        final JSAny? element = views.getHostElement(viewId);

        expect(element, domDocument.body);
      });

      test('can retrieve hostElement for an implicit view with custom host element', () {
        final EngineFlutterWindow view = EngineFlutterView.implicit(
          platformDispatcher,
          hostElement,
        );
        final int viewId = view.viewId;
        viewManager.registerView(view);
        addTearDown(() => viewManager.unregisterView(viewId));

        final JSAny? element = views.getHostElement(viewId);

        expect(element, hostElement);
      });
    });

    group('getInitialData', () {
      test('null when viewId is unknown', () {
        final Object? element = views.getInitialData(33930);
        expect(element, isNull);
      });

      test('can retrieve initialData for a known view', () {
        final int viewId = registerViewWithOptions(
          FlutterViewOptions(
            hostElement: hostElement,
            initialData: InitialData(
              someInt: 42,
              someString: 'A String',
              decimals: <double>[math.pi, math.e],
            ),
          ),
        );

        final element = views.getInitialData(viewId) as InitialData?;

        expect(element, isNotNull);
        expect(element!.someInt, 42);
        expect(element.someString, 'A String');
        expect(element.decimals, <double>[math.pi, math.e]);
      });
    });

    group('addView and removeView', () {
      setUpAll(() async {
        await initializeEngineServices(
          engineConfiguration: const WebEngineConfiguration(multiViewEnabled: true),
        );
        await initializeEngineUi();
      });

      test('can add and remove a view', () {
        debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: true));
        addTearDown(() => debugOverrideJsConfiguration(null));

        final DomElement host = createDomElement('div');
        final JSAny initialData = <String, Object?>{'key': 'value'}.jsify()!;
        final options = FlutterViewOptions(
          hostElement: host,
          viewConstraints: const FlutterViewConstraints(
            minWidth: 100.0,
            maxWidth: 500.0,
            minHeight: 100.0,
            maxHeight: 500.0,
          ),
          initialData: initialData,
        );
        final int viewId = views.addView(options);
        final EngineFlutterView? registeredView = viewManager[viewId];
        expect(registeredView, isNotNull);
        expect(views.getHostElement(viewId), host);
        expect(views.getInitialData(viewId), initialData);
        expect(
          registeredView!.physicalConstraints,
          const ViewConstraints(
                minWidth: 100.0,
                maxWidth: 500.0,
                minHeight: 100.0,
                maxHeight: 500.0,
              ) *
              registeredView.devicePixelRatio,
        );

        expect(views.removeView(viewId), options);
        expect(viewManager[viewId], isNull);
      });

      test('removeView is a no-op for an unknown viewId', () {
        debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: true));
        addTearDown(() => debugOverrideJsConfiguration(null));

        expect(views.removeView(999999), isNull);
      });

      test('asserts when multiView is not enabled', () {
        debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: false));
        addTearDown(() => debugOverrideJsConfiguration(null));

        final DomElement host = createDomElement('div');
        expect(() => views.addView(FlutterViewOptions(hostElement: host)), throwsAssertionError);
        expect(() => views.removeView(0), throwsAssertionError);
      });

      test('asserts when engine is not initialized', () {
        debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: true));
        debugResetEngineInitializationState();
        addTearDown(() => debugOverrideJsConfiguration(null));

        final DomElement host = createDomElement('div');
        expect(() => views.addView(FlutterViewOptions(hostElement: host)), throwsAssertionError);
      });
    });
  });
}

// The JS-interop definition of the `initialData` object passed to the views of this app.
extension type InitialData._primary(JSObject _) implements JSObject {
  factory InitialData({
    required int someInt,
    required String? someString,
    required List<double> decimals,
  }) => InitialData._(
    someInt: someInt,
    someString: someString,
    decimals: decimals.map((double d) => d.toJS).toList().toJS,
  );
  external factory InitialData._({
    required int someInt,
    required String? someString,
    required JSArray<JSNumber> decimals,
  });

  external int get someInt;
  external String? get someString;

  @JS('decimals')
  external JSArray<JSNumber> get _decimals;
  List<double> get decimals => _decimals.toDart.map((JSNumber e) => e.toDartDouble).toList();
}
