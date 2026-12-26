// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('has only root node if surface size is 0x0', (WidgetTester tester) async {
    await tester.pumpWidget(Semantics(selected: true));

    expect(
      tester.semantics.find(find.byType(View)),
      isSemantics(
        rect: const Rect.fromLTRB(0.0, 0.0, 2400.0, 1800.0),
        children: <Matcher>[
          isSemantics(
            rect: const Rect.fromLTRB(0.0, 0.0, 800.0, 600.0),
            hasSelectedState: true,
            isSelected: true,
            children: const <Matcher>[],
          ),
        ],
      ),
    );

    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(Size.zero);
    await tester.pumpAndSettle();

    expect(
      tester.semantics.find(find.byType(View)),
      isSemantics(rect: Rect.zero, children: const <Matcher>[]),
    );
  });
}
