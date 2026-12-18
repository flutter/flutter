// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/services.dart';
import 'package:flutter/src/services/_text_input_platform_macos.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _StatefulTextInputClient with TextInputClient {
  _StatefulTextInputClient(this.currentTextEditingValue);

  @override
  TextEditingValue currentTextEditingValue;

  final List<TextInputAction> performedActions = <TextInputAction>[];
  final List<String> performedSelectors = <String>[];

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    currentTextEditingValue = value;
  }

  @override
  void performAction(TextInputAction action) {
    performedActions.add(action);
  }

  @override
  void performSelector(String selectorName) {
    performedSelectors.add(selectorName);
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {}
}

class _StatefulDeltaTextInputClient extends _StatefulTextInputClient
    implements DeltaTextInputClient {
  _StatefulDeltaTextInputClient(super.currentTextEditingValue);

  final List<TextEditingDelta> receivedDeltas = <TextEditingDelta>[];

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) {
    for (final delta in textEditingDeltas) {
      receivedDeltas.add(delta);
      currentTextEditingValue = delta.apply(currentTextEditingValue);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MacOSTextInputPlatform platform;

  setUp(() {
    TextInputPlatform.debugResetInstance();
    platform = MacOSTextInputPlatform.forTesting();
    TextInputPlatform.instance = platform;
  });

  tearDown(() {
    TextInputPlatform.debugResetInstance();
    TextInputPlatform.instance;
    TextInput.restorePlatformInputControl();
  });

  test('reads text, selection, and marked range synchronously from Dart client', () {
    final client = _StatefulTextInputClient(
      const TextEditingValue(
        text: 'hello world',
        selection: TextSelection(baseOffset: 2, extentOffset: 5),
        composing: TextRange(start: 6, end: 11),
      ),
    );
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    expect(platform.currentText, 'hello world');
    expect(platform.currentSelectedRange, const TextRange(start: 2, end: 5));
    expect(platform.currentMarkedRange, const TextRange(start: 6, end: 11));
  });

  test('handleInsertText updates Dart state synchronously', () {
    final client = _StatefulTextInputClient(
      const TextEditingValue(text: 'hello', selection: TextSelection.collapsed(offset: 5)),
    );
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    platform.handleInsertText(' world');
    expect(client.currentTextEditingValue.text, 'hello world');
    expect(client.currentTextEditingValue.selection, const TextSelection.collapsed(offset: 11));
    expect(platform.currentText, 'hello world');
    expect(platform.currentSelectedRange, const TextRange(start: 11, end: 11));

    // Explicit replacement range replaces [0, 5) ("hello") with "hi".
    platform.handleInsertText('hi', replacementLocation: 0, replacementLength: 5);
    expect(client.currentTextEditingValue.text, 'hi world');
    expect(client.currentTextEditingValue.selection, const TextSelection.collapsed(offset: 2));
  });

  test('handleSetMarkedText and handleUnmarkText manage composing synchronously', () {
    final client = _StatefulTextInputClient(
      const TextEditingValue(text: 'a', selection: TextSelection.collapsed(offset: 1)),
    );
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    platform.handleSetMarkedText('nihon', selectedLocation: 5, selectedLength: 0);
    expect(client.currentTextEditingValue.text, 'anihon');
    expect(client.currentTextEditingValue.composing, const TextRange(start: 1, end: 6));
    expect(platform.currentMarkedRange, const TextRange(start: 1, end: 6));

    // Replacing marked text updates composing range.
    platform.handleSetMarkedText('日本', selectedLocation: 2, selectedLength: 0);
    expect(client.currentTextEditingValue.text, 'a日本');
    expect(client.currentTextEditingValue.composing, const TextRange(start: 1, end: 3));

    // Unmarking clears composing range.
    platform.handleUnmarkText();
    expect(client.currentTextEditingValue.text, 'a日本');
    expect(client.currentTextEditingValue.composing, TextRange.empty);
    expect(platform.currentMarkedRange, isNull);
  });

  test('getSubstring slices and clamps UTF-16 ranges in Dart', () {
    final client = _StatefulTextInputClient(const TextEditingValue(text: 'hello world'));
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    final ({TextRange actualRange, String text})? slice = platform.getSubstring(6, 100);
    expect(slice?.text, 'world');
    expect(slice?.actualRange, const TextRange(start: 6, end: 11));
    expect(platform.getSubstring(20, 5), isNull);
  });

  test('getFirstRectForCharacterRange transforms caret rect in Dart', () {
    final client = _StatefulTextInputClient(TextEditingValue.empty);
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    expect(platform.getFirstRectForCharacterRange(0, 0), isNull);

    connection.setEditableSizeAndTransform(
      const Size(200, 40),
      Matrix4.translationValues(10, 20, 0),
    );
    connection.setCaretRect(const Rect.fromLTWH(5, 6, 2, 18));

    expect(platform.getFirstRectForCharacterRange(0, 0), const Rect.fromLTWH(15, 26, 2, 18));
  });

  test('handlePerformSelector handles insertNewline: for multiline and dispatches action', () {
    final client = _StatefulTextInputClient(
      const TextEditingValue(text: 'line1', selection: TextSelection.collapsed(offset: 5)),
    );
    final TextInputConnection connection = TextInput.attach(
      client,
      const TextInputConfiguration(
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
      ),
    );
    addTearDown(connection.close);

    platform.handlePerformSelector('insertNewline:');
    expect(client.currentTextEditingValue.text, 'line1\n');
    expect(client.performedActions, <TextInputAction>[TextInputAction.newline]);
    expect(client.performedSelectors, isEmpty);
  });

  test('handlePerformSelector forwards selector synchronously', () {
    final client = _StatefulTextInputClient(TextEditingValue.empty);
    final TextInputConnection connection = TextInput.attach(client, const TextInputConfiguration());
    addTearDown(connection.close);

    platform.handlePerformSelector('moveLeft:');
    expect(client.performedSelectors, <String>['moveLeft:']);
  });

  test('enableDeltaModel produces TextEditingDeltas synchronously', () {
    final client = _StatefulDeltaTextInputClient(
      const TextEditingValue(text: 'abc', selection: TextSelection.collapsed(offset: 3)),
    );
    final TextInputConnection connection = TextInput.attach(
      client,
      const TextInputConfiguration(enableDeltaModel: true),
    );
    addTearDown(connection.close);

    platform.handleInsertText('d');
    expect(client.receivedDeltas.last, isA<TextEditingDeltaInsertion>());
    expect(client.currentTextEditingValue.text, 'abcd');

    platform.handleInsertText('XY', replacementLocation: 1, replacementLength: 2);
    expect(client.receivedDeltas.last, isA<TextEditingDeltaReplacement>());
    expect(client.currentTextEditingValue.text, 'aXYd');

    platform.handleInsertText('', replacementLocation: 1, replacementLength: 2);
    expect(client.receivedDeltas.last, isA<TextEditingDeltaDeletion>());
    expect(client.currentTextEditingValue.text, 'ad');
  });

  testWidgets('interleaved word-move and insertText macro works synchronously before layout', (
    WidgetTester tester,
  ) async {
    final controller = TextEditingController(text: 'hello world');
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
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

    focusNode.requestFocus();
    await tester.pump();
    controller.selection = const TextSelection.collapsed(offset: 11);
    await tester.pump();

    // Synchronously run the Ctrl+Option+W macro without pumping between steps.
    platform.handlePerformSelector('moveWordLeft:');
    platform.handleInsertText('[');
    platform.handlePerformSelector('moveWordRight:');
    platform.handleInsertText(']');

    expect(controller.text, 'hello [world]');
    expect(controller.selection, const TextSelection.collapsed(offset: 13));
  });
}
