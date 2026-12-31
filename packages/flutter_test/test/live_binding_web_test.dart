// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

extension type _HtmlElement(JSObject _) implements JSObject {
  external bool get isConnected;
  external int get offsetWidth;
  external int get offsetHeight;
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
    await tester.pumpWidget(
      ColoredBox(
        color: const Color(0xFF0000FF),
        child: Center(
          child: SizedBox(
            width: 100,
            height: 100,
            child: HtmlElementView.fromTagName(
              tagName: 'div',
              onElementCreated: (Object element) {
                createdDiv = element as _HtmlElement;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(createdDiv.isConnected, isTrue);
    expect(createdDiv.offsetWidth, 100);
    expect(createdDiv.offsetHeight, 100);

    // Removing the platform view defers DOM removal until the pending render
    // commits; pumpWidget should wait for that render and removal too. Paint a
    // visible widget so rasterization does not take the empty-picture fast path.
    await tester.pumpWidget(const ColoredBox(color: Color(0xFF00FF00)));
    expect(createdDiv.isConnected, isFalse);
  });
}
