// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('contrast evaluations throw FlutterError outside debug mode', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const TestWidgetsApp(home: Text('hello')));
    const evaluations = <AccessibilityEvaluation>[
      MinimumTextContrastEvaluation(),
      MinimumNonTextContrastEvaluation(),
    ];
    for (final evaluation in evaluations) {
      Object? error;
      // runAsync, so that a missing check fails here instead of hanging in toImage.
      await tester.runAsync<void>(() async {
        try {
          await evaluation.evaluate(tester.binding);
        } catch (e) {
          error = e;
        }
      });
      expect(
        error,
        isA<FlutterError>().having(
          (FlutterError error) => error.message,
          'message',
          contains('only supported in debug mode'),
        ),
      );
    }
  });
}
