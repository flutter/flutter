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
}
