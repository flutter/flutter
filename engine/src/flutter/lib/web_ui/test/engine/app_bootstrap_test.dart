// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui_web/src/ui_web.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  var callOrder = 1;
  var initCalled = 0;
  var runCalled = 0;

  setUp(() {
    callOrder = 1;
    initCalled = 0;
    runCalled = 0;
  });

  Future<void> mockInit([WebEngineConfiguration? config]) async {
    FlutterConfiguration.setUserConfiguration(config);
    addTearDown(debugResetConfiguration);
    initCalled = callOrder++;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }

  Future<void> mockRunApp() async {
    runCalled = callOrder++;
  }

  test('autoStart() immediately calls init and run', () async {
    final bootstrap = AppBootstrap(initializeEngine: mockInit, runApp: mockRunApp);

    await bootstrap.autoStart();

    expect(initCalled, 1, reason: 'initEngine should be called first.');
    expect(runCalled, 2, reason: 'runApp should be called after init.');
  });

  test('engineInitializer autoStart() does the same as Dart autoStart()', () async {
    final bootstrap = AppBootstrap(initializeEngine: mockInit, runApp: mockRunApp);

    final FlutterEngineInitializer engineInitializer = bootstrap.prepareEngineInitializer();

    expect(engineInitializer, isNotNull);

    await engineInitializer.autoStart();

    expect(initCalled, 1, reason: 'initEngine should be called first.');
    expect(runCalled, 2, reason: 'runApp should be called after init.');
  });

  test('engineInitializer initEngine() calls init and returns an appRunner', () async {
    final bootstrap = AppBootstrap(initializeEngine: mockInit, runApp: mockRunApp);

    final FlutterEngineInitializer engineInitializer = bootstrap.prepareEngineInitializer();

    await engineInitializer.initializeEngine();

    expect(initCalled, 1, reason: 'initEngine should have been called.');
    expect(runCalled, 0, reason: 'runApp should not have been called.');
  });

  test('appRunner runApp() calls run and returns a FlutterApp', () async {
    final bootstrap = AppBootstrap(initializeEngine: mockInit, runApp: mockRunApp);

    final FlutterEngineInitializer engineInitializer = bootstrap.prepareEngineInitializer();

    final FlutterAppRunner appInitializer = await engineInitializer.initializeEngine();
    await appInitializer.runApp();

    expect(initCalled, 1, reason: 'initEngine should have been called.');
    expect(runCalled, 2, reason: 'runApp should have been called.');
  });

  group('FlutterApp', () {
    test('addView/removeView respectively adds/removes view', () async {
      final bootstrap = AppBootstrap(initializeEngine: mockInit, runApp: mockRunApp);

      final FlutterEngineInitializer engineInitializer = bootstrap.prepareEngineInitializer();

      final initialData = <String, Object?>{'key': 'value'}.jsify()! as JSObject;
      final FlutterAppRunner appInitializer = await engineInitializer.initializeEngine(
        JsFlutterConfiguration(multiViewEnabled: true),
      );
      final FlutterApp app = await appInitializer.runApp();
      final int viewId = app.addView(
        JsFlutterViewOptions(
          hostElement: createDomElement('div'),
          viewConstraints: JsViewConstraints(
            minWidth: 100.0,
            maxWidth: 500.0,
            minHeight: 150.0,
            maxHeight: 600.0,
          ),
          initialData: initialData,
        ),
      );
      final EngineFlutterView? view = bootstrap.viewManager[viewId];
      expect(view, isNotNull);
      expect(
        view!.physicalConstraints,
        const ViewConstraints(
              minWidth: 100.0,
              maxWidth: 500.0,
              minHeight: 150.0,
              maxHeight: 600.0,
            ) *
            view.devicePixelRatio,
      );
      expect(views.getInitialData(viewId), initialData);

      final JsFlutterViewOptions? removedOptions = app.removeView(viewId);
      expect(removedOptions, isNotNull);
      expect(removedOptions!.viewConstraints?.minWidth, 100.0);
      expect(removedOptions.viewConstraints?.maxWidth, 500.0);
      expect(removedOptions.viewConstraints?.minHeight, 150.0);
      expect(removedOptions.viewConstraints?.maxHeight, 600.0);
      expect(removedOptions.initialData, initialData);
      expect(bootstrap.viewManager[viewId], isNull);
    });
  });
}
