// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Linear TextScaler', () {
    test('equality', () {
      const a = TextScaler.linear(3.0);
      final TextScaler b = TextScaler.noScaling.clamp(minScaleFactor: 3.0);
      // Creates a non-const TextScaler instance.
      final c = TextScaler.linear(3.0); // ignore: prefer_const_constructors
      final TextScaler d = TextScaler.noScaling
          .clamp(minScaleFactor: 1, maxScaleFactor: 5)
          .clamp(minScaleFactor: 3, maxScaleFactor: 6);

      final list = <TextScaler>[a, b, c, d];
      for (final lhs in list) {
        expect(list, everyElement(lhs));
      }
    });

    test('clamping', () {
      expect(TextScaler.noScaling.clamp(minScaleFactor: 3.0), const TextScaler.linear(3.0));
      expect(const TextScaler.linear(5.0).clamp(maxScaleFactor: 3.0), const TextScaler.linear(3.0));
      expect(const TextScaler.linear(5.0).clamp(maxScaleFactor: 3.0), const TextScaler.linear(3.0));
      expect(
        const TextScaler.linear(5.0).clamp(minScaleFactor: 3.0, maxScaleFactor: 3.0),
        const TextScaler.linear(3.0),
      );
      // Asserts when min > max.
      expect(
        () => TextScaler.noScaling.clamp(minScaleFactor: 5.0, maxScaleFactor: 4.0),
        throwsA(
          isA<AssertionError>().having(
            (AssertionError error) => error.toString(),
            'message',
            contains('maxScaleFactor >= minScaleFactor'),
          ),
        ),
      );
    });
  });

  group('SystemTextScaler', () {
    testWidgets('equality', (WidgetTester tester) async {
      addTearDown(() => tester.platformDispatcher.clearAllTestValues());

      tester.platformDispatcher.textScaleFactorTestValue = 123;
      final TextScaler scaler1 = MediaQueryData.fromView(tester.view).textScaler;
      tester.platformDispatcher.textScaleFactorTestValue = 345;
      final TextScaler scaler2 = MediaQueryData.fromView(tester.view).textScaler;
      tester.platformDispatcher.textScaleFactorTestValue = 123;
      final TextScaler scaler3 = MediaQueryData.fromView(tester.view).textScaler;
      expect(scaler1, scaler3);
      expect(scaler1, isNot(scaler2));
    });

    testWidgets('equality with linear scalers is symmetric', (WidgetTester tester) async {
      addTearDown(() => tester.platformDispatcher.clearAllTestValues());

      tester.platformDispatcher.textScaleFactorTestValue = 1;
      final TextScaler unscaled = MediaQueryData.fromView(tester.view).textScaler;
      expect(unscaled == TextScaler.noScaling, isTrue);
      expect(TextScaler.noScaling == unscaled, isTrue);
      expect(unscaled.hashCode, TextScaler.noScaling.hashCode);

      // Only equal when neither scales the text, as a SystemTextScaler may be
      // nonlinear.
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      final TextScaler scaled = MediaQueryData.fromView(tester.view).textScaler;
      expect(scaled == const TextScaler.linear(2), isFalse);
      expect(const TextScaler.linear(2) == scaled, isFalse);
      expect(scaled == TextScaler.noScaling, isFalse);
      expect(TextScaler.noScaling == scaled, isFalse);
    });

    // Regression test for https://github.com/flutter/flutter/issues/198906.
    testWidgets('rebuilding EditableText at the default text size does not relayout it', (
      WidgetTester tester,
    ) async {
      final controller = TextEditingController(text: 'editable');
      addTearDown(controller.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: EditableText(
            controller: controller,
            focusNode: focusNode,
            style: const TextStyle(),
            cursorColor: const Color(0xFF000000),
            backgroundCursorColor: const Color(0xFF000000),
          ),
        ),
      );

      final RenderEditable editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;

      tester.element(find.byType(EditableText)).markNeedsBuild();
      await tester.pump(null, EnginePhase.build);

      expect(editable.debugNeedsLayout, isFalse);
    });

    testWidgets('Reclamping', (WidgetTester tester) async {
      final TextScaler defaultScaler = MediaQueryData.fromView(tester.view).textScaler;

      // Does not raise maxScale > minScale
      final TextScaler scaler1 = defaultScaler.clamp(minScaleFactor: 1, maxScaleFactor: 1.5);
      final TextScaler scaler2 = scaler1.clamp(minScaleFactor: 0.5, maxScaleFactor: 1);
      expect(scaler2, TextScaler.noScaling);

      // No overlap, first scaler < second scaler. uses new minScale of last clamp
      final TextScaler scaler3 = defaultScaler.clamp(minScaleFactor: 1, maxScaleFactor: 2);
      final TextScaler scaler4 = scaler3.clamp(minScaleFactor: 3, maxScaleFactor: 4);
      expect(scaler4, const TextScaler.linear(3));

      // No overlap, first scaler > second scaler. uses new maxScale of last clamp
      final TextScaler scaler5 = defaultScaler.clamp(minScaleFactor: 5, maxScaleFactor: 6);
      final TextScaler scaler6 = scaler5.clamp(minScaleFactor: 3, maxScaleFactor: 4);
      expect(scaler6, const TextScaler.linear(4));

      // Overlap, combine clamps
      final TextScaler scaler7 = defaultScaler.clamp(minScaleFactor: 1, maxScaleFactor: 3);
      final TextScaler scaler8 = scaler7.clamp(minScaleFactor: 2, maxScaleFactor: 4);
      expect(scaler8, defaultScaler.clamp(minScaleFactor: 2, maxScaleFactor: 3));
    });
  });

  testWidgets('ClampedScaler asserts', (WidgetTester tester) async {
    final TextScaler defaultScaler = MediaQueryData.fromView(tester.view).textScaler;
    final TextScaler clampedScaler = defaultScaler.clamp(minScaleFactor: 1, maxScaleFactor: 5);
    expect(
      () => clampedScaler.clamp(minScaleFactor: 3, maxScaleFactor: 2),
      throwsA(
        isA<AssertionError>().having(
          (AssertionError error) => error.toString(),
          'message',
          contains('maxScaleFactor >= minScaleFactor'),
        ),
      ),
    );

    expect(
      () => clampedScaler.clamp(minScaleFactor: 3, maxScaleFactor: double.nan),
      throwsA(
        isA<AssertionError>().having(
          (AssertionError error) => error.toString(),
          'message',
          contains('maxScaleFactor >= minScaleFactor'),
        ),
      ),
    );

    expect(
      () => clampedScaler.clamp(minScaleFactor: -1, maxScaleFactor: 2),
      throwsA(
        isA<AssertionError>().having(
          (AssertionError error) => error.toString(),
          'message',
          contains('minScaleFactor >= 0'),
        ),
      ),
    );

    expect(
      () => clampedScaler.clamp(minScaleFactor: double.infinity),
      throwsA(
        isA<AssertionError>().having(
          (AssertionError error) => error.toString(),
          'message',
          contains('minScaleFactor.isFinite'),
        ),
      ),
    );
  });
}
