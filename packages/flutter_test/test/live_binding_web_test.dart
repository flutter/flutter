// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

@JS('document.createElement')
external _HtmlElement _createElement(String tagName);

extension type _HtmlElement(JSObject _) implements JSObject {
  external bool get isConnected;
  external int get offsetWidth;
  external int get offsetHeight;
  external _CssStyleDeclaration get style;
}

extension type _CssStyleDeclaration(JSObject _) implements JSObject {
  external String width;
  external String height;
}

void main() {
  LiveTestWidgetsFlutterBinding();

  testWidgets('pumpAndSettle waits for web platform view DOM commit', (WidgetTester tester) async {
    // Allow flutter/platform_views messages to reach the web engine instead of
    // being stubbed out by TestEnvironment.flutterTester().
    ui_web.TestEnvironment.setUp(
      const ui_web.TestEnvironment(
        forceTestFonts: true,
        disableFontFallbacks: true,
        keepSemanticsDisabledOnUpdate: true,
        defaultToTestUrlStrategy: true,
      ),
    );
    addTearDown(() => ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.flutterTester()));

    late _HtmlElement createdDiv;
    const viewType = 'live-binding-web-test-platform-view';
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) {
      createdDiv = _createElement('div')
        ..style.width = '100%'
        ..style.height = '100%';
      return createdDiv;
    });

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Center(
              child: SizedBox(width: 100, height: 100, child: HtmlElementView(viewType: viewType)),
            ),
            Text('Overlay picture'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(createdDiv.isConnected, isTrue);
    expect(createdDiv.offsetWidth, 100);
    expect(createdDiv.offsetHeight, 100);

    // Removing the platform view defers DOM removal until the pending render
    // commits; pumpWidget should wait for that render and removal too.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(createdDiv.isConnected, isFalse);
  });
}
