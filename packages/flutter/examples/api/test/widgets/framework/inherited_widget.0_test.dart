// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:flutter_api_samples/widgets/framework/inherited_widget.0.dart'
    as example;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('FrogColor provides its initial color to descendants', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: example.FrogColorStateful(child: example.FrogColorConsumer()),
      ),
    );

    final ColoredBox coloredBox = tester.widget<ColoredBox>(
      find.byType(ColoredBox),
    );

    expect(coloredBox.color, Colors.green);
  });

  testWidgets('FrogColor notifies descendants when its color changes', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: example.FrogColorStateful(child: example.FrogColorConsumer()),
      ),
    );

    await tester.tap(find.text('Change color'));
    await tester.pump();

    final ColoredBox coloredBox = tester.widget<ColoredBox>(
      find.byType(ColoredBox),
    );

    expect(coloredBox.color, Colors.red);
  });
}
