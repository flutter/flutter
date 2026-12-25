// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('centered middle preserves spacing before trailing', (WidgetTester tester) async {
    const double middleSpacing = 16.0;
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200.0,
            height: 56.0,
            child: NavigationToolbar(
              middleSpacing: middleSpacing,
              middle: SizedBox(key: Key('middle'), width: 100.0),
              trailing: SizedBox(key: Key('trailing'), width: 40.0),
            ),
          ),
        ),
      ),
    );

    final double gap =
        tester.getTopLeft(find.byKey(const Key('trailing'))).dx -
        tester.getTopRight(find.byKey(const Key('middle'))).dx;
    expect(gap, middleSpacing);
  });

  for (final TextDirection textDirection in TextDirection.values) {
    for (final bool swapSideWidths in <bool>[false, true]) {
      final double leadingWidth = swapSideWidths ? 120.0 : 48.0;
      final double trailingWidth = swapSideWidths ? 48.0 : 120.0;
      for (final double middleWidth in <double>[112.0, 116.0, 120.0, 121.0]) {
        testWidgets(
          'centered middle preserves spacing for $middleWidth px middle in $textDirection '
          'with $leadingWidth px leading and $trailingWidth px trailing',
          (WidgetTester tester) async {
            const double middleSpacing = 4.0;
            const Key leadingKey = Key('leading');
            const Key middleKey = Key('middle');
            const Key trailingKey = Key('trailing');

            await tester.pumpWidget(
              Directionality(
                textDirection: textDirection,
                child: SizedBox(
                  width: 360.0,
                  height: 56.0,
                  child: NavigationToolbar(
                    middleSpacing: middleSpacing,
                    leading: SizedBox(key: leadingKey, width: leadingWidth, height: 56.0),
                    middle: SizedBox(key: middleKey, width: middleWidth, height: 56.0),
                    trailing: SizedBox(key: trailingKey, width: trailingWidth, height: 56.0),
                  ),
                ),
              ),
            );

            final Rect leadingRect = tester.getRect(find.byKey(leadingKey));
            final Rect middleRect = tester.getRect(find.byKey(middleKey));
            final Rect trailingRect = tester.getRect(find.byKey(trailingKey));
            final double leadingGap = switch (textDirection) {
              TextDirection.ltr => middleRect.left - leadingRect.right,
              TextDirection.rtl => leadingRect.left - middleRect.right,
            };
            final double trailingGap = switch (textDirection) {
              TextDirection.ltr => trailingRect.left - middleRect.right,
              TextDirection.rtl => middleRect.left - trailingRect.right,
            };

            expect(leadingGap, greaterThanOrEqualTo(middleSpacing));
            expect(trailingGap, greaterThanOrEqualTo(middleSpacing));
          },
        );
      }
    }
  }
}
