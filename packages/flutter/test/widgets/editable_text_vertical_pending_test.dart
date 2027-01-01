// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> pumpEditableText(
  WidgetTester tester,
  TextEditingController controller, {
  int? maxLines,
  ValueChanged<String>? onChanged,
}) async {
  final focusNode = FocusNode();
  addTearDown(focusNode.dispose);
  await tester.pumpWidget(
    TestWidgetsApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          child: EditableText(
            controller: controller,
            focusNode: focusNode,
            style: const TextStyle(fontSize: 10),
            cursorColor: const Color(0xFF000000),
            backgroundCursorColor: const Color(0xFF888888),
            autofocus: true,
            maxLines: maxLines,
            onChanged: onChanged,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('vertical movement preserves text entered since the previous frame', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController(text: 'first\nsecond\nthird');
    addTearDown(controller.dispose);
    final changes = <String>[];
    await pumpEditableText(tester, controller, onChanged: changes.add);
    const updated = 'first\nsecond\nthirdX';
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: updated.length),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(controller.text, updated);
    await tester.pumpAndSettle();
    expect(controller.text, updated);
    expect(controller.selection.extentOffset, lessThanOrEqualTo('first'.length));
    expect(changes, <String>[updated]);
  }, variant: TargetPlatformVariant.all());

  testWidgets('vertical movement does not restore deleted text', (WidgetTester tester) async {
    final controller = TextEditingController(text: 'first\nsecondX');
    addTearDown(controller.dispose);
    await pumpEditableText(tester, controller);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'first\nsecond', selection: TextSelection.collapsed(offset: 12)),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(controller.text, 'first\nsecond');
    await tester.pumpAndSettle();
    expect(controller.text, 'first\nsecond');
    expect(controller.selection.extentOffset, lessThanOrEqualTo(5));
  }, variant: TargetPlatformVariant.all());

  testWidgets(
    'page navigation preserves an edit before layout',
    (WidgetTester tester) async {
      final controller = TextEditingController(text: 'first\nsecond\nthird');
      addTearDown(controller.dispose);
      await pumpEditableText(tester, controller, maxLines: 2);
      const updated = 'first\nsecond\nthirdX';
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: updated,
          selection: TextSelection.collapsed(offset: updated.length),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      expect(controller.text, updated);
      await tester.pumpAndSettle();
      expect(controller.text, updated);
      expect(controller.selection.extentOffset, lessThan(updated.length));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(controller.text, updated);
      expect(controller.selection.extentOffset, updated.length);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.fuchsia,
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets('a newer edit supersedes pending navigation', (WidgetTester tester) async {
    final controller = TextEditingController(text: 'first\nsecond');
    addTearDown(controller.dispose);
    await pumpEditableText(tester, controller);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'first\nsecondX',
        selection: TextSelection.collapsed(offset: 13),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    const newer = TextEditingValue(
      text: 'first\nsecondXY',
      selection: TextSelection.collapsed(offset: 14),
    );
    tester.testTextInput.updateEditingValue(newer);
    await tester.pumpAndSettle();
    expect(controller.value, newer);
  }, variant: TargetPlatformVariant.all());

  testWidgets('pending vertical movement does not affect a removed field', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController(text: 'first\nsecond');
    addTearDown(controller.dispose);
    await pumpEditableText(tester, controller);
    const updated = TextEditingValue(
      text: 'first\nsecondX',
      selection: TextSelection.collapsed(offset: 13),
    );
    tester.testTextInput.updateEditingValue(updated);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpWidget(const TestWidgetsApp(home: SizedBox()));
    await tester.pumpAndSettle();
    expect(controller.value, updated);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.all());

  testWidgets('mixed vertical and horizontal navigation preserves input order', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController(text: 'abcd\nef\nijk');
    addTearDown(controller.dispose);
    await pumpEditableText(tester, controller);

    Future<TextSelection> navigate(
      List<LogicalKeyboardKey> keys, {
      required bool pumpAfterEdit,
    }) async {
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'abcd\nef\nijk',
          selection: TextSelection.collapsed(offset: 11),
        ),
      );
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'abcd\nef\nijkl',
          selection: TextSelection.collapsed(offset: 12),
        ),
      );
      if (pumpAfterEdit) {
        await tester.pump();
      }
      for (final key in keys) {
        if (key == LogicalKeyboardKey.arrowLeft) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(key);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        } else {
          await tester.sendKeyEvent(key);
        }
      }
      await tester.pumpAndSettle();
      expect(controller.text, 'abcd\nef\nijkl');
      return controller.selection;
    }

    const LogicalKeyboardKey up = LogicalKeyboardKey.arrowUp;
    const LogicalKeyboardKey left = LogicalKeyboardKey.arrowLeft;
    for (final keys in <List<LogicalKeyboardKey>>[
      <LogicalKeyboardKey>[up, left],
      <LogicalKeyboardKey>[up, left, up],
      <LogicalKeyboardKey>[left, up],
    ]) {
      final TextSelection control = await navigate(keys, pumpAfterEdit: true);
      if (keys.length == 2 && keys.first == up) {
        expect(control.textInside(controller.text), 'f');
      }
      expect(await navigate(keys, pumpAfterEdit: false), control, reason: '$keys');
    }
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.windows}));

  testWidgets('a newer edit also supersedes pending mixed navigation', (WidgetTester tester) async {
    final controller = TextEditingController(text: 'abcd\nef\nijk');
    addTearDown(controller.dispose);
    await pumpEditableText(tester, controller);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'abcd\nef\nijkl',
        selection: TextSelection.collapsed(offset: 12),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    const newer = TextEditingValue(
      text: 'abcd\nef\nijklm',
      selection: TextSelection.collapsed(offset: 13),
    );
    tester.testTextInput.updateEditingValue(newer);
    await tester.pumpAndSettle();
    expect(controller.value, newer);
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.windows}));
}
