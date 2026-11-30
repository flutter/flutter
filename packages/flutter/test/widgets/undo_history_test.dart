// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editable_text_utils.dart';

final FocusNode _focusNode = FocusNode(debugLabel: 'UndoHistory Node');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UndoHistory', () {
    Future<void> sendUndoRedo(WidgetTester tester, [bool redo = false]) {
      return sendKeys(
        tester,
        <LogicalKeyboardKey>[LogicalKeyboardKey.keyZ],
        shortcutModifier: true,
        shift: redo,
        targetPlatform: defaultTargetPlatform,
      );
    }

    Future<void> sendUndo(WidgetTester tester) => sendUndoRedo(tester);
    Future<void> sendRedo(WidgetTester tester) => sendUndoRedo(tester, true);

    testWidgets('UndoHistory widget registers as global undo/redo client', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final GlobalKey undoHistoryGlobalKey = GlobalKey();
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            key: undoHistoryGlobalKey,
            value: value,
            onTriggered: (_) {},
            focusNode: focusNode,
            child: Focus(focusNode: focusNode, child: Container()),
          ),
        ),
      );

      // Initially the UndoHistory doesn't have focus, therefore it should
      // not be the global undo/redo client. Ensure that's the case.
      expect(UndoManager.client, isNull);

      // Give focus to the UndoHistory widget.
      focusNode.requestFocus();
      await tester.pump();

      // Now that the UndoHistory widget has focus, it should have registered
      // itself as the global undo/redo client.
      final State? undoHistoryState = undoHistoryGlobalKey.currentState;
      expect(UndoManager.client, undoHistoryState);
    });

    testWidgets('UndoHistory widget deregisters as global undo/redo client when it loses focus', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final GlobalKey undoHistoryGlobalKey = GlobalKey();
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            key: undoHistoryGlobalKey,
            value: value,
            onTriggered: (_) {},
            focusNode: focusNode,
            child: Focus(focusNode: focusNode, child: Container()),
          ),
        ),
      );

      // Give focus to the UndoHistory widget.
      focusNode.requestFocus();
      await tester.pump();

      // Ensure that UndoHistory is the global undo/redo client.
      final State? undoHistoryState = undoHistoryGlobalKey.currentState;
      expect(UndoManager.client, undoHistoryState);

      // Remove focus from UndoHistory widget.
      focusNode.unfocus();
      await tester.pump();

      // Ensure the UndoHistory widget is no longer the global client
      expect(UndoManager.client, null);
    });

    testWidgets('UndoHistory widget deregisters as global undo/redo client when disposed', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final GlobalKey undoHistoryGlobalKey = GlobalKey();
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            key: undoHistoryGlobalKey,
            value: value,
            onTriggered: (_) {},
            focusNode: focusNode,
            child: Focus(focusNode: focusNode, child: Container()),
          ),
        ),
      );

      // Give focus to the UndoHistory widget.
      focusNode.requestFocus();
      await tester.pump();

      // Ensure that UndoHistory is the global undo/redo client.
      final State? undoHistoryState = undoHistoryGlobalKey.currentState;
      expect(UndoManager.client, undoHistoryState);

      // Cause the UndoHistory widget to dispose its state.
      await tester.pumpWidget(const TestWidgetsApp(home: SizedBox()));

      // Ensure that the disposed UndoHistory state is not still the global
      // undo/redo history client.
      expect(UndoManager.client, isNull);
    });

    testWidgets(
      'allows undo and redo to be called programmatically from the UndoHistoryController',
      (WidgetTester tester) async {
        final value = ValueNotifier<int>(0);
        addTearDown(value.dispose);
        final controller = UndoHistoryController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          TestWidgetsApp(
            home: UndoHistory<int>(
              value: value,
              controller: controller,
              onTriggered: (int newValue) {
                value.value = newValue;
              },
              focusNode: _focusNode,
              child: Container(),
            ),
          ),
        );

        await tester.pump(const Duration(milliseconds: 500));

        // Undo/redo have no effect if the value has never changed.
        expect(controller.value.canUndo, false);
        expect(controller.value.canRedo, false);
        controller.undo();
        expect(value.value, 0);
        controller.redo();
        expect(value.value, 0);

        _focusNode.requestFocus();
        await tester.pump();
        expect(controller.value.canUndo, false);
        expect(controller.value.canRedo, false);
        controller.undo();
        expect(value.value, 0);
        controller.redo();
        expect(value.value, 0);

        value.value = 1;

        // Wait for the throttling.
        await tester.pump(const Duration(milliseconds: 500));

        // Can undo/redo a single change.
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);
        controller.undo();
        expect(value.value, 0);
        expect(controller.value.canUndo, false);
        expect(controller.value.canRedo, true);
        controller.redo();
        expect(value.value, 1);
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);

        value.value = 2;
        await tester.pump(const Duration(milliseconds: 500));

        // And can undo/redo multiple changes.
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);
        controller.undo();
        expect(value.value, 1);
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, true);
        controller.undo();
        expect(value.value, 0);
        expect(controller.value.canUndo, false);
        expect(controller.value.canRedo, true);
        controller.redo();
        expect(value.value, 1);
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, true);
        controller.redo();
        expect(value.value, 2);
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);

        // Changing the value again clears the redo stack.
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);
        controller.undo();
        expect(value.value, 1);
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, true);
        value.value = 3;
        await tester.pump(const Duration(milliseconds: 500));
        expect(controller.value.canUndo, true);
        expect(controller.value.canRedo, false);
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets('allows undo and redo to be called using the keyboard', (
      WidgetTester tester,
    ) async {
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            controller: controller,
            value: value,
            onTriggered: (int newValue) {
              value.value = newValue;
            },
            focusNode: _focusNode,
            child: Focus(focusNode: _focusNode, child: Container()),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 500));

      // Undo/redo have no effect if the value has never changed.
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, false);
      await sendUndo(tester);
      expect(value.value, 0);
      await sendRedo(tester);
      expect(value.value, 0);

      _focusNode.requestFocus();
      await tester.pump();
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, false);
      await sendUndo(tester);
      expect(value.value, 0);
      await sendRedo(tester);
      expect(value.value, 0);

      value.value = 1;

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      // Can undo/redo a single change.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      await sendUndo(tester);
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
      await sendRedo(tester);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);

      value.value = 2;
      await tester.pump(const Duration(milliseconds: 500));

      // And can undo/redo multiple changes.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      await sendUndo(tester);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      await sendUndo(tester);
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
      await sendRedo(tester);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      await sendRedo(tester);
      expect(value.value, 2);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);

      // Changing the value again clears the redo stack.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      await sendUndo(tester);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      value.value = 3;
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
    }, variant: TargetPlatformVariant.all());

    testWidgets('duplicate changes do not affect the undo history', (WidgetTester tester) async {
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            controller: controller,
            value: value,
            onTriggered: (int newValue) {
              value.value = newValue;
            },
            focusNode: _focusNode,
            child: Container(),
          ),
        ),
      );

      _focusNode.requestFocus();

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      value.value = 1;

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      // Can undo/redo a single change.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      controller.undo();
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
      controller.redo();
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);

      // Changes that result in the same state won't be saved on the undo stack.
      value.value = 1;
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      controller.undo();
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
    }, variant: TargetPlatformVariant.all());

    testWidgets('ignores value changes pushed during onTriggered', (WidgetTester tester) async {
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);
      int Function(int newValue) valueToUse = (int value) => value;
      final key = GlobalKey<UndoHistoryState<int>>();

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            key: key,
            value: value,
            controller: controller,
            onTriggered: (int newValue) {
              value.value = valueToUse(newValue);
            },
            focusNode: _focusNode,
            child: Container(),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 500));

      // Undo/redo have no effect if the value has never changed.
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, false);
      controller.undo();
      expect(value.value, 0);
      controller.redo();
      expect(value.value, 0);

      _focusNode.requestFocus();
      await tester.pump();
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, false);
      controller.undo();
      expect(value.value, 0);
      controller.redo();
      expect(value.value, 0);

      value.value = 1;

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      valueToUse = (int value) => 3;
      expect(() => key.currentState!.undo(), throwsAssertionError);
    }, variant: TargetPlatformVariant.all());

    testWidgets('changes should send setUndoState to the UndoManagerConnection on iOS', (
      WidgetTester tester,
    ) async {
      final log = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.undoManager, (
        MethodCall methodCall,
      ) async {
        log.add(methodCall);
        return null;
      });
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            controller: controller,
            value: value,
            onTriggered: (int newValue) {
              value.value = newValue;
            },
            focusNode: focusNode,
            child: Focus(focusNode: focusNode, child: Container()),
          ),
        ),
      );

      await tester.pump();

      focusNode.requestFocus();
      await tester.pump();

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      // Undo and redo should both be disabled.
      MethodCall methodCall = log.lastWhere(
        (MethodCall m) => m.method == 'UndoManager.setUndoState',
      );
      expect(methodCall.method, 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': false,
        'canRedo': false,
      });

      // Making a change should enable undo.
      value.value = 1;
      await tester.pump(const Duration(milliseconds: 500));

      methodCall = log.lastWhere((MethodCall m) => m.method == 'UndoManager.setUndoState');
      expect(methodCall.method, 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': true,
        'canRedo': false,
      });

      // Undo should remain enabled after another change.
      value.value = 2;
      await tester.pump(const Duration(milliseconds: 500));

      methodCall = log.lastWhere((MethodCall m) => m.method == 'UndoManager.setUndoState');
      expect(methodCall.method, 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': true,
        'canRedo': false,
      });

      // Undo and redo should be enabled after one undo.
      controller.undo();
      methodCall = log.lastWhere((MethodCall m) => m.method == 'UndoManager.setUndoState');
      expect(methodCall.method, 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': true,
        'canRedo': true,
      });

      // Only redo should be enabled after a second undo.
      controller.undo();
      methodCall = log.lastWhere((MethodCall m) => m.method == 'UndoManager.setUndoState');
      expect(methodCall.method, 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': false,
        'canRedo': true,
      });
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));

    testWidgets('handlePlatformUndo should undo or redo appropriately on iOS', (
      WidgetTester tester,
    ) async {
      final value = ValueNotifier<int>(0);
      addTearDown(value.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        TestWidgetsApp(
          home: UndoHistory<int>(
            controller: controller,
            value: value,
            onTriggered: (int newValue) {
              value.value = newValue;
            },
            focusNode: _focusNode,
            child: Focus(focusNode: _focusNode, child: Container()),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 500));
      _focusNode.requestFocus();
      await tester.pump();

      // Undo/redo have no effect if the value has never changed.
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, false);
      UndoManager.client!.handlePlatformUndo(UndoDirection.undo);
      expect(value.value, 0);
      UndoManager.client!.handlePlatformUndo(UndoDirection.redo);
      expect(value.value, 0);

      value.value = 1;

      // Wait for the throttling.
      await tester.pump(const Duration(milliseconds: 500));

      // Can undo/redo a single change.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      UndoManager.client!.handlePlatformUndo(UndoDirection.undo);
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
      UndoManager.client!.handlePlatformUndo(UndoDirection.redo);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);

      value.value = 2;
      await tester.pump(const Duration(milliseconds: 500));

      // And can undo/redo multiple changes.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      UndoManager.client!.handlePlatformUndo(UndoDirection.undo);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      UndoManager.client!.handlePlatformUndo(UndoDirection.undo);
      expect(value.value, 0);
      expect(controller.value.canUndo, false);
      expect(controller.value.canRedo, true);
      UndoManager.client!.handlePlatformUndo(UndoDirection.redo);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      UndoManager.client!.handlePlatformUndo(UndoDirection.redo);
      expect(value.value, 2);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);

      // Changing the value again clears the redo stack.
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
      UndoManager.client!.handlePlatformUndo(UndoDirection.undo);
      expect(value.value, 1);
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, true);
      value.value = 3;
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, true);
      expect(controller.value.canRedo, false);
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));

    // Regression tests for https://github.com/flutter/flutter/issues/197474.
    testWidgets('the first edit after widget.value changes can be undone', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      // 1. Mount with value1 ('apple').
      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      // 2. Switch to value2 ('banana').
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump();

      // Initially undo is not available since no edit was made to value2.
      expect(controller.value.canUndo, isFalse);

      // 3. Edit value2 to 'bananas'.
      value2.value = 'bananas';
      await tester.pump(const Duration(milliseconds: 500));

      // Verify undo is available and reverts value2 to 'banana'.
      expect(controller.value.canUndo, isTrue);
      await sendUndo(tester);
      expect(value2.value, 'banana');
    });

    testWidgets("undo never brings back the previous value's text after a swap", (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      // 1. Mount with value1 ('apple').
      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      // 2. Edit value1 to 'apples' without waiting for the full throttle duration.
      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 200));

      // 3. Switch to value2 ('banana') while throttle timer is pending.
      await tester.pumpWidget(buildFrame(value2));

      // Wait past throttle duration so old throttle timer would have fired if not cancelled.
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isFalse);

      // 4. Edit value2 to 'bananas'.
      value2.value = 'bananas';
      await tester.pump(const Duration(milliseconds: 500));

      // 5. Undo should revert to 'banana', not 'apples'.
      expect(controller.value.canUndo, isTrue);
      await sendUndo(tester);
      expect(value2.value, 'banana');

      // Undo is now disabled because we reached the baseline; it must not bring back value1's text.
      expect(controller.value.canUndo, isFalse);
      await sendUndo(tester);
      expect(value2.value, 'banana');
    });

    testWidgets('an undo while the new edit is throttled does not restore previous value', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      // 1. Mount with value1 ('apple').
      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      // 2. Edit value1 to 'apples' with a pending throttle timer.
      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 200));

      // 3. Swap to value2 ('banana').
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump(const Duration(milliseconds: 500));

      // 4. Edit value2 to 'bananas' but trigger undo before throttle fires.
      value2.value = 'bananas';
      await tester.pump(const Duration(milliseconds: 100));

      // Undo when un-throttled does nothing or reverts to baseline; it must never restore 'apples'.
      await sendUndo(tester);
      expect(value2.value, isNot('apples'));
    });

    testWidgets('changing widget.controller updates the new controller state', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller1 = UndoHistoryController();
      addTearDown(controller1.dispose);
      final controller2 = UndoHistoryController();
      addTearDown(controller2.dispose);

      final value = ValueNotifier<String>('apple');
      addTearDown(value.dispose);

      Widget buildFrame(UndoHistoryController controller) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(controller1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      value.value = 'apples';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller1.value.canUndo, isTrue);

      // Swap controller to controller2.
      await tester.pumpWidget(buildFrame(controller2));
      await tester.pump();

      // controller2 should be updated with the current state (canUndo: true).
      expect(controller2.value.canUndo, isTrue);
      controller2.undo();
      await tester.pump();
      expect(value.value, 'apple');
    });

    testWidgets('rapid consecutive value changes do not leak previous states', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final valueA = ValueNotifier<String>('apple');
      addTearDown(valueA.dispose);
      final valueB = ValueNotifier<String>('banana');
      addTearDown(valueB.dispose);
      final valueC = ValueNotifier<String>('cherry');
      addTearDown(valueC.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      // 1. Mount with valueA and make an unthrottled edit.
      await tester.pumpWidget(buildFrame(valueA));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      valueA.value = 'apples';
      await tester.pump(const Duration(milliseconds: 200));

      // 2. Rapidly swap to valueB and make an unthrottled edit.
      await tester.pumpWidget(buildFrame(valueB));
      valueB.value = 'bananas';
      await tester.pump(const Duration(milliseconds: 200));

      // 3. Rapidly swap to valueC and wait past the throttle duration.
      await tester.pumpWidget(buildFrame(valueC));
      await tester.pump(const Duration(milliseconds: 500));

      // Neither A nor B should leak into C; undo must be disabled.
      expect(controller.value.canUndo, isFalse);
      expect(controller.value.canRedo, isFalse);

      // 4. Edit valueC and verify undo only restores C's baseline.
      valueC.value = 'cherries';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      await sendUndo(tester);
      expect(valueC.value, 'cherry');
      expect(controller.value.canUndo, isFalse);
    });

    testWidgets('immediate undo or redo after a swap is safely ignored', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      // Swap to value2.
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump();

      expect(controller.value.canUndo, isFalse);
      expect(controller.value.canRedo, isFalse);

      // Attempting undo or redo must do nothing.
      await sendUndo(tester);
      expect(value2.value, 'banana');
      expect(controller.value.canUndo, isFalse);

      await sendRedo(tester);
      expect(value2.value, 'banana');
      expect(controller.value.canRedo, isFalse);
    });

    testWidgets('simultaneous swap of widget.value and widget.controller updates properly', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller1 = UndoHistoryController();
      addTearDown(controller1.dispose);
      final controller2 = UndoHistoryController();
      addTearDown(controller2.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value, UndoHistoryController controller) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(value1, controller1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller1.value.canUndo, isTrue);

      // Swap BOTH value and controller simultaneously.
      await tester.pumpWidget(buildFrame(value2, controller2));
      await tester.pump();

      expect(controller2.value.canUndo, isFalse);
      expect(controller2.value.canRedo, isFalse);

      // Edit value2 with the new controller.
      value2.value = 'bananas';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller2.value.canUndo, isTrue);

      controller2.undo();
      await tester.pump();
      expect(value2.value, 'banana');
    });

    testWidgets('swapping widget.value works with an empty string baseline', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      // Swap to value2 whose initial baseline value is empty string.
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump();

      expect(controller.value.canUndo, isFalse);

      // Edit value2 to 'banana'.
      value2.value = 'banana';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      // Undo should revert value2 to empty string.
      await sendUndo(tester);
      expect(value2.value, '');
      expect(controller.value.canUndo, isFalse);
    });

    testWidgets('swapping widget.value to a new instance with identical text registers baseline', (
      WidgetTester tester,
    ) async {
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('same');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('same');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(value1));
      await tester.pump(const Duration(milliseconds: 500));
      focusNode.requestFocus();
      await tester.pump();

      value1.value = 'same modified';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      // Swap to value2 which starts with the same text as value1's original baseline.
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump();

      expect(controller.value.canUndo, isFalse);

      // Edit value2 and verify undo reverts to 'same'.
      value2.value = 'same modified again';
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.value.canUndo, isTrue);

      await sendUndo(tester);
      expect(value2.value, 'same');
    });

    testWidgets('swapping widget.value updates UndoManager.setUndoState on iOS', (
      WidgetTester tester,
    ) async {
      final log = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.undoManager, (
        MethodCall methodCall,
      ) async {
        log.add(methodCall);
        return null;
      });
      final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
      addTearDown(focusNode.dispose);
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);

      final value1 = ValueNotifier<String>('apple');
      addTearDown(value1.dispose);
      final value2 = ValueNotifier<String>('banana');
      addTearDown(value2.dispose);

      Widget buildFrame(ValueNotifier<String> value) {
        return TestWidgetsApp(
          home: UndoHistory<String>(
            controller: controller,
            value: value,
            focusNode: focusNode,
            onTriggered: (String next) => value.value = next,
            child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(value1));
      await tester.pump();
      focusNode.requestFocus();
      await tester.pump(const Duration(milliseconds: 500));

      value1.value = 'apples';
      await tester.pump(const Duration(milliseconds: 500));

      MethodCall methodCall = log.lastWhere(
        (MethodCall m) => m.method == 'UndoManager.setUndoState',
      );
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': true,
        'canRedo': false,
      });

      // Swap to value2.
      await tester.pumpWidget(buildFrame(value2));
      await tester.pump();

      // Undo state must be disabled immediately on iOS platform undo manager.
      methodCall = log.lastWhere((MethodCall m) => m.method == 'UndoManager.setUndoState');
      expect(methodCall.arguments as Map<String, dynamic>, <String, bool>{
        'canUndo': false,
        'canRedo': false,
      });
    }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));

    testWidgets(
      'swapping controller does not throw setState during build when listener calls setState',
      (WidgetTester tester) async {
        final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
        addTearDown(focusNode.dispose);
        final controller1 = UndoHistoryController();
        addTearDown(controller1.dispose);
        final controller2 = UndoHistoryController();
        addTearDown(controller2.dispose);

        final value = ValueNotifier<String>('apple');
        addTearDown(value.dispose);

        Widget buildFrame(UndoHistoryController controller) {
          return TestWidgetsApp(
            home: ListenableBuilder(
              listenable: controller,
              builder: (BuildContext context, Widget? child) {
                return UndoHistory<String>(
                  controller: controller,
                  value: value,
                  focusNode: focusNode,
                  onTriggered: (String next) => value.value = next,
                  child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
                );
              },
            ),
          );
        }

        await tester.pumpWidget(buildFrame(controller1));
        focusNode.requestFocus();
        await tester.pump(const Duration(milliseconds: 500));

        // Swapping controller must not throw 'setState() or markNeedsBuild() called during build'.
        await tester.pumpWidget(buildFrame(controller2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'swapping value does not throw setState during build when listener calls setState',
      (WidgetTester tester) async {
        final focusNode = FocusNode(debugLabel: 'UndoHistory Node');
        addTearDown(focusNode.dispose);
        final controller = UndoHistoryController();
        addTearDown(controller.dispose);

        final value1 = ValueNotifier<String>('apple');
        addTearDown(value1.dispose);
        final value2 = ValueNotifier<String>('banana');
        addTearDown(value2.dispose);

        Widget buildFrame(ValueNotifier<String> value) {
          return TestWidgetsApp(
            home: ListenableBuilder(
              listenable: controller,
              builder: (BuildContext context, Widget? child) {
                return UndoHistory<String>(
                  controller: controller,
                  value: value,
                  focusNode: focusNode,
                  onTriggered: (String next) => value.value = next,
                  child: Focus(focusNode: focusNode, child: const SizedBox.shrink()),
                );
              },
            ),
          );
        }

        await tester.pumpWidget(buildFrame(value1));
        focusNode.requestFocus();
        await tester.pump(const Duration(milliseconds: 500));

        // Swapping value must not throw 'setState() or markNeedsBuild() called during build'.
        await tester.pumpWidget(buildFrame(value2));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('UndoHistoryController', () {
    testWidgets('UndoHistoryController notifies onUndo listeners onUndo', (
      WidgetTester tester,
    ) async {
      var calls = 0;
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);
      controller.onUndo.addListener(() {
        calls++;
      });

      // Does not notify the listener if canUndo is false.
      controller.undo();
      expect(calls, 0);

      // Does notify the listener if canUndo is true.
      controller.value = const UndoHistoryValue(canUndo: true);
      controller.undo();
      expect(calls, 1);
    });

    testWidgets('UndoHistoryController notifies onRedo listeners onRedo', (
      WidgetTester tester,
    ) async {
      var calls = 0;
      final controller = UndoHistoryController();
      addTearDown(controller.dispose);
      controller.onRedo.addListener(() {
        calls++;
      });

      // Does not notify the listener if canUndo is false.
      controller.redo();
      expect(calls, 0);

      // Does notify the listener if canRedo is true.
      controller.value = const UndoHistoryValue(canRedo: true);
      controller.redo();
      expect(calls, 1);
    });

    testWidgets('UndoHistoryController notifies listeners on value change', (
      WidgetTester tester,
    ) async {
      var calls = 0;
      final controller = UndoHistoryController(value: const UndoHistoryValue(canUndo: true));
      addTearDown(controller.dispose);
      controller.addListener(() {
        calls++;
      });

      // Does not notify if the value is the same.
      controller.value = const UndoHistoryValue(canUndo: true);
      expect(calls, 0);

      // Does notify if the value has changed.
      controller.value = const UndoHistoryValue(canRedo: true);
      expect(calls, 1);
    });
  });
}
