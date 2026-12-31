// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_gallery/demo/colors_demo.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Regression test for https://github.com/flutter/flutter/issues/148317.
  testWidgets('Colors demo can be scrolled while swiping between tabs with a trackpad', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ColorsDemo()));

    // Swipe towards the next tab with a trackpad. Unlike a touch swipe, the
    // tab content still receives pointer events while the swipe settles.
    final Offset center = tester.getCenter(find.byType(TabBarView));
    final TestGesture swipe = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await swipe.panZoomStart(center);
    for (var i = 1; i <= 6; i++) {
      await swipe.panZoomUpdate(center, pan: Offset(-50.0 * i, 0.0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await swipe.panZoomEnd();
    await tester.pump(const Duration(milliseconds: 50));

    // The first two tabs are both on screen.
    expect(find.text('#FFFFEBEE'), findsOneWidget); // RED 50
    expect(find.text('#FFFCE4EC'), findsOneWidget); // PINK 50

    // Scroll the list of the first tab while the swipe is still settling.
    final testPointer = TestPointer(1, PointerDeviceKind.mouse);
    testPointer.hover(center);
    await tester.sendEventToBinding(testPointer.scroll(const Offset(0.0, 50.0)));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Verify that the list handled the scroll, so that this test doesn't pass
    // just because the event was ignored.
    final ScrollPosition firstTabPosition = tester
        .state<ScrollableState>(
          find.descendant(of: find.byType(PaletteTabView).first, matching: find.byType(Scrollable)),
        )
        .position;
    expect(firstTabPosition.pixels, 50.0);

    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.all());
}
