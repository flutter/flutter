// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/spy.dart';
import '../common/test_initialization.dart';

/// The `keyCode` of the "Enter" key.
const int _kReturnKeyCode = 13;

const MethodCodec codec = JSONMethodCodec();

EnginePlatformDispatcher get dispatcher => EnginePlatformDispatcher.instance;

DomElement get defaultTextEditingRoot => dispatcher.implicitView!.dom.textEditingHost;

DomElement get implicitViewRootElement => dispatcher.implicitView!.dom.rootElement;

/// Add unit tests for [FirefoxTextEditingStrategy].
// TODO(mdebbar): https://github.com/flutter/flutter/issues/46891

DefaultTextEditingStrategy? editingStrategy;
EditingState? lastEditingState;
TextEditingDeltaState? editingDeltaState;
String? lastInputAction;

final InputConfiguration singlelineConfig = InputConfiguration(viewId: kImplicitViewId);
final Map<String, dynamic> flutterSinglelineConfig = createFlutterConfig('text');

final InputConfiguration multilineConfig = InputConfiguration(
  viewId: kImplicitViewId,
  inputType: EngineInputType.multiline,
  inputAction: 'TextInputAction.newline',
);
final Map<String, dynamic> flutterMultilineConfig = createFlutterConfig('multiline');

void trackEditingState(EditingState? editingState, TextEditingDeltaState? textEditingDeltaState) {
  lastEditingState = editingState;
  editingDeltaState = textEditingDeltaState;
}

void trackInputAction(String? inputAction) {
  lastInputAction = inputAction;
}

List<PlatformMessage> connectionClosedMessages(PlatformMessagesSpy spy) {
  return spy.messages
      .where(
        (PlatformMessage message) =>
            message.channel == 'flutter/textinput' &&
            message.methodName == 'TextInputClient.onConnectionClosed',
      )
      .toList();
}

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<void> testMain() async {
  setUpImplicitView();

  setUp(() {
    domDocument.activeElement?.blur();
  });

  tearDown(() async {
    lastEditingState = null;
    editingDeltaState = null;
    lastInputAction = null;
    cleanTextEditingStrategy();
    // Tests in this file drive the global `textEditing` singleton via
    // `TextInputShow`, which is a no-op while `isEditing` is already true.
    // Nothing else here resets it: `cleanTextEditingStrategy` only disables the
    // test-local strategy, and `clearBackUpDomElementIfExists` removes the DOM
    // element without touching singleton state. Leaving it set makes the next
    // test's `TextInputShow` silently do nothing.
    if (textEditing.isEditing) {
      textEditing.stopEditing();
    }
    cleanTestFlags();
    clearBackUpDomElementIfExists();
    await waitForTextStrategyStopPropagation();
    dormantForms.clear();
    unregisterAutofillGroups();
  });

  group('EditableTextStyle', () {
    test('applies lineHeight (px) if provided', () {
      final style = <String, dynamic>{
        'fontFamily': 'Roboto',
        'fontSize': 10.0,
        'fontWeightIndex': 0,
        'textAlignIndex': 0,
        'textDirectionIndex': 0,
        'lineHeight': 20.0,
      };

      final editableTextStyle = EditableTextStyle.fromFrameworkMessage(style);
      final DomHTMLInputElement element = createDomHTMLInputElement();
      editableTextStyle.applyToDomElement(element);

      expect(element.style.lineHeight, '20px');
    });

    EditableTextStyle styleWithFontSize(
      double? fontSize, {
      double? letterSpacing,
      double? wordSpacing,
      double? lineHeight,
    }) => EditableTextStyle(
      textDirection: ui.TextDirection.ltr,
      fontSize: fontSize,
      textAlign: ui.TextAlign.left,
      fontFamily: 'Arial',
      fontWeight: 'bold',
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
      lineHeight: lineHeight,
    );

    test('raises font size below 16px on iOS while preserving other style properties', () {
      debugEmulateIosSafari = true;
      final DomHTMLInputElement element = createDomHTMLInputElement();

      styleWithFontSize(
        14.0,
        letterSpacing: 1.5,
        wordSpacing: 2.5,
        lineHeight: 20.0,
      ).applyToDomElement(element);

      expect(element.style.fontSize, '16px');
      expect(element.style.fontFamily, contains('Arial'));
      expect(element.style.fontWeight, anyOf('bold', '700'));
      expect(element.style.letterSpacing, '1.5px');
      expect(element.style.wordSpacing, '2.5px');
      expect(element.style.lineHeight, '20px');
    });

    test('raises null font size to 16px on iOS', () {
      debugEmulateIosSafari = true;
      final DomHTMLInputElement element = createDomHTMLInputElement();

      styleWithFontSize(null).applyToDomElement(element);

      expect(element.style.fontSize, '16px');
    });

    test('preserves font size at or above 16px on iOS', () {
      debugEmulateIosSafari = true;
      final DomHTMLInputElement element = createDomHTMLInputElement();

      styleWithFontSize(16.0).applyToDomElement(element);
      expect(element.style.fontSize, '16px');

      styleWithFontSize(24.0).applyToDomElement(element);
      expect(element.style.fontSize, '24px');
      expect(element.style.fontFamily, contains('Arial'));
      expect(element.style.fontWeight, anyOf('bold', '700'));
    });

    test('keeps font size below 16px off iOS', () {
      final DomHTMLInputElement element = createDomHTMLInputElement();

      styleWithFontSize(14.0).applyToDomElement(element);

      expect(element.style.fontSize, '14px');
    }, skip: isIosSafari);
  });

  group('$GloballyPositionedTextEditingStrategy', () {
    late HybridTextEditing testTextEditing;

    setUp(() {
      testTextEditing = HybridTextEditing();
      editingStrategy = GloballyPositionedTextEditingStrategy(testTextEditing);
      testTextEditing.debugTextEditingStrategyOverride = editingStrategy;
      testTextEditing.configuration = singlelineConfig;
      editingStrategy!.debugDocumentHasFocusOverride = null;
      editingStrategy!.debugDocumentVisibilityStateOverride = null;
    });

    test('Creates element when enabled and removes it when disabled', () async {
      expect(domDocument.getElementsByTagName('input'), hasLength(0));
      expect(
        domDocument.activeElement,
        domDocument.body,
        reason: 'The focus should initially be on the body',
      );
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, domDocument.body);

      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      // Now the editing element should have focus.

      expect(domDocument.activeElement, input);
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, input);

      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('type'), null);
      expect(input.tabIndex, -1, reason: 'The input should not be reachable by keyboard');

      // Input is appended to the right point of the DOM.
      expect(defaultTextEditingRoot.contains(editingStrategy!.domElement), isTrue);

      editingStrategy!.disable();
      await waitForTextStrategyStopPropagation();
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(0));
      // The focus is back to the flutter view.
      expect(domDocument.activeElement, implicitViewRootElement);
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, implicitViewRootElement);
    });

    test('inserts element in the correct view', () async {
      final DomElement host = createDomElement('div');
      domDocument.body!.append(host);
      final view = EngineFlutterView(dispatcher, host);
      dispatcher.viewManager.registerView(view);
      final DomElement textEditingHost = view.dom.textEditingHost;

      expect(domDocument.getElementsByTagName('input'), hasLength(0));
      expect(textEditingHost.getElementsByTagName('input'), hasLength(0));

      final config = InputConfiguration(viewId: view.viewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      final DomElement input = editingStrategy!.domElement!;

      // Input is appended to the right view.
      expect(textEditingHost.contains(input), isTrue);

      // Cleanup.
      editingStrategy!.disable();
      await waitForTextStrategyStopPropagation();
      expect(textEditingHost.querySelectorAll('input'), hasLength(0));
      dispatcher.viewManager.unregisterView(view.viewId);
      view.dispose();
      host.remove();
    });

    test('Respects read-only config', () {
      final config = InputConfiguration(viewId: kImplicitViewId, readOnly: true);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('readonly'), 'readonly');

      editingStrategy!.disable();
    });

    test('Knows how to create password fields', () {
      final config = InputConfiguration(viewId: kImplicitViewId, obscureText: true);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('type'), 'password');

      editingStrategy!.disable();
    });

    test('Knows how to create non-default text actions', () {
      final config = InputConfiguration(
        viewId: kImplicitViewId,
        inputAction: 'TextInputAction.send',
      );
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('enterkeyhint'), 'send');

      // Reconfiguring to an unmapped action removes the stale attribute.
      editingStrategy!.applyConfiguration(
        InputConfiguration(viewId: kImplicitViewId, inputAction: 'TextInputAction.none'),
      );
      expect(input.getAttribute('enterkeyhint'), isNull);

      editingStrategy!.disable();
    });

    test('Sets and clears inputmode regardless of detected operating system', () {
      for (final os in <ui_web.OperatingSystem>[
        ui_web.OperatingSystem.linux,
        ui_web.OperatingSystem.windows,
        ui_web.OperatingSystem.macOs,
        ui_web.OperatingSystem.android,
        ui_web.OperatingSystem.iOs,
      ]) {
        ui_web.browser.debugOperatingSystemOverride = os;
        final config = InputConfiguration(
          viewId: kImplicitViewId,
          inputType: EngineInputType.emailAddress,
          inputAction: 'TextInputAction.next',
        );
        editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
        final DomElement input = editingStrategy!.domElement!;
        expect(input.getAttribute('inputmode'), 'email', reason: 'os=$os');
        expect(input.getAttribute('enterkeyhint'), 'next', reason: 'os=$os');

        editingStrategy!.applyConfiguration(InputConfiguration(viewId: kImplicitViewId));
        expect(input.getAttribute('inputmode'), isNull, reason: 'os=$os');
        expect(input.getAttribute('enterkeyhint'), 'done', reason: 'os=$os');

        editingStrategy!.disable();
      }
      ui_web.browser.debugOperatingSystemOverride = null;
    });

    test('Knows to turn autocorrect off', () {
      final config = InputConfiguration(viewId: kImplicitViewId, autocorrect: false);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('autocorrect'), 'off');

      editingStrategy!.disable();
    });

    test('Knows to turn autocorrect on', () {
      final config = InputConfiguration(viewId: kImplicitViewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('autocorrect'), 'on');

      editingStrategy!.disable();
    });

    test('Knows to turn autofill off', () {
      final config = InputConfiguration(viewId: kImplicitViewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      final DomElement input = defaultTextEditingRoot.querySelector('input')!;
      expect(editingStrategy!.domElement, input);
      expect(input.getAttribute('autocomplete'), 'off');

      editingStrategy!.disable();
    });

    test('Can read editing state correctly', () {
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      final input = editingStrategy!.domElement! as DomHTMLInputElement;
      input.value = 'foo bar';
      input.dispatchEvent(createDomEvent('Event', 'input'));
      expect(lastEditingState, EditingState(text: 'foo bar', baseOffset: 7, extentOffset: 7));

      input.setSelectionRange(4, 6);
      domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      expect(lastEditingState, EditingState(text: 'foo bar', baseOffset: 4, extentOffset: 6));

      // There should be no input action.
      expect(lastInputAction, isNull);
    });

    test('Can set editing state correctly', () {
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      editingStrategy!.setEditingState(
        EditingState(text: 'foo bar baz', baseOffset: 2, extentOffset: 7),
      );

      checkInputEditingState(editingStrategy!.domElement, 'foo bar baz', 2, 7);

      // There should be no input action.
      expect(lastInputAction, isNull);
    });

    test('Multi-line mode also works', () async {
      // The textarea element is created lazily.
      expect(domDocument.getElementsByTagName('textarea'), hasLength(0));
      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(1));

      final textarea = defaultTextEditingRoot.querySelector('textarea')! as DomHTMLTextAreaElement;
      // Now the textarea should have focus.
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, textarea);
      expect(editingStrategy!.domElement, textarea);

      textarea.value = 'foo\nbar';
      textarea.dispatchEvent(createDomEvent('Event', 'input'));
      textarea.setSelectionRange(4, 6);
      domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      // Can read textarea state correctly (and preserves new lines).
      expect(lastEditingState, EditingState(text: 'foo\nbar', baseOffset: 4, extentOffset: 6));

      // Can set textarea state correctly (and preserves new lines).
      editingStrategy!.setEditingState(
        EditingState(text: 'bar\nbaz', baseOffset: 2, extentOffset: 7),
      );
      checkTextAreaEditingState(textarea, 'bar\nbaz', 2, 7);

      editingStrategy!.disable();

      await waitForTextStrategyStopPropagation();

      // The textarea should be cleaned up.
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(0));

      expect(
        defaultTextEditingRoot.ownerDocument?.activeElement,
        implicitViewRootElement,
        reason: 'The focus should be back to the body',
      );

      // There should be no input action.
      expect(lastInputAction, isNull);
    });

    test('Same instance can be re-enabled with different config', () async {
      // Make sure there's nothing in the DOM yet.
      expect(domDocument.getElementsByTagName('input'), hasLength(0));
      expect(domDocument.getElementsByTagName('textarea'), hasLength(0));

      // Use single-line config and expect an `<input>` to be created.
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(1));
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(0));

      // Disable and check that all DOM elements were removed.
      editingStrategy!.disable();
      await waitForTextStrategyStopPropagation();
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(0));
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(0));

      // Use multi-line config and expect an `<textarea>` to be created.
      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      await waitForTextStrategyStopPropagation();
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(0));
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(1));

      // Disable again and check that all DOM elements were removed.
      editingStrategy!.disable();
      await waitForTextStrategyStopPropagation();
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(0));
      expect(defaultTextEditingRoot.querySelectorAll('textarea'), hasLength(0));

      // There should be no input action.
      expect(lastInputAction, isNull);
    });

    test('Triggers input action', () {
      final config = InputConfiguration(viewId: kImplicitViewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      dispatchKeyboardEvent(editingStrategy!.domElement!, 'keydown', keyCode: _kReturnKeyCode);
      expect(lastInputAction, 'TextInputAction.done');
    });

    test('handling keyboard event prevents triggering input action', () {
      final ui.PlatformMessageCallback? savedCallback = dispatcher.onPlatformMessage;

      var markTextEventHandled = false;
      dispatcher.onPlatformMessage =
          (String channel, ByteData? data, ui.PlatformMessageResponseCallback? callback) {
            final ByteData response = const JSONMessageCodec().encodeMessage(<String, dynamic>{
              'handled': markTextEventHandled,
            })!;
            callback!(response);
          };
      RawKeyboard.initialize();

      final config = InputConfiguration(viewId: kImplicitViewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      markTextEventHandled = true;
      dispatchKeyboardEvent(editingStrategy!.domElement!, 'keydown', keyCode: _kReturnKeyCode);

      // Input action prevented by platform message callback.
      expect(lastInputAction, isNull);

      markTextEventHandled = false;
      dispatchKeyboardEvent(editingStrategy!.domElement!, 'keydown', keyCode: _kReturnKeyCode);

      // Input action received.
      expect(lastInputAction, 'TextInputAction.done');

      dispatcher.onPlatformMessage = savedCallback;
      RawKeyboard.instance?.dispose();
    });

    test('Triggers input action in multi-line mode', () {
      final config = InputConfiguration(
        viewId: kImplicitViewId,
        inputType: EngineInputType.multiline,
      );
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      final DomKeyboardEvent event = dispatchKeyboardEvent(
        editingStrategy!.domElement!,
        'keydown',
        keyCode: _kReturnKeyCode,
      );

      // Input action is triggered!
      expect(lastInputAction, 'TextInputAction.done');
      // And default behavior of keyboard event should have been prevented.
      // Only TextInputAction.newline should not prevent default behavior
      // for a multiline field.
      expect(event.defaultPrevented, isTrue);
    });

    test('Does not prevent default behavior when TextInputAction.newline', () {
      // Regression test for https://github.com/flutter/flutter/issues/145051.
      final config = InputConfiguration(
        viewId: kImplicitViewId,
        inputAction: 'TextInputAction.newline',
        inputType: EngineInputType.multilineNone,
      );
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      final DomKeyboardEvent event = dispatchKeyboardEvent(
        editingStrategy!.domElement!,
        'keydown',
        keyCode: _kReturnKeyCode,
      );
      expect(lastInputAction, 'TextInputAction.newline');
      // And default behavior of keyboard event should't have been prevented.
      expect(event.defaultPrevented, isFalse);
    });

    test('Triggers input action in multiline-none mode', () {
      final config = InputConfiguration(
        viewId: kImplicitViewId,
        inputType: EngineInputType.multilineNone,
      );
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      final DomKeyboardEvent event = dispatchKeyboardEvent(
        editingStrategy!.domElement!,
        'keydown',
        keyCode: _kReturnKeyCode,
      );

      // Input action is triggered!
      expect(lastInputAction, 'TextInputAction.done');
      // And default behavior of keyboard event should have been prevented.
      // Only TextInputAction.newline should not prevent default behavior
      // for a multiline field.
      expect(event.defaultPrevented, isTrue);
    });

    test('Triggers input action and prevent new line key event for single line field', () {
      // Regression test for https://github.com/flutter/flutter/issues/113559
      final config = InputConfiguration(viewId: kImplicitViewId);
      editingStrategy!.enable(config, onChange: trackEditingState, onAction: trackInputAction);

      // No input action so far.
      expect(lastInputAction, isNull);

      final DomKeyboardEvent event = dispatchKeyboardEvent(
        editingStrategy!.domElement!,
        'keydown',
        keyCode: _kReturnKeyCode,
      );
      expect(lastInputAction, 'TextInputAction.done');
      // And default behavior of keyboard event should have been prevented.
      expect(event.defaultPrevented, isTrue);
    });

    test('globally positions and sizes its DOM element', () {
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      expect(editingStrategy!.isEnabled, isTrue);

      // No geometry should be set until setEditableSizeAndTransform is called.
      expect(editingStrategy!.domElement!.style.transform, '');
      expect(editingStrategy!.domElement!.style.width, '');
      expect(editingStrategy!.domElement!.style.height, '');

      testTextEditing.acceptCommand(
        TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry(
            width: 13,
            height: 12,
            globalTransform: Matrix4.translationValues(14, 15, 0).storage,
          ),
        ),
        () {},
      );

      // setEditableSizeAndTransform calls placeElement, so expecting geometry to be applied.
      expect(editingStrategy!.domElement!.style.transform, 'matrix(1, 0, 0, 1, 14, 15)');
      expect(editingStrategy!.domElement!.style.width, '13px');
      expect(editingStrategy!.domElement!.style.height, '12px');
    });

    test('updateElementPlacement() should not call placeElement() when in mid-composition', () {
      final testTextEditing = HybridTextEditing();
      final editingStrategy = GlobalTextEditingStrategySpy(testTextEditing);
      testTextEditing.debugTextEditingStrategyOverride = editingStrategy;
      testTextEditing.configuration = singlelineConfig;

      editingStrategy.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      expect(editingStrategy.isEnabled, isTrue);

      // placeElement() called from enable()
      expect(editingStrategy.placeElementCount, 1);

      // No geometry should be set until setEditableSizeAndTransform is called.
      expect(editingStrategy.domElement!.style.transform, '');
      expect(editingStrategy.domElement!.style.width, '');
      expect(editingStrategy.domElement!.style.height, '');

      // set some composing text.
      editingStrategy.composingText = '뮤';

      testTextEditing.acceptCommand(
        TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry(
            width: 13,
            height: 12,
            globalTransform: Matrix4.translationValues(14, 15, 0).storage,
          ),
        ),
        () {},
      );

      // placeElement() should not be called again.
      expect(editingStrategy.placeElementCount, 1);

      // geometry should be applied.
      expect(editingStrategy.domElement!.style.transform, 'matrix(1, 0, 0, 1, 14, 15)');
      expect(editingStrategy.domElement!.style.width, '13px');
      expect(editingStrategy.domElement!.style.height, '12px');

      // set composing text to null.
      editingStrategy.composingText = null;

      testTextEditing.acceptCommand(
        TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry(
            width: 10,
            height: 10,
            globalTransform: Matrix4.translationValues(11, 12, 0).storage,
          ),
        ),
        () {},
      );

      // placeElement() should be called again.
      expect(editingStrategy.placeElementCount, 2);

      // geometry should be updated.
      expect(editingStrategy.domElement!.style.transform, 'matrix(1, 0, 0, 1, 11, 12)');
      expect(editingStrategy.domElement!.style.width, '10px');
      expect(editingStrategy.domElement!.style.height, '10px');
    });

    test('does not blur input when size is updated', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(editingStrategy!.isEnabled, isTrue);

      final DomHTMLElement inputElement = editingStrategy!.domElement!;
      expect(domDocument.activeElement, inputElement);

      var blurCount = 0;
      final DomEventListener blurListener = createDomEventListener((_) {
        blurCount++;
      });
      inputElement.addEventListener('blur', blurListener);

      final sizeCompleter = Completer<void>();
      testTextEditing.acceptCommand(
        TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry(
            width: 240,
            height: 60,
            globalTransform: Matrix4.translationValues(11, 12, 0).storage,
          ),
        ),
        sizeCompleter.complete,
      );
      await sizeCompleter.future;

      expect(blurCount, isZero);
      // `TextInputClient.onConnectionClosed` shouldn't have been called.
      expect(spy.messages, isEmpty);

      inputElement.removeEventListener('blur', blurListener);
      spy.tearDown();
    });

    test('closes input connection when window/iframe loses focus', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;

      expect(textEditing.isEditing, isTrue);

      expect(domDocument.activeElement, textEditing.strategy.domElement);

      final DomEvent event = createDomEvent('Event', 'blur');
      editingStrategy!.debugDocumentHasFocusOverride = true;
      editingStrategy!.handleBlur(event);

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.onConnectionClosed');

      spy.tearDown();
    });

    test('defers closing input connection when document loses focus', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;

      expect(textEditing.isEditing, isTrue);

      editingStrategy!.debugDocumentHasFocusOverride = false;
      editingStrategy!.debugDocumentVisibilityStateOverride = 'visible';

      final DomEvent event = createDomEvent('Event', 'blur');
      editingStrategy!.handleBlur(event);

      expect(connectionClosedMessages(spy), isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 150));

      final List<PlatformMessage> closedMessages = connectionClosedMessages(spy);
      expect(closedMessages, hasLength(1));
      expect(closedMessages.single.methodArguments, <dynamic>[
        null, // Client ID
      ]);

      spy.tearDown();
    });

    test('keeps input connection open when blurred page becomes hidden', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;

      expect(textEditing.isEditing, isTrue);

      editingStrategy!.debugDocumentHasFocusOverride = false;
      editingStrategy!.debugDocumentVisibilityStateOverride = 'visible';

      final DomEvent event = createDomEvent('Event', 'blur');
      editingStrategy!.handleBlur(event);

      expect(connectionClosedMessages(spy), isEmpty);

      editingStrategy!.debugDocumentVisibilityStateOverride = 'hidden';
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(connectionClosedMessages(spy), isEmpty);
      expect(textEditing.isEditing, isTrue);

      spy.tearDown();
    });

    test('keeps input connection open when document quickly regains focus', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;

      expect(textEditing.isEditing, isTrue);

      editingStrategy!.debugDocumentHasFocusOverride = false;
      editingStrategy!.debugDocumentVisibilityStateOverride = 'visible';

      final DomEvent event = createDomEvent('Event', 'blur');
      editingStrategy!.handleBlur(event);

      expect(connectionClosedMessages(spy), isEmpty);

      editingStrategy!.debugDocumentHasFocusOverride = true;
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(connectionClosedMessages(spy), isEmpty);
      expect(textEditing.isEditing, isTrue);

      spy.tearDown();
    });

    // On iOS WebKit, a native caret or selection drag transiently blurs the
    // hidden input with `relatedTarget == null` and refocuses it a frame later.
    // The connection close is deferred so that refocus cancels it; otherwise the
    // keyboard dismisses mid-drag.
    // Regression test for https://github.com/flutter/flutter/issues/189744
    test('keeps the text connection open on iOS when the input refocuses after a '
        'null-relatedTarget blur', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;
      expect(textEditing.isEditing, isTrue);
      expect(domDocument.activeElement, textEditing.strategy.domElement);

      final DomHTMLElement input = textEditing.strategy.domElement!;
      debugEmulateIosSafari = true;
      textEditing.strategy.debugDocumentHasFocusOverride = true;
      // Pinned so a browser reporting the page hidden cannot make this pass for
      // the wrong reason: the refocus is what must skip the close, not the
      // visibility bail-out.
      textEditing.strategy.debugDocumentVisibilityStateOverride = 'visible';
      // Blur the element for real so `document.activeElement` moves, then
      // invoke the handler directly. Browsers differ on whether a dispatched
      // blur reaches `handleBlur` at all: `SafariDesktopTextEditingStrategy`
      // does not subscribe to `blur`. The neighbouring tests in this group
      // invoke it directly for the same reason. Where the listener does fire,
      // the extra call just cancels and re-arms the same timer.
      input.blur();
      textEditing.strategy.handleBlur(createDomEvent('Event', 'blur'));
      // The immediate refocus, as WebKit does mid-drag, must skip the close.
      input.focusWithoutScroll();
      // Focus is the one condition the deferral reads live, with no debug
      // override, so assert it took effect before relying on it below.
      expect(domDocument.activeElement, input);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(connectionClosedMessages(spy), isEmpty);
      expect(textEditing.isEditing, isTrue);

      spy.tearDown();
    });

    // The Done button and tapping away also blur with `relatedTarget == null`,
    // but do not refocus, so the deferred close must still fire.
    test('closes the text connection on iOS when the input is not refocused '
        'after a null-relatedTarget blur', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;
      expect(textEditing.isEditing, isTrue);
      expect(domDocument.activeElement, textEditing.strategy.domElement);

      final DomHTMLElement input = textEditing.strategy.domElement!;
      debugEmulateIosSafari = true;
      textEditing.strategy.debugDocumentHasFocusOverride = true;
      // Pin visibility as well. The deferred close bails out when the page
      // reports hidden, and headless browsers disagree about what an offscreen
      // test page reports, so leaving it unpinned makes the result depend on
      // the host browser.
      textEditing.strategy.debugDocumentVisibilityStateOverride = 'visible';
      // Blur the element for real so `document.activeElement` moves, then
      // invoke the handler directly. Browsers differ on whether a dispatched
      // blur reaches `handleBlur` at all: `SafariDesktopTextEditingStrategy`
      // does not subscribe to `blur`. The neighbouring tests in this group
      // invoke it directly for the same reason. Where the listener does fire,
      // the extra call just cancels and re-arms the same timer.
      input.blur();
      textEditing.strategy.handleBlur(createDomEvent('Event', 'blur'));
      // The deferral bails out if the input regained focus, so assert the blur
      // took effect. A browser that refocuses fails here with a clear message
      // instead of an empty message list below.
      expect(domDocument.activeElement, isNot(input));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(connectionClosedMessages(spy), hasLength(1));

      spy.tearDown();
    });

    // The deferral is iOS-only: elsewhere a null-relatedTarget blur closes
    // immediately.
    test('closes the text connection immediately off iOS on a null-relatedTarget '
        'blur', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;
      expect(textEditing.isEditing, isTrue);
      expect(domDocument.activeElement, textEditing.strategy.domElement);

      textEditing.strategy.debugDocumentHasFocusOverride = true;
      textEditing.strategy.handleBlur(createDomEvent('Event', 'blur'));
      expect(connectionClosedMessages(spy), hasLength(1));

      spy.tearDown();
    });

    // If the page is backgrounded (a tab switch) after the deferred close is
    // scheduled, the connection must stay open, matching the issue 155265 policy.
    test('keeps the text connection open on iOS when the page hides before the '
        'deferred close fires', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;
      expect(textEditing.isEditing, isTrue);
      expect(domDocument.activeElement, textEditing.strategy.domElement);

      final DomHTMLElement input = textEditing.strategy.domElement!;
      debugEmulateIosSafari = true;
      textEditing.strategy.debugDocumentHasFocusOverride = true;
      // Blur without refocusing schedules the deferred close, then the page
      // is hidden before it fires.
      // Blur the element for real so `document.activeElement` moves, then
      // invoke the handler directly. Browsers differ on whether a dispatched
      // blur reaches `handleBlur` at all: `SafariDesktopTextEditingStrategy`
      // does not subscribe to `blur`. The neighbouring tests in this group
      // invoke it directly for the same reason. Where the listener does fire,
      // the extra call just cancels and re-arms the same timer.
      input.blur();
      textEditing.strategy.handleBlur(createDomEvent('Event', 'blur'));
      textEditing.strategy.debugDocumentVisibilityStateOverride = 'hidden';
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(connectionClosedMessages(spy), isEmpty);
      expect(textEditing.isEditing, isTrue);

      spy.tearDown();
    });

    test('keeps focus within window/iframe when the focus moves within the flutter view in Chrome and Firefox but not Safari', () async {
      final spy = PlatformMessagesSpy();
      spy.setUp();

      textEditing.configuration = singlelineConfig;
      editingStrategy!.debugDocumentHasFocusOverride = true;

      final showCompleter = Completer<void>();
      textEditing.acceptCommand(const TextInputShow(), showCompleter.complete);
      await showCompleter.future;

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      textEditing.channel.handleTextInput(
        codec.encodeMethodCall(setSizeAndTransform),
        (ByteData? data) {},
      );

      expect(textEditing.isEditing, isTrue);

      if (isFirefox || isSafari) {
        expect(domDocument.activeElement, anyOf(textEditing.strategy.domElement, domDocument.body));
      } else {
        expect(domDocument.activeElement, textEditing.strategy.domElement);
      }

      final EngineFlutterView flutterView = EnginePlatformDispatcher.instance.implicitView!;

      flutterView.dom.rootElement.focusWithoutScroll();
      expect(spy.messages, isEmpty);

      if (isSafari) {
        // In Safari the web engine does not respond to blur, so there's no
        // expectation that the input element keep focus.
        expect(domDocument.activeElement, flutterView.dom.rootElement);
      } else if (isFirefox) {
        // This is a mysterious behavior in Firefox. Even though the engine does
        // call <input>.focus() the browser doesn't move focus to the target
        // element. This only happens in the test harness. When testing
        // manually, Firefox happily moves focus to the input element.
        //
        // We've seen cases in LUCI where Firefox behaves like Chrome (sets focus on the input
        // element). But when running locally, we are seeing the wrong behavior explained in the
        // comment above. To work around this, the test will accept both behaviors for now.
        expect(
          domDocument.activeElement,
          anyOf(textEditing.strategy.domElement, flutterView.dom.rootElement),
        );
      } else {
        expect(domDocument.activeElement, textEditing.strategy.domElement);
      }

      spy.tearDown();
    });
  });

  group('IOSTextEditingStrategy scrollIntoView for embedded scenarios', () {
    late HybridTextEditing testTextEditing;
    late IOSTextEditingStrategySpy editingStrategySpy;
    late bool originalMultiViewEnabled;

    setUp(() {
      testTextEditing = HybridTextEditing();
      editingStrategySpy = IOSTextEditingStrategySpy(testTextEditing);
      testTextEditing.debugTextEditingStrategyOverride = editingStrategySpy;
      testTextEditing.configuration = multilineConfig;
      originalMultiViewEnabled = configuration.multiViewEnabled;
    });

    tearDown(() {
      editingStrategySpy.disable();
      debugResetIframeDetectionCache();
      debugOverrideJsConfiguration(
        JsFlutterConfiguration(multiViewEnabled: originalMultiViewEnabled),
      );
    });

    test('scrollIntoView is called in placeElement when in iframe', () async {
      // Simulate being in an iframe
      editingStrategySpy.debugIsInIframeOverride = true;
      debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: false));

      editingStrategySpy.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(editingStrategySpy.isEnabled, isTrue);

      // IOSTextEditingStrategy overrides initializeElementPlacement() and does
      // not place the element immediately on enable. Call placeElement()
      // directly to verify the scrollIntoView behavior.
      editingStrategySpy.placeElement();

      expect(
        editingStrategySpy.scrollIntoViewCallCount,
        greaterThan(0),
        reason: 'scrollIntoView should be called when in iframe',
      );
    });

    test('scrollIntoView is called in placeElement when in multi-view mode', () async {
      editingStrategySpy.debugIsInIframeOverride = false;
      debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: true));

      editingStrategySpy.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(editingStrategySpy.isEnabled, isTrue);

      editingStrategySpy.placeElement();

      expect(
        editingStrategySpy.scrollIntoViewCallCount,
        greaterThan(0),
        reason: 'scrollIntoView should be called when in multi-view mode',
      );
    });

    test('scrollIntoView is called when both iframe and multi-view are true', () async {
      editingStrategySpy.debugIsInIframeOverride = true;
      debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: true));

      editingStrategySpy.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(editingStrategySpy.isEnabled, isTrue);

      editingStrategySpy.placeElement();

      expect(
        editingStrategySpy.scrollIntoViewCallCount,
        greaterThan(0),
        reason: 'scrollIntoView should be called when both iframe and multi-view are true',
      );
    });

    test('scrollIntoView is NOT called when not embedded', () async {
      editingStrategySpy.debugIsInIframeOverride = false;
      debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: false));

      editingStrategySpy.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      expect(editingStrategySpy.isEnabled, isTrue);

      // See comment in the previous test.
      editingStrategySpy.placeElement();

      expect(
        editingStrategySpy.scrollIntoViewCallCount,
        equals(0),
        reason: 'scrollIntoView should NOT be called when not embedded',
      );
    });

    test('placeElement applies geometry before scrollIntoView', () async {
      editingStrategySpy.debugIsInIframeOverride = true;
      debugOverrideJsConfiguration(JsFlutterConfiguration(multiViewEnabled: false));

      editingStrategySpy.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      // Set geometry
      testTextEditing.acceptCommand(
        TextInputSetEditableSizeAndTransform(
          geometry: EditableTextGeometry(
            width: 200,
            height: 100,
            globalTransform: Matrix4.translationValues(50, 60, 0).storage,
          ),
        ),
        () {},
      );

      // IOSTextEditingStrategy does not apply geometry until placeElement is
      // called (it delays placement on iOS).
      editingStrategySpy.placeElement();

      // Verify geometry was applied.
      expect(editingStrategySpy.domElement!.style.width, '200px');
      expect(editingStrategySpy.domElement!.style.height, '100px');

      expect(
        editingStrategySpy.scrollIntoViewCallCount,
        greaterThan(0),
        reason: 'scrollIntoView should be called after geometry is applied',
      );
    });
  });

  group('Iframe detection utilities', () {
    tearDown(() {
      debugResetIframeDetectionCache();
    });

    test('DomWindow.parent property is accessible', () {
      // Test harness may run in an iframe; just verify the API is accessible.
      final DomWindow? parent = domWindow.parent;
      // parent is always a valid window (itself for top-level, parent for iframes)
      expect(parent, isNotNull);
    });

    test('isEmbeddedInIframe() returns consistent results', () {
      // Just verify the function works without throwing
      final bool result1 = isEmbeddedInIframe();
      final bool result2 = isEmbeddedInIframe();
      expect(result1, equals(result2), reason: 'Results should be cached');
    });

    test('debugSetIframeEmbeddingForTests overrides detection', () {
      debugSetIframeEmbeddingForTests(true);
      expect(isEmbeddedInIframe(), isTrue);

      debugSetIframeEmbeddingForTests(false);
      expect(isEmbeddedInIframe(), isFalse);

      debugResetIframeDetectionCache();
    });
  });

  group('DomElement.scrollIntoView', () {
    test('scrollIntoView can be called without options', () {
      final DomElement element = createDomElement('div');
      domDocument.body!.append(element);

      // Should not throw
      expect(() => element.scrollIntoView(), returnsNormally);

      element.remove();
    });

    test('scrollIntoView can be called with options', () {
      final DomElement element = createDomElement('div');
      domDocument.body!.append(element);

      // Should not throw
      expect(
        () => element.scrollIntoView(<String, dynamic>{'block': 'center', 'inline': 'nearest'}),
        returnsNormally,
      );

      element.remove();
    });
  });

  group('$HybridTextEditing', () {
    HybridTextEditing? textEditing;
    final spy = PlatformMessagesSpy();

    var clientId = 0;

    /// Emulates sending of a message by the framework to the engine.
    void sendFrameworkMessage(ByteData? message) {
      textEditing!.channel.handleTextInput(message, (ByteData? data) {});
    }

    /// Sends the necessary platform messages to activate a text field and show
    /// the keyboard.
    ///
    /// Returns the `clientId` used in the platform message.
    int showKeyboard({
      required String inputType,
      int? viewId,
      String? inputAction,
      bool decimal = false,
      bool isMultiline = false,
      bool autofillEnabled = true,
      bool enableInteractiveSelection = true,
    }) {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        ++clientId,
        createFlutterConfig(
          inputType,
          viewId: viewId,
          inputAction: inputAction,
          decimal: decimal,
          isMultiline: isMultiline,
          autofillEnabled: autofillEnabled,
          enableInteractiveSelection: enableInteractiveSelection,
        ),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      return clientId;
    }

    void hideKeyboard() {
      const hide = MethodCall('TextInput.hide');
      sendFrameworkMessage(codec.encodeMethodCall(hide));

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));
    }

    String? getEditingInputMode() {
      return textEditing!.strategy.domElement!.getAttribute('inputmode');
    }

    setUp(() {
      textEditing = HybridTextEditing();
      spy.setUp();
    });

    tearDown(() {
      spy.tearDown();
      if (textEditing!.isEditing) {
        textEditing!.stopEditing();
      }
      textEditing = null;
    });

    test('TextInput.requestAutofill', () async {
      const requestAutofill = MethodCall('TextInput.requestAutofill');
      sendFrameworkMessage(codec.encodeMethodCall(requestAutofill));

      //No-op and without crashing.
    });

    test('setClient, show, setEditingState, hide', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      // Editing shouldn't have started yet.
      expect(domDocument.activeElement, domDocument.body);

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      checkInputEditingState(textEditing!.strategy.domElement, '', 0, 0);

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      const hide = MethodCall('TextInput.hide');
      sendFrameworkMessage(codec.encodeMethodCall(hide));

      await waitForTextStrategyStopPropagation();

      expect(
        domDocument.activeElement,
        implicitViewRootElement,
        reason: 'Text editing should have stopped',
      );

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
    });

    test('setClient, setEditingState, show, clearClient', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      expect(
        domDocument.activeElement,
        domDocument.body,
        reason: 'Editing should not have started yet',
      );

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      await waitForTextStrategyStopPropagation();

      expect(
        domDocument.activeElement,
        implicitViewRootElement,
        reason: 'Text editing should have stopped',
      );

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
    });

    test('setClient, setEditingState, setSizeAndTransform, show - input element is put into the DOM Safari Desktop', () async {
      editingStrategy = SafariDesktopTextEditingStrategy(textEditing!);
      textEditing!.debugTextEditingStrategyOverride = editingStrategy;
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // Editing shouldn't have started yet.
      expect(domDocument.activeElement, domDocument.body);

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      expect(defaultTextEditingRoot.ownerDocument?.activeElement, textEditing!.strategy.domElement);
    }, skip: !isSafari);

    test('setClient, setEditingState, show, updateConfig, clearClient', () {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('text', readOnly: true),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final DomElement element = textEditing!.strategy.domElement!;
      expect(element.getAttribute('readonly'), 'readonly');

      // Update the read-only config.
      final updateConfig = MethodCall('TextInput.updateConfig', createFlutterConfig('text'));
      sendFrameworkMessage(codec.encodeMethodCall(updateConfig));

      expect(element.hasAttribute('readonly'), isFalse);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
    });

    test('Does not align content in autofill group elements', () {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('text'),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // Form elements
      {
        final DomHTMLFormElement formElement =
            textEditing!.configuration!.autofillGroup!.formElement!;
        expect(formElement.style.alignContent, isEmpty);

        // Should contain one <input type="text"> and one <input type="submit">
        expect(formElement.children, hasLength(2));

        final DomElement inputElement = formElement.children.first;
        expect(inputElement.style.alignContent, isEmpty);

        final DomElement submitElement = formElement.children.last;
        expect(submitElement.style.alignContent, isEmpty);
      }

      // Active element
      {
        final DomHTMLElement activeElement = textEditing!.strategy.activeDomElement;
        expect(activeElement.style.alignContent, isEmpty);
      }
    });

    test('focus and connection with blur', () async {
      // In all the desktop browsers we are keeping the connection
      // open, keep the text editing element focused if it receives a blur
      // event.
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      expect(
        defaultTextEditingRoot.ownerDocument?.activeElement,
        domDocument.body,
        reason: 'Editing should not have started yet',
      );

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);
      expect(textEditing!.isEditing, isTrue);

      // No connection close message sent.
      expect(spy.messages, hasLength(0));
      await Future<void>.delayed(Duration.zero);

      // DOM element still keeps the focus.
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, textEditing!.strategy.domElement);
    });

    test(
      'focus and disconnection with delaying blur in iOS',
      () async {
        final setClient = MethodCall('TextInput.setClient', <dynamic>[
          123,
          flutterSinglelineConfig,
        ]);
        sendFrameworkMessage(codec.encodeMethodCall(setClient));

        const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
          'text': 'abcd',
          'selectionBase': 2,
          'selectionExtent': 3,
          'composingBase': -1,
          'composingExtent': -1,
        });
        sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

        // Editing shouldn't have started yet.
        expect(defaultTextEditingRoot.ownerDocument?.activeElement, domDocument.body);

        const show = MethodCall('TextInput.show');
        sendFrameworkMessage(codec.encodeMethodCall(show));

        // The "setSizeAndTransform" message has to be here before we call
        // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
        // we don't put the input element into the DOM until we get its correct
        // dimensions from the framework.
        final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
          150,
          50,
          Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
        );
        sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

        checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);
        expect(textEditing!.isEditing, isTrue);

        // Delay for not to be a fast callback with blur.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        // DOM element is blurred.
        textEditing!.strategy.domElement!.blur();

        expect(spy.messages, hasLength(1));
        expect(spy.messages[0].channel, 'flutter/textinput');
        expect(spy.messages[0].methodName, 'TextInputClient.onConnectionClosed');
        await Future<void>.delayed(Duration.zero);
        // DOM element loses the focus.
        expect(defaultTextEditingRoot.ownerDocument?.activeElement, domDocument.body);
      },
      // Test on ios-safari only.
      skip:
          ui_web.browser.browserEngine != ui_web.BrowserEngine.webkit ||
          ui_web.browser.operatingSystem != ui_web.OperatingSystem.iOs,
    );

    test('finishAutofillContext closes connection no autofill element', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      // Editing shouldn't have started yet.
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, domDocument.body);

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      const finishAutofillContext = MethodCall('TextInput.finishAutofillContext', false);
      sendFrameworkMessage(codec.encodeMethodCall(finishAutofillContext));

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.onConnectionClosed');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
      ]);
      spy.messages.clear();
      // Input element is removed from DOM.
      expect(defaultTextEditingRoot.querySelectorAll('input'), hasLength(0));
    });

    test('finishAutofillContext removes form from DOM', () async {
      // Create a configuration with an AutofillGroup of four text fields.
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name', 'telephoneNumber'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The transform is changed. For example after a validation error, red
      // line appeared under the input field.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // Form is added to DOM.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
      // Form stays on the DOM until autofill context is finalized.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      expect(dormantForms, hasLength(1));

      const finishAutofillContext = MethodCall('TextInput.finishAutofillContext', false);
      sendFrameworkMessage(codec.encodeMethodCall(finishAutofillContext));

      // Form element is removed from DOM.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isEmpty);
      expect(dormantForms, hasLength(0));
    });

    test('finishAutofillContext with save submits forms', () async {
      // Create a configuration with an AutofillGroup of four text fields.
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name', 'telephoneNumber'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The transform is changed. For example after a validation error, red
      // line appeared under the input field.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // Form is added to DOM.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      final formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      final submittedForm = Completer<bool>();
      formElement.addEventListener(
        'submit',
        createDomEventListener((DomEvent event) => submittedForm.complete(true)),
      );

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      const finishAutofillContext = MethodCall('TextInput.finishAutofillContext', true);
      sendFrameworkMessage(codec.encodeMethodCall(finishAutofillContext));

      // `submit` action is called on form.
      await expectLater(await submittedForm.future, isTrue);
    });

    test('forms submits for focused input', () async {
      // Create a configuration with an AutofillGroup of four text fields.
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name', 'telephoneNumber'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The transform is changed. For example after a validation error, red
      // line appeared under the input field.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // Form is added to DOM.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      final formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      final submittedForm = Completer<bool>();
      formElement.addEventListener(
        'submit',
        createDomEventListener((DomEvent event) => submittedForm.complete(true)),
      );

      // Clear client is not called. The used requested context to be finalized.
      const finishAutofillContext = MethodCall('TextInput.finishAutofillContext', true);
      sendFrameworkMessage(codec.encodeMethodCall(finishAutofillContext));

      // Connection is closed by the engine.
      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.onConnectionClosed');

      // `submit` action is called on form.
      await expectLater(await submittedForm.future, isTrue);
      // Form element is removed from DOM.
      expect(defaultTextEditingRoot.querySelectorAll('form'), hasLength(0));
      expect(dormantForms, hasLength(0));
    });

    test('Moves the focus across input elements', () async {
      final focusinEvents = <DomEvent>[];
      final DomEventListener handleFocusIn = createDomEventListener((DomEvent event) {
        focusinEvents.add(event);
      });

      final setClient1 = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      final setClient2 = MethodCall('TextInput.setClient', <dynamic>[567, flutterSinglelineConfig]);
      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      const show = MethodCall('TextInput.show');
      const clearClient = MethodCall('TextInput.clearClient');

      domDocument.body!.addEventListener('focusin', handleFocusIn);
      sendFrameworkMessage(codec.encodeMethodCall(setClient1));
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));
      sendFrameworkMessage(codec.encodeMethodCall(show));
      final DomElement firstInput = textEditing!.strategy.domElement!;
      expect(domDocument.activeElement, firstInput);

      sendFrameworkMessage(codec.encodeMethodCall(setClient2));
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));
      sendFrameworkMessage(codec.encodeMethodCall(show));
      final DomElement secondInput = textEditing!.strategy.domElement!;
      expect(domDocument.activeElement, secondInput);
      expect(firstInput, isNot(secondInput));

      sendFrameworkMessage(codec.encodeMethodCall(clearClient));
      await waitForTextStrategyStopPropagation();
      domDocument.body!.removeEventListener('focusin', handleFocusIn);

      expect(focusinEvents, hasLength(3));
      expect(focusinEvents[0].target, firstInput);
      expect(focusinEvents[1].target, secondInput);
      expect(focusinEvents[2].target, implicitViewRootElement);
    });

    test('setClient, setEditingState, show, setClient', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      expect(
        domDocument.activeElement,
        domDocument.body,
        reason: 'Editing should not have started yet.',
      );

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      final setClient2 = MethodCall('TextInput.setClient', <dynamic>[567, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient2));

      await waitForTextStrategyStopPropagation();

      expect(
        domDocument.activeElement,
        implicitViewRootElement,
        reason: 'Receiving another client via setClient should stop editing, hence should remove the previous active element.',
      );

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);

      hideKeyboard();
    });

    test('setClient, setEditingState, show, setEditingState, clearClient', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      const setEditingState2 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'xyz',
        'selectionBase': 0,
        'selectionExtent': 2,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState2));

      // The second [setEditingState] should override the first one.
      checkInputEditingState(textEditing!.strategy.domElement, 'xyz', 0, 2);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
    });

    test('singleTextField Autofill: setClient, setEditingState, show, '
        'setSizeAndTransform, setEditingState, clearClient', () async {
      // Create a configuration with focused element has autofill hint.
      final Map<String, dynamic> flutterSingleAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterSingleAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // The second [setEditingState] should override the first one.
      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      final formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      // The form has one input element and one submit button.
      expect(formElement.childNodes, hasLength(2));

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
      // Form stays on the DOM until autofill context is finalized.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      expect(dormantForms, hasLength(1));
    });

    test('singleTextField Autofill setEditableSizeAndTransform preserves'
        'editing state', () async {
      // Create a configuration with focused element has autofill hint.
      final Map<String, dynamic> flutterSingleAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterSingleAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        10,
        10,
        Matrix4.translationValues(10.0, 10.0, 10.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final inputElement = textEditing!.strategy.domElement! as DomHTMLInputElement;
      expect(inputElement.value, 'abcd');
      if (!(ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit &&
          ui_web.browser.operatingSystem == ui_web.OperatingSystem.macOs)) {
        // In Safari Desktop Autofill menu appears as soon as an element is
        // focused, therefore the input element is only focused after the
        // location is received.
        expect(defaultTextEditingRoot.ownerDocument?.activeElement, inputElement);
        expect(inputElement.selectionStart, 2);
        expect(inputElement.selectionEnd, 3);
      }

      // The transform is changed. For example after a validation error, red
      // line appeared under the input field.
      final MethodCall updateSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(updateSizeAndTransform));

      // Check the element still has focus. User can keep editing.
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, textEditing!.strategy.domElement);

      // Check the cursor location is the same.
      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
      // Form stays on the DOM until autofill context is finalized.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      expect(dormantForms, hasLength(1));
    });

    test('multiTextField Autofill: setClient, setEditingState, show, '
        'setSizeAndTransform setEditingState, clearClient', () async {
      // Create a configuration with an AutofillGroup of four text fields.
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name', 'telephoneNumber'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // The second [setEditingState] should override the first one.
      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      final formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      // The form has 4 input elements and one submit button.
      expect(formElement.childNodes, hasLength(5));

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // Confirm that [HybridTextEditing] didn't send any messages.
      expect(spy.messages, isEmpty);
      // Form stays on the DOM until autofill context is finalized.
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      expect(dormantForms, hasLength(1));
    });

    test('TextInput.updateConfig preserves active autofill form', () async {
      final Map<String, dynamic> initialConfig = createFlutterConfig(
        'text',
        autofillHint: 'password',
        autofillHintsForFields: <String>['username', 'password'],
        obscureText: true,
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, initialConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'secret',
        'selectionBase': 6,
        'selectionExtent': 6,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.identity().storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final DefaultTextEditingStrategy strategy = textEditing!.strategy;
      expect(strategy.appendedToForm, isTrue);

      final EngineAutofillForm originalAutofillGroup = strategy.inputConfiguration.autofillGroup!;
      final DomHTMLFormElement originalForm = originalAutofillGroup.formElement!;
      final DomHTMLElement activeElement = strategy.activeDomElement;

      expect(originalForm.contains(activeElement), isTrue);

      // Simulates toggling obscureText (TextInput.updateConfig only describes
      // the focused field, omitting 'fields').
      final Map<String, dynamic> updatedConfig = createFlutterConfig(
        'text',
        autofillHint: 'password',
      );
      final updateConfig = MethodCall('TextInput.updateConfig', updatedConfig);
      sendFrameworkMessage(codec.encodeMethodCall(updateConfig));

      final EngineAutofillForm updatedAutofillGroup = strategy.inputConfiguration.autofillGroup!;
      expect(updatedAutofillGroup, same(originalAutofillGroup));
      expect(updatedAutofillGroup.formElement, same(originalForm));
      expect(originalForm.contains(activeElement), isTrue);

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));

      // The form must go dormant rather than having the DOM element removed.
      expect(dormantForms, hasLength(1));
      expect(dormantForms.values.single.formElement, same(originalForm));
      expect(originalForm.isConnected, isTrue);
    });

    test(
      'singleTextField Autofill: TextInput.updateConfig preserves form and allows dormancy',
      () async {
        final Map<String, dynamic> initialConfig = createFlutterConfig(
          'text',
          autofillHint: 'password',
          obscureText: true,
        );
        final setClient = MethodCall('TextInput.setClient', <dynamic>[123, initialConfig]);
        sendFrameworkMessage(codec.encodeMethodCall(setClient));

        const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
          'text': 'secret',
          'selectionBase': 6,
          'selectionExtent': 6,
          'composingBase': -1,
          'composingExtent': -1,
        });
        sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

        const show = MethodCall('TextInput.show');
        sendFrameworkMessage(codec.encodeMethodCall(show));

        final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
          150,
          50,
          Matrix4.identity().storage.toList(),
        );
        sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

        final DefaultTextEditingStrategy strategy = textEditing!.strategy;
        expect(strategy.appendedToForm, isTrue);

        final DomHTMLFormElement originalForm = strategy.focusedFormElement!;
        expect(originalForm.contains(strategy.activeDomElement), isTrue);

        // Toggle obscureText
        final Map<String, dynamic> updatedConfig = createFlutterConfig(
          'text',
          autofillHint: 'password',
        );
        final updateConfig = MethodCall('TextInput.updateConfig', updatedConfig);
        sendFrameworkMessage(codec.encodeMethodCall(updateConfig));

        expect(strategy.focusedFormElement, same(originalForm));

        const clearClient = MethodCall('TextInput.clearClient');
        sendFrameworkMessage(codec.encodeMethodCall(clearClient));

        expect(dormantForms, hasLength(1));
        expect(dormantForms.values.single.formElement, same(originalForm));
        expect(originalForm.isConnected, isTrue);
      },
    );

    test('autofill form remains reusable after TextInput.updateConfig', () async {
      final Map<String, dynamic> initialConfig = createFlutterConfig(
        'text',
        autofillHint: 'password',
        autofillHintsForFields: <String>['username', 'password'],
        obscureText: true,
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, initialConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.identity().storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final DefaultTextEditingStrategy strategy = textEditing!.strategy;
      final DomHTMLFormElement form = strategy.focusedFormElement!;

      // Toggle obscureText
      final Map<String, dynamic> updatedConfig = createFlutterConfig(
        'text',
        autofillHint: 'password',
      );
      final updateConfig = MethodCall('TextInput.updateConfig', updatedConfig);
      sendFrameworkMessage(codec.encodeMethodCall(updateConfig));

      // Blur
      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));
      expect(dormantForms, hasLength(1));

      // Refocus the same field with its full autofill configuration.
      final Map<String, dynamic> reconnectConfig = createFlutterConfig(
        'text',
        autofillHint: 'password',
        autofillHintsForFields: <String>['username', 'password'],
      );
      final setClientAgain = MethodCall('TextInput.setClient', <dynamic>[124, reconnectConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClientAgain));
      sendFrameworkMessage(codec.encodeMethodCall(show));
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // The dormant form is revived and reused.
      expect(dormantForms, hasLength(1));
      expect(strategy.focusedFormElement, same(form));
      expect(form.contains(strategy.activeDomElement), isTrue);
      expect(form.isConnected, isTrue);

      const finishAutofillContext = MethodCall('TextInput.finishAutofillContext', false);
      sendFrameworkMessage(codec.encodeMethodCall(finishAutofillContext));
      expect(dormantForms, isEmpty);
      expect(form.isConnected, isFalse);
    });

    test('No capitalization: setClient, setEditingState, show', () {
      final Map<String, dynamic> noCapitalizationConfig = createFlutterConfig('text');
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, noCapitalizationConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '',
        'selectionBase': 0,
        'selectionExtent': 0,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));
      spy.messages.clear();

      expect(
        textEditing!.strategy.domElement!.getAttribute('autocapitalize'),
        anyOf('off', 'none'),
      );

      spy.messages.clear();
      hideKeyboard();
    });

    test('All characters capitalization: setClient, setEditingState, show', () {
      final Map<String, dynamic> capitalizeCharactersConfig = createFlutterConfig(
        'text',
        textCapitalization: 'TextCapitalization.characters',
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        capitalizeCharactersConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '',
        'selectionBase': 0,
        'selectionExtent': 0,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));
      spy.messages.clear();

      expect(textEditing!.strategy.domElement!.getAttribute('autocapitalize'), 'characters');

      spy.messages.clear();
      hideKeyboard();
    });

    test('Sentences capitalization: setClient, setEditingState, show', () {
      final Map<String, dynamic> capitalizeSentencesConfig = createFlutterConfig(
        'text',
        textCapitalization: 'TextCapitalization.sentences',
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        capitalizeSentencesConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '',
        'selectionBase': 0,
        'selectionExtent': 0,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));
      spy.messages.clear();

      expect(textEditing!.strategy.domElement!.getAttribute('autocapitalize'), 'sentences');

      spy.messages.clear();
      hideKeyboard();
    });

    test('Words capitalization: setClient, setEditingState, show', () {
      final Map<String, dynamic> capitalizeWordsConfig = createFlutterConfig(
        'text',
        textCapitalization: 'TextCapitalization.words',
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, capitalizeWordsConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '',
        'selectionBase': 0,
        'selectionExtent': 0,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));
      spy.messages.clear();

      expect(textEditing!.strategy.domElement!.getAttribute('autocapitalize'), 'words');

      spy.messages.clear();
      hideKeyboard();
    });

    test(
      'setClient, setEditableSizeAndTransform, setStyle, setEditingState, show, clearClient',
      () {
        final setClient = MethodCall('TextInput.setClient', <dynamic>[
          123,
          flutterSinglelineConfig,
        ]);
        sendFrameworkMessage(codec.encodeMethodCall(setClient));

        final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
          150,
          50,
          Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
        );
        sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

        final MethodCall setStyle = configureSetStyleMethodCall(12, 'sans-serif', 4, 4, 1);
        sendFrameworkMessage(codec.encodeMethodCall(setStyle));

        const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
          'text': 'abcd',
          'selectionBase': 2,
          'selectionExtent': 3,
          'composingBase': -1,
          'composingExtent': -1,
        });
        sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

        const show = MethodCall('TextInput.show');
        sendFrameworkMessage(codec.encodeMethodCall(show));

        final DomElement domElement = textEditing!.strategy.domElement!;

        checkInputEditingState(domElement, 'abcd', 2, 3);

        // Check if the location and styling is correct.
        final DomRect boundingRect = domElement.getBoundingClientRect();
        expect(boundingRect.left, 10.0);
        expect(boundingRect.top, 20.0);
        expect(boundingRect.right, 160.0);
        expect(boundingRect.bottom, 70.0);
        expect(
          domElement.style.transform,
          'matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 20, 30, 1)',
        );
        expect(textEditing!.strategy.domElement!.style.font, '500 12px sans-serif');

        const clearClient = MethodCall('TextInput.clearClient');
        sendFrameworkMessage(codec.encodeMethodCall(clearClient));

        // Confirm that [HybridTextEditing] didn't send any messages.
        expect(spy.messages, isEmpty);
      },
      // TODO(mdebbar): https://github.com/flutter/flutter/issues/50590
      skip: ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit,
    );

    test(
      'setClient, show, setEditableSizeAndTransform, setStyle, setEditingState, clearClient',
      () {
        final setClient = MethodCall('TextInput.setClient', <dynamic>[
          123,
          flutterSinglelineConfig,
        ]);
        sendFrameworkMessage(codec.encodeMethodCall(setClient));

        const show = MethodCall('TextInput.show');
        sendFrameworkMessage(codec.encodeMethodCall(show));

        // The "setSizeAndTransform" message has to be here before we call
        // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
        // we don't put the input element into the DOM until we get its correct
        // dimensions from the framework.
        final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
          150,
          50,
          Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
        );
        sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

        final MethodCall setStyle = configureSetStyleMethodCall(12, 'sans-serif', 4, 4, 1);
        sendFrameworkMessage(codec.encodeMethodCall(setStyle));

        const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
          'text': 'abcd',
          'selectionBase': 2,
          'selectionExtent': 3,
          'composingBase': -1,
          'composingExtent': -1,
        });
        sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

        final DomHTMLElement domElement = textEditing!.strategy.domElement!;

        checkInputEditingState(domElement, 'abcd', 2, 3);

        // Check if the position is correct.
        final DomRect boundingRect = domElement.getBoundingClientRect();
        expect(boundingRect.left, 10.0);
        expect(boundingRect.top, 20.0);
        expect(boundingRect.right, 160.0);
        expect(boundingRect.bottom, 70.0);
        expect(
          domElement.style.transform,
          'matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 20, 30, 1)',
        );
        expect(textEditing!.strategy.domElement!.style.font, '500 12px sans-serif');

        // For `blink` and `webkit` browser engines the overlay would be hidden.
        if (ui_web.browser.browserEngine == ui_web.BrowserEngine.blink ||
            ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit) {
          expect(
            textEditing!.strategy.domElement!.classList.contains('transparentTextEditing'),
            isTrue,
          );
        } else {
          expect(
            textEditing!.strategy.domElement!.classList.contains('transparentTextEditing'),
            isFalse,
          );
        }

        const clearClient = MethodCall('TextInput.clearClient');
        sendFrameworkMessage(codec.encodeMethodCall(clearClient));
      },
      // TODO(mdebbar): https://github.com/flutter/flutter/issues/50590
      skip: ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit,
    );

    test(
      'input font set successfully with null fontWeightIndex',
      () {
        final setClient = MethodCall('TextInput.setClient', <dynamic>[
          123,
          flutterSinglelineConfig,
        ]);
        sendFrameworkMessage(codec.encodeMethodCall(setClient));

        final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
          150,
          50,
          Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
        );
        sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

        final MethodCall setStyle = configureSetStyleMethodCall(
          12,
          'sans-serif',
          4,
          null /* fontWeightIndex */,
          1,
        );
        sendFrameworkMessage(codec.encodeMethodCall(setStyle));

        const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
          'text': 'abcd',
          'selectionBase': 2,
          'selectionExtent': 3,
          'composingBase': -1,
          'composingExtent': -1,
        });
        sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

        const show = MethodCall('TextInput.show');
        sendFrameworkMessage(codec.encodeMethodCall(show));

        final DomHTMLElement domElement = textEditing!.strategy.domElement!;

        checkInputEditingState(domElement, 'abcd', 2, 3);

        // Check if the location and styling is correct.
        final DomRect boundingRect = domElement.getBoundingClientRect();
        expect(boundingRect.left, 10.0);
        expect(boundingRect.top, 20.0);
        expect(boundingRect.right, 160.0);
        expect(boundingRect.bottom, 70.0);
        expect(
          domElement.style.transform,
          'matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 20, 30, 1)',
        );
        expect(textEditing!.strategy.domElement!.style.font, '12px sans-serif');

        hideKeyboard();
      },
      // TODO(mdebbar): https://github.com/flutter/flutter/issues/50590
      skip: ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit,
    );

    test('Canonicalizes font family', () {
      showKeyboard(inputType: 'text');

      final DomHTMLElement input = textEditing!.strategy.domElement!;

      MethodCall setStyle;

      // Some browsers add spaces after commas in the DOM element's style object.
      // We remove them to match `canonicalizeFontFamily` which doesn't use spaces.
      setStyle = configureSetStyleMethodCall(12, 'sans-serif', 4, 4, 1);
      sendFrameworkMessage(codec.encodeMethodCall(setStyle));
      expect(input.style.fontFamily.replaceAll(', ', ','), canonicalizeFontFamily('sans-serif'));

      setStyle = configureSetStyleMethodCall(12, '.SF Pro Text', 4, 4, 1);
      sendFrameworkMessage(codec.encodeMethodCall(setStyle));
      expect(input.style.fontFamily.replaceAll(', ', ','), canonicalizeFontFamily('.SF Pro Text'));

      setStyle = configureSetStyleMethodCall(12, 'foo bar baz', 4, 4, 1);
      sendFrameworkMessage(codec.encodeMethodCall(setStyle));
      expect(input.style.fontFamily.replaceAll(', ', ','), canonicalizeFontFamily('foo bar baz'));

      hideKeyboard();
    });

    test('Applies lineHeight, letterSpacing, and wordSpacing', () {
      showKeyboard(inputType: 'multiline', isMultiline: true);
      final DomHTMLElement input = textEditing!.strategy.domElement!;

      const setStyle = MethodCall('TextInput.setStyle', <String, dynamic>{
        'fontSize': 12.0,
        'fontFamily': 'sans-serif',
        'textAlignIndex': 0,
        'textDirectionIndex': 0,
        'letterSpacing': 1.5,
        'wordSpacing': 2.5,
        'lineHeight': 16.0,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setStyle));

      expect(input.style.letterSpacing, '1.5px');
      expect(input.style.wordSpacing, '2.5px');
      expect(input.style.lineHeight, '16px');

      const setStyleDefault = MethodCall('TextInput.setStyle', <String, dynamic>{
        'fontSize': 12.0,
        'fontFamily': 'sans-serif',
        'textAlignIndex': 0,
        'textDirectionIndex': 0,
        // letterSpacing, wordSpacing, lineHeight missing/null
      });
      sendFrameworkMessage(codec.encodeMethodCall(setStyleDefault));

      expect(input.style.letterSpacing, '');
      expect(input.style.wordSpacing, '');
      expect(input.style.lineHeight, 'normal');

      hideKeyboard();
    });

    test('negative base offset and selection extent values in editing state is handled', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'xyz',
        'selectionBase': 1,
        'selectionExtent': 2,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      // Check if the selection range is correct.
      checkInputEditingState(textEditing!.strategy.domElement, 'xyz', 1, 2);

      const setEditingState2 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'xyz',
        'selectionBase': -1,
        'selectionExtent': -1,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState2));

      // The negative offset values are applied to the dom element as 0.
      checkInputEditingState(textEditing!.strategy.domElement, 'xyz', 0, 0);

      hideKeyboard();
    });

    test('Syncs the editing state back to Flutter', () {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterSinglelineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final input = textEditing!.strategy.domElement! as DomHTMLInputElement;

      input.value = 'something';
      input.dispatchEvent(createDomEvent('Event', 'input'));

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'text': 'something',
          'selectionBase': 9,
          'selectionExtent': 9,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);
      spy.messages.clear();

      input.setSelectionRange(2, 5);
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        final DomEvent keyup = createDomEvent('Event', 'keyup');
        textEditing!.strategy.domElement!.dispatchEvent(keyup);
      } else {
        domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      }

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'text': 'something',
          'selectionBase': 2,
          'selectionExtent': 5,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);
      spy.messages.clear();

      hideKeyboard();
    });

    test('Syncs the editing state back to Flutter - delta model', () {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('text', enableDeltaModel: true),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '',
        'selectionBase': -1,
        'selectionExtent': -1,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final input = textEditing!.strategy.domElement! as DomHTMLInputElement;

      input.value = 'something';
      input.dispatchEvent(createDomEvent('Event', 'input'));

      spy.messages.clear();

      input.setSelectionRange(2, 5);
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        final DomEvent keyup = createDomEvent('Event', 'keyup');
        textEditing!.strategy.domElement!.dispatchEvent(keyup);
      } else {
        domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      }

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingStateWithDeltas');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'deltas': <Map<String, dynamic>>[
            <String, dynamic>{
              'oldText': 'something',
              'deltaText': '',
              'deltaStart': -1,
              'deltaEnd': -1,
              'selectionBase': 2,
              'selectionExtent': 5,
              'composingBase': -1,
              'composingExtent': -1,
            },
          ],
        },
      ]);
      spy.messages.clear();

      hideKeyboard();
    });

    test('Supports deletion at inverted selection', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('text', enableDeltaModel: true),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'Hello world',
        'selectionBase': 9,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final input = textEditing!.strategy.domElement! as DomHTMLInputElement;

      final DomInputEvent testEvent = createDomInputEvent('beforeinput', <Object?, Object?>{
        'inputType': 'deleteContentBackward',
      });
      input.dispatchEvent(testEvent);

      final editingState = EditingState(text: 'Helld', baseOffset: 3, extentOffset: 3);
      editingState.applyToDomElement(input);
      input.dispatchEvent(createDomEvent('Event', 'input'));

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingStateWithDeltas');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'deltas': <Map<String, dynamic>>[
            <String, dynamic>{
              'oldText': 'Hello world',
              'deltaText': '',
              'deltaStart': 3,
              'deltaEnd': 9,
              'selectionBase': 3,
              'selectionExtent': 3,
              'composingBase': -1,
              'composingExtent': -1,
            },
          ],
        },
      ]);
      spy.messages.clear();

      hideKeyboard();
      // TODO(Renzo-Olivares): https://github.com/flutter/flutter/issues/134271
    }, skip: isSafari);

    test('Supports new line at inverted selection', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('text', enableDeltaModel: true),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'Hello world',
        'selectionBase': 9,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final input = textEditing!.strategy.domElement! as DomHTMLInputElement;

      final DomInputEvent testEvent = createDomInputEvent('beforeinput', <Object?, Object?>{
        'inputType': 'insertLineBreak',
      });
      input.dispatchEvent(testEvent);

      final editingState = EditingState(text: 'Hel\nld', baseOffset: 3, extentOffset: 3);
      editingState.applyToDomElement(input);
      input.dispatchEvent(createDomEvent('Event', 'input'));

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingStateWithDeltas');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'deltas': <Map<String, dynamic>>[
            <String, dynamic>{
              'oldText': 'Hello world',
              'deltaText': '\n',
              'deltaStart': 3,
              'deltaEnd': 9,
              'selectionBase': 3,
              'selectionExtent': 3,
              'composingBase': -1,
              'composingExtent': -1,
            },
          ],
        },
      ]);
      spy.messages.clear();

      hideKeyboard();
      // TODO(Renzo-Olivares): https://github.com/flutter/flutter/issues/134271
    }, skip: isSafari);

    test('multiTextField Autofill sync updates back to Flutter', () async {
      // Create a configuration with an AutofillGroup of four text fields.
      const hintForFirstElement = 'familyName';
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'email',
        autofillHintsForFields: <String>[
          hintForFirstElement,
          'email',
          'givenName',
          'telephoneNumber',
        ],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const setEditingState1 = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'abcd',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState1));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The second [setEditingState] should override the first one.
      checkInputEditingState(textEditing!.strategy.domElement, 'abcd', 2, 3);

      final formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      // The form has 4 input elements and one submit button.
      expect(formElement.childNodes, hasLength(5));

      // Autofill one of the form elements.
      final element = formElement.childNodes.toList()[0] as DomHTMLInputElement;
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        expect(element.name, BrowserAutofillHints.instance.flutterToEngine(hintForFirstElement));
      } else {
        expect(
          element.autocomplete,
          BrowserAutofillHints.instance.flutterToEngine(hintForFirstElement),
        );
      }
      element.value = 'something';
      element.dispatchEvent(createDomEvent('Event', 'input'));

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingStateWithTag');
      expect(spy.messages[0].methodArguments, <dynamic>[
        0, // Client ID
        <String, dynamic>{
          hintForFirstElement: <String, dynamic>{
            'text': 'something',
            'selectionBase': 9,
            'selectionExtent': 9,
            'composingBase': -1,
            'composingExtent': -1,
          },
        },
      ]);

      spy.messages.clear();
      hideKeyboard();
    });

    test('multiTextField Autofill preserves changed dormant values on wake', () async {
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'current-password'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      var formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      final passwordElement = formElement.childNodes.toList()[1] as DomHTMLInputElement;

      const clearClient = MethodCall('TextInput.clearClient');
      sendFrameworkMessage(codec.encodeMethodCall(clearClient));
      passwordElement.value = 'secret-password';
      spy.messages.clear();

      sendFrameworkMessage(codec.encodeMethodCall(setClient));
      sendFrameworkMessage(codec.encodeMethodCall(show));
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      formElement = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      final restoredPasswordElement = formElement.childNodes.toList()[1] as DomHTMLInputElement;
      expect(restoredPasswordElement.value, 'secret-password');
      final Iterable<PlatformMessage> autofillMessages = spy.messages.where(
        (PlatformMessage message) =>
            message.methodName == 'TextInputClient.updateEditingStateWithTag',
      );
      expect(autofillMessages, hasLength(1));
      expect(autofillMessages.single.channel, 'flutter/textinput');
      expect(autofillMessages.single.methodArguments, <dynamic>[
        0,
        <String, dynamic>{
          'current-password': <String, dynamic>{
            'text': 'secret-password',
            'selectionBase': 15,
            'selectionExtent': 15,
            'composingBase': -1,
            'composingExtent': -1,
          },
        },
      ]);
    });

    test('Multi-line mode also works', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterMultilineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      expect(
        defaultTextEditingRoot.ownerDocument?.activeElement,
        domDocument.body,
        reason: 'Editing should have not started yet',
      );

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final textarea = textEditing!.strategy.domElement! as DomHTMLTextAreaElement;
      checkTextAreaEditingState(textarea, '', 0, 0);

      // Can set editing state and preserve new lines.
      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': 'foo\nbar',
        'selectionBase': 2,
        'selectionExtent': 3,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));
      checkTextAreaEditingState(textarea, 'foo\nbar', 2, 3);

      textarea.value = 'something\nelse';

      textarea.dispatchEvent(createDomEvent('Event', 'input'));
      textarea.setSelectionRange(2, 5);
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        textEditing!.strategy.domElement!.dispatchEvent(createDomEvent('Event', 'keyup'));
      } else {
        domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      }

      // Two messages should've been sent. One for the 'input' event and one for
      // the 'selectionchange' event.
      expect(spy.messages, hasLength(2));

      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[0].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'text': 'something\nelse',
          'selectionBase': 14,
          'selectionExtent': 14,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);

      expect(spy.messages[1].channel, 'flutter/textinput');
      expect(spy.messages[1].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[1].methodArguments, <dynamic>[
        123, // Client ID
        <String, dynamic>{
          'text': 'something\nelse',
          'selectionBase': 2,
          'selectionExtent': 5,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);
      spy.messages.clear();

      const hide = MethodCall('TextInput.hide');
      sendFrameworkMessage(codec.encodeMethodCall(hide));

      await waitForTextStrategyStopPropagation();

      expect(
        domDocument.activeElement,
        implicitViewRootElement,
        reason: 'Text editing should have stopped',
      );

      // Confirm that [HybridTextEditing] didn't send any more messages.
      expect(spy.messages, isEmpty);
    });

    test('none mode works', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('none'),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      expect(textEditing!.strategy.domElement!.tagName, 'INPUT');
      expect(getEditingInputMode(), 'none');
    });

    test('none multiline mode works', () async {
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        createFlutterConfig('none', isMultiline: true),
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList(),
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      expect(textEditing!.strategy.domElement!.tagName, 'TEXTAREA');
      expect(getEditingInputMode(), 'none');
    });

    test('sets correct input type in Android', () {
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.android;
      ui_web.browser.debugBrowserEngineOverride = ui_web.BrowserEngine.blink;

      /// During initialization [HybridTextEditing] will pick the correct
      /// text editing strategy for [OperatingSystem.android].
      textEditing = HybridTextEditing();

      showKeyboard(inputType: 'text');
      expect(getEditingInputMode(), null);

      showKeyboard(inputType: 'number');
      expect(getEditingInputMode(), 'numeric');

      showKeyboard(inputType: 'number');
      expect(getEditingInputMode(), 'numeric');

      showKeyboard(inputType: 'number', decimal: true);
      expect(getEditingInputMode(), 'decimal');

      showKeyboard(inputType: 'phone');
      expect(getEditingInputMode(), 'tel');

      showKeyboard(inputType: 'emailAddress');
      expect(getEditingInputMode(), 'email');

      showKeyboard(inputType: 'url');
      expect(getEditingInputMode(), 'url');

      showKeyboard(inputType: 'none');
      expect(getEditingInputMode(), 'none');
      expect(textEditing!.strategy.domElement!.tagName, 'INPUT');

      showKeyboard(inputType: 'none', isMultiline: true);
      expect(getEditingInputMode(), 'none');
      expect(textEditing!.strategy.domElement!.tagName, 'TEXTAREA');

      hideKeyboard();
    });

    test('sets correct input type on desktop Linux (e.g. Android Desktop site)', () {
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.linux;
      ui_web.browser.debugBrowserEngineOverride = ui_web.BrowserEngine.blink;

      textEditing = HybridTextEditing();

      showKeyboard(inputType: 'text');
      expect(getEditingInputMode(), isNull);

      showKeyboard(inputType: 'number');
      expect(getEditingInputMode(), 'numeric');

      showKeyboard(inputType: 'number', decimal: true);
      expect(getEditingInputMode(), 'decimal');

      showKeyboard(inputType: 'phone');
      expect(getEditingInputMode(), 'tel');

      showKeyboard(inputType: 'emailAddress');
      expect(getEditingInputMode(), 'email');

      showKeyboard(inputType: 'url');
      expect(getEditingInputMode(), 'url');

      showKeyboard(inputType: 'none');
      expect(getEditingInputMode(), 'none');

      hideKeyboard();
    });

    test('sets correct input type for Firefox on Android', () {
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.android;
      ui_web.browser.debugBrowserEngineOverride = ui_web.BrowserEngine.firefox;

      /// During initialization [HybridTextEditing] will pick the correct
      /// text editing strategy for [OperatingSystem.android].
      textEditing = HybridTextEditing();

      showKeyboard(inputType: 'text');
      expect(getEditingInputMode(), null);

      showKeyboard(inputType: 'number');
      expect(getEditingInputMode(), 'numeric');

      showKeyboard(inputType: 'number');
      expect(getEditingInputMode(), 'numeric');

      showKeyboard(inputType: 'number', decimal: true);
      expect(getEditingInputMode(), 'decimal');

      showKeyboard(inputType: 'phone');
      expect(getEditingInputMode(), 'tel');

      showKeyboard(inputType: 'emailAddress');
      expect(getEditingInputMode(), 'email');

      showKeyboard(inputType: 'url');
      expect(getEditingInputMode(), 'url');

      showKeyboard(inputType: 'none');
      expect(getEditingInputMode(), 'none');

      hideKeyboard();
    });

    test('prevent mouse events on Android', () {
      // Regression test for https://github.com/flutter/flutter/issues/124483.
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.android;
      ui_web.browser.debugBrowserEngineOverride = ui_web.BrowserEngine.blink;

      /// During initialization [HybridTextEditing] will pick the correct
      /// text editing strategy for [OperatingSystem.android].
      textEditing = HybridTextEditing();

      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, flutterMultilineConfig]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      // Editing shouldn't have started yet.
      expect(defaultTextEditingRoot.ownerDocument?.activeElement, domDocument.body);

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      // The "setSizeAndTransform" message has to be here before we call
      // checkInputEditingState, since on some platforms (e.g. Desktop Safari)
      // we don't put the input element into the DOM until we get its correct
      // dimensions from the framework.
      final List<double> transform = Matrix4.translationValues(10.0, 20.0, 30.0).storage.toList();
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        150,
        50,
        transform,
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final textarea = textEditing!.strategy.domElement! as DomHTMLTextAreaElement;
      checkTextAreaEditingState(textarea, '', 0, 0);

      // Can set editing state and preserve new lines.
      const setEditingState = MethodCall('TextInput.setEditingState', <String, dynamic>{
        'text': '1\n2\n3\n4\n',
        'selectionBase': 8,
        'selectionExtent': 8,
        'composingBase': -1,
        'composingExtent': -1,
      });
      sendFrameworkMessage(codec.encodeMethodCall(setEditingState));
      checkTextAreaEditingState(textarea, '1\n2\n3\n4\n', 8, 8);

      // 'mousedown' event should be prevented.
      final DomEvent event = createDomEvent('Event', 'mousedown');
      textarea.dispatchEvent(event);
      expect(event.defaultPrevented, isTrue);

      hideKeyboard();
    });

    test('sets correct input type in iOS', () {
      // Test on ios-safari only.
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit &&
          ui_web.browser.operatingSystem == ui_web.OperatingSystem.iOs) {
        /// During initialization [HybridTextEditing] will pick the correct
        /// text editing strategy for [OperatingSystem.iOs].
        textEditing = HybridTextEditing();

        showKeyboard(inputType: 'text');
        expect(getEditingInputMode(), null);

        showKeyboard(inputType: 'number');
        expect(getEditingInputMode(), 'numeric');

        showKeyboard(inputType: 'number');
        expect(getEditingInputMode(), 'numeric');

        showKeyboard(inputType: 'number', decimal: true);
        expect(getEditingInputMode(), 'decimal');

        showKeyboard(inputType: 'phone');
        expect(getEditingInputMode(), 'tel');

        showKeyboard(inputType: 'emailAddress');
        expect(getEditingInputMode(), 'email');

        showKeyboard(inputType: 'url');
        expect(getEditingInputMode(), 'url');

        showKeyboard(inputType: 'none');
        expect(getEditingInputMode(), 'none');
        expect(textEditing!.strategy.domElement!.tagName, 'INPUT');

        showKeyboard(inputType: 'none', isMultiline: true);
        expect(getEditingInputMode(), 'none');
        expect(textEditing!.strategy.domElement!.tagName, 'TEXTAREA');

        hideKeyboard();
      }
    });

    test('sends the correct input action as a platform message', () {
      final int clientId = showKeyboard(inputType: 'text', inputAction: 'TextInputAction.next');

      // There should be no input action yet.
      expect(lastInputAction, isNull);

      dispatchKeyboardEvent(textEditing!.strategy.domElement!, 'keydown', keyCode: _kReturnKeyCode);

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.performAction');
      expect(spy.messages[0].methodArguments, <dynamic>[clientId, 'TextInputAction.next']);
    });

    test('sends input action in multi-line mode', () {
      showKeyboard(inputType: 'multiline', inputAction: 'TextInputAction.next');

      final DomKeyboardEvent event = dispatchKeyboardEvent(
        textEditing!.strategy.domElement!,
        'keydown',
        keyCode: _kReturnKeyCode,
      );

      // Input action is sent as a platform message.
      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.performAction');
      expect(spy.messages[0].methodArguments, <dynamic>[clientId, 'TextInputAction.next']);
      // And default behavior of keyboard event should have been prevented.
      // Only TextInputAction.newline should not prevent default behavior
      // for a multiline field.
      expect(event.defaultPrevented, isTrue);
    });

    test('inserts element in the correct view', () async {
      final DomElement host = createDomElement('div');
      domDocument.body!.append(host);
      final view = EngineFlutterView(dispatcher, host);
      dispatcher.viewManager.registerView(view);

      textEditing = HybridTextEditing();
      showKeyboard(inputType: 'text', viewId: view.viewId);
      // The Safari strategy doesn't insert the input element into the DOM until
      // it has received the geometry information.
      final List<double> transform = Matrix4.identity().storage.toList();
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        10,
        10,
        transform,
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final DomElement input = textEditing!.strategy.domElement!;

      // Input is appended to the right view.
      expect(view.dom.textEditingHost.contains(input), isTrue);

      // Cleanup.
      hideKeyboard();
      dispatcher.viewManager.unregisterView(view.viewId);
      view.dispose();
      host.remove();
    });

    test('moves element to correct view', () {
      final DomElement host1 = createDomElement('div');
      domDocument.body!.append(host1);
      final view1 = EngineFlutterView(dispatcher, host1);
      dispatcher.viewManager.registerView(view1);

      final DomElement host2 = createDomElement('div');
      domDocument.body!.append(host2);
      final view2 = EngineFlutterView(dispatcher, host2);
      dispatcher.viewManager.registerView(view2);

      textEditing = HybridTextEditing();
      showKeyboard(inputType: 'text', viewId: view1.viewId, autofillEnabled: false);

      final DomElement input = textEditing!.strategy.domElement!;

      // Input is appended to view1.
      expect(view1.dom.textEditingHost.contains(input), isTrue);

      sendFrameworkMessage(
        codec.encodeMethodCall(
          MethodCall(
            'TextInput.updateConfig',
            createFlutterConfig('text', viewId: view2.viewId, autofillEnabled: false),
          ),
        ),
      );

      // The input element is the same (no new element was created), but it has
      // moved to view2.
      expect(textEditing!.strategy.domElement, input);
      expect(view2.dom.textEditingHost.contains(input), isTrue);

      // Cleanup.
      hideKeyboard();
      dispatcher.viewManager.unregisterView(view1.viewId);
      view1.dispose();
      dispatcher.viewManager.unregisterView(view2.viewId);
      view2.dispose();
      host1.remove();
      host2.remove();
    });

    test('places autofill form in the correct view', () async {
      final DomElement host = createDomElement('div');
      domDocument.body!.append(host);
      final view = EngineFlutterView(dispatcher, host);
      dispatcher.viewManager.registerView(view);

      textEditing = HybridTextEditing();

      // Create a configuration with an AutofillGroup of three text fields.
      final Map<String, dynamic> flutterMultiAutofillElementConfig = createFlutterConfig(
        'text',
        viewId: view.viewId,
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[
        123,
        flutterMultiAutofillElementConfig,
      ]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));
      // The Safari strategy doesn't insert the input element into the DOM until
      // it has received the geometry information.
      final List<double> transform = Matrix4.identity().storage.toList();
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        10,
        10,
        transform,
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final DomElement input = textEditing!.strategy.domElement!;
      final DomElement form = textEditing!.configuration!.autofillGroup!.formElement!;

      // Input and form are appended to the right view.
      expect(view.dom.textEditingHost.contains(input), isTrue);
      expect(view.dom.textEditingHost.contains(form), isTrue);

      // Cleanup.
      hideKeyboard();
      dispatcher.viewManager.unregisterView(view.viewId);
      view.dispose();
      host.remove();
    });

    test('moves autofill form to the correct view', () async {
      final DomElement host1 = createDomElement('div');
      domDocument.body!.append(host1);
      final view1 = EngineFlutterView(dispatcher, host1);
      dispatcher.viewManager.registerView(view1);

      final DomElement host2 = createDomElement('div');
      domDocument.body!.append(host2);
      final view2 = EngineFlutterView(dispatcher, host2);
      dispatcher.viewManager.registerView(view2);

      textEditing = HybridTextEditing();

      // Create a configuration with an AutofillGroup of three text fields.
      final Map<String, dynamic> autofillConfig1 = createFlutterConfig(
        'text',
        viewId: view1.viewId,
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name'],
      );
      final setClient = MethodCall('TextInput.setClient', <dynamic>[123, autofillConfig1]);
      sendFrameworkMessage(codec.encodeMethodCall(setClient));

      const show = MethodCall('TextInput.show');
      sendFrameworkMessage(codec.encodeMethodCall(show));

      final DomElement input = textEditing!.strategy.domElement!;
      final DomElement form = textEditing!.configuration!.autofillGroup!.formElement!;

      // Input and form are appended to view1.
      expect(view1.dom.textEditingHost.contains(input), isTrue);
      expect(view1.dom.textEditingHost.contains(form), isTrue);

      // Move the input and form to view2.
      final Map<String, dynamic> autofillConfig2 = createFlutterConfig(
        'text',
        viewId: view2.viewId,
        autofillHint: 'username',
        autofillHintsForFields: <String>['username', 'email', 'name'],
      );
      sendFrameworkMessage(
        codec.encodeMethodCall(MethodCall('TextInput.updateConfig', autofillConfig2)),
      );

      // Input and form are in view2.
      expect(view2.dom.textEditingHost.contains(input), isTrue);
      expect(view2.dom.textEditingHost.contains(form), isTrue);

      // Cleanup.
      hideKeyboard();
      dispatcher.viewManager.unregisterView(view1.viewId);
      view1.dispose();
      dispatcher.viewManager.unregisterView(view2.viewId);
      view2.dispose();
      host1.remove();
      host2.remove();
      // TODO(mdebbar): Autofill forms don't get updated in the current system.
      //                https://github.com/flutter/flutter/issues/145101
    }, skip: true);

    test('Collapses selections if interactive selection disabled', () {
      final int clientId = showKeyboard(inputType: 'text', enableInteractiveSelection: false);

      // The Safari strategy doesn't insert the input element into the DOM until
      // it has received the geometry information.
      final List<double> transform = Matrix4.identity().storage.toList();
      final MethodCall setSizeAndTransform = configureSetSizeAndTransformMethodCall(
        10,
        10,
        transform,
      );
      sendFrameworkMessage(codec.encodeMethodCall(setSizeAndTransform));

      final input = textEditing!.strategy.domElement! as DomHTMLInputElement;

      input.value = 'something';
      input.dispatchEvent(createDomEvent('Event', 'input'));

      spy.messages.clear();

      // Forward selection collapses at the end.
      input.setSelectionRange(2, 5, 'forward');
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        final DomEvent keyup = createDomEvent('Event', 'keyup');
        textEditing!.strategy.domElement!.dispatchEvent(keyup);
      } else {
        domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      }

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[0].methodArguments, <dynamic>[
        clientId,
        <String, dynamic>{
          'text': 'something',
          'selectionBase': 5,
          'selectionExtent': 5,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);
      spy.messages.clear();

      // Backward selection collapses at the start.
      input.setSelectionRange(2, 5, 'backward');
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        final DomEvent keyup = createDomEvent('Event', 'keyup');
        textEditing!.strategy.domElement!.dispatchEvent(keyup);
      } else {
        domDocument.dispatchEvent(createDomEvent('Event', 'selectionchange'));
      }

      expect(spy.messages, hasLength(1));
      expect(spy.messages[0].channel, 'flutter/textinput');
      expect(spy.messages[0].methodName, 'TextInputClient.updateEditingState');
      expect(spy.messages[0].methodArguments, <dynamic>[
        clientId,
        <String, dynamic>{
          'text': 'something',
          'selectionBase': 2,
          'selectionExtent': 2,
          'composingBase': -1,
          'composingExtent': -1,
        },
      ]);
      spy.messages.clear();

      hideKeyboard();
    });

    tearDown(() {
      clearForms();
    });
  });

  group('placeElement() when placeForm() disables the strategy', () {
    late HybridTextEditing owner;

    setUp(() {
      owner = HybridTextEditing();
    });

    tearDown(clearForms);

    /// A configuration whose autofill group owns the editing element, which is
    /// what makes `placeElement()` go through `placeForm()`.
    InputConfiguration autofillGroupConfig() {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['username', 'password'],
        <String>['field1', 'field2'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      return InputConfiguration(
        viewId: kImplicitViewId,
        autofill: AutofillInfo.fromFrameworkMessage(focusedAutofillMap),
        autofillGroup: EngineAutofillForm.fromFrameworkMessage(
          kImplicitViewId,
          focusedAutofillMap,
          fields,
        ),
      );
    }

    test('$GloballyPositionedTextEditingStrategy places the element on the first enable', () {
      // initializeTextEditing() places the element before it sets isEnabled, so
      // the check after placeForm() must let placeElement() reach the focus.
      final strategy = GlobalStrategyRecordingFocus(owner);
      owner.debugTextEditingStrategyOverride = strategy;
      strategy.enable(autofillGroupConfig(), onChange: (_, _) {}, onAction: (_) {});

      expect(strategy.focusedBeforeEnabled, isTrue);
      strategy.disable();
    });

    test('$GloballyPositionedTextEditingStrategy does not throw', () {
      final strategy = GlobalStrategyDisablingInPlaceForm(owner);
      owner.debugTextEditingStrategyOverride = strategy;
      strategy.enable(autofillGroupConfig(), onChange: (_, _) {}, onAction: (_) {});
      expect(strategy.isEnabled, isTrue);

      strategy.disableOnNextPlaceForm = true;
      expect(strategy.placeElement, returnsNormally);

      // The blur won: the strategy stays disabled and nothing resurrected the
      // element behind its back.
      expect(strategy.isEnabled, isFalse);
      expect(strategy.domElement, isNull);
    });

    test('$SafariDesktopTextEditingStrategy does not throw', () {
      final strategy = SafariDesktopStrategyDisablingInPlaceForm(owner);
      owner.debugTextEditingStrategyOverride = strategy;
      strategy.enable(autofillGroupConfig(), onChange: (_, _) {}, onAction: (_) {});
      expect(strategy.isEnabled, isTrue);

      strategy.disableOnNextPlaceForm = true;
      expect(strategy.placeElement, returnsNormally);

      expect(strategy.isEnabled, isFalse);
      expect(strategy.domElement, isNull);
    });
  });

  group('EngineAutofillForm', () {
    test('applies a programmatic change to a non-focused field instead of reverting it', () {
      // A programmatic framework update to a non-focused autofill field must win
      // over the stale DOM value, and must not be mistaken for a browser
      // autofill. See the review on https://github.com/flutter/flutter/pull/187459.
      Map<String, Object?> field(String hint, String id, String text) => <String, Object?>{
        'inputType': <String, Object?>{
          'name': 'TextInputType.text',
          'signed': null,
          'decimal': null,
        },
        'textCapitalization': 'TextCapitalization.none',
        'autofill': <String, dynamic>{
          'uniqueIdentifier': id,
          'hints': <String>[hint],
          'editingValue': <String, dynamic>{
            'text': text,
            'selectionBase': 0,
            'selectionExtent': 0,
            'selectionAffinity': 'TextAffinity.downstream',
            'selectionIsDirectional': false,
            'composingBase': -1,
            'composingExtent': -1,
          },
        },
      };

      final spy = PlatformMessagesSpy();
      spy.setUp();
      try {
        // Form 1: the non-focused password field holds 'pw-v1'.
        final fields1 = <Map<String, Object?>>[
          field('username', 'field1', 'user'),
          field('password', 'field2', 'pw-v1'),
        ];
        final focusedMap1 = fields1.first['autofill']! as Map<String, Object?>;
        final EngineAutofillForm form1 = EngineAutofillForm.fromFrameworkMessage(
          kImplicitViewId,
          focusedMap1,
          fields1,
        )!;
        form1.wakeUp(createDomHTMLInputElement(), AutofillInfo.fromFrameworkMessage(focusedMap1));
        final passwordElement = form1.elements['field2']! as DomHTMLInputElement;
        expect(passwordElement.value, 'pw-v1');
        form1.goDormant();

        // The app programmatically changes the password to 'pw-v2'. A new config
        // arrives as a new form that reuses the dormant one.
        final fields2 = <Map<String, Object?>>[
          field('username', 'field1', 'user'),
          field('password', 'field2', 'pw-v2'),
        ];
        final focusedMap2 = fields2.first['autofill']! as Map<String, Object?>;
        final EngineAutofillForm form2 = EngineAutofillForm.fromFrameworkMessage(
          kImplicitViewId,
          focusedMap2,
          fields2,
        )!;
        spy.messages.clear();
        form2.wakeUp(createDomHTMLInputElement(), AutofillInfo.fromFrameworkMessage(focusedMap2));

        // The DOM must reflect the app's new value, not revert to 'pw-v1', and we
        // must not forward the stale value as if the browser had autofilled it.
        final reusedPassword = form2.elements['field2']! as DomHTMLInputElement;
        expect(reusedPassword.value, 'pw-v2');
        expect(
          spy.messages.where((m) => m.methodName == 'TextInputClient.updateEditingStateWithTag'),
          isEmpty,
        );
      } finally {
        spy.tearDown();
        clearForms();
      }
    });

    test('validate multi element form', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['username', 'password', 'newPassword'],
        <String>['field1', 'field2', 'field3'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      expect(autofillForm.formIdentifier, 'field1*field2*field3');

      // Elements are not created yet, until the form is woken up.
      expect(autofillForm.elements, isEmpty);
      expect(autofillForm.items, hasLength(3));
      expect(autofillForm.formElement, isNull);

      final focusedAutofill = AutofillInfo.fromFrameworkMessage(focusedAutofillMap);
      final focusedElement = createDomElement('input') as DomHTMLInputElement;

      autofillForm.wakeUp(focusedElement, focusedAutofill);

      // Number of elements if number of fields sent to the constructor minus
      // one (for the focused text element).
      expect(autofillForm.elements, hasLength(3));
      expect(autofillForm.items, hasLength(3));
      expect(autofillForm.formElement, isNotNull);

      final DomHTMLFormElement form = autofillForm.formElement!;
      // Note that we also add a submit button. Therefore the form element has
      // 4 child nodes.
      expect(form.childNodes, hasLength(4));

      final usernameElement = form.childNodes.toList()[0] as DomHTMLInputElement;
      expect(usernameElement, focusedElement);

      final passwordElement = form.childNodes.toList()[1] as DomHTMLInputElement;
      // Autofill value is applied to the element.
      expect(passwordElement.name, BrowserAutofillHints.instance.flutterToEngine('password'));
      expect(passwordElement.id, BrowserAutofillHints.instance.flutterToEngine('password'));
      expect(passwordElement.type, 'password');
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        expect(passwordElement.name, BrowserAutofillHints.instance.flutterToEngine('password'));
      } else {
        expect(
          passwordElement.autocomplete,
          BrowserAutofillHints.instance.flutterToEngine('password'),
        );
      }

      // Editing state is applied to the element.
      expect(passwordElement.value, 'Test');
      // Without semantics, password manager extensions fill these elements,
      // and some skip elements hidden from assistive technology. Keep them out
      // of the sequential focus order via tabIndex = -1 so keyboard/IME focus
      // traversal cannot land on them.
      expect(passwordElement.getAttribute('aria-hidden'), isNull);
      expect(passwordElement.tabIndex, -1);
      // When we only set the `value` without changing selection, the browser
      // automatically sets the selection to the end of the value.
      expect(passwordElement.selectionStart, 4);
      expect(passwordElement.selectionEnd, 4);

      // Element is hidden.
      final DomCSSStyleDeclaration css = passwordElement.style;
      expect(css.color, 'transparent');
      expect(css.backgroundColor, 'transparent');

      // For `blink` and `webkit` browser engines the overlay would be hidden.
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.blink ||
          ui_web.browser.browserEngine == ui_web.BrowserEngine.webkit) {
        expect(passwordElement.classList.contains('transparentTextEditing'), isTrue);
      } else {
        expect(passwordElement.classList.contains('transparentTextEditing'), isFalse);
      }
    });

    test('validate multi element form ids sorted for form id', () {
      final List<dynamic> fields = createFieldValues(
        <String>['username', 'password', 'newPassword'],
        <String>['zzyyxx', 'aabbcc', 'jjkkll'],
      );
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        createAutofillInfo('username', 'field1'),
        fields,
      )!;

      expect(autofillForm.formIdentifier, 'aabbcc*jjkkll*zzyyxx');
    });

    test('form wakeUp and goDormant', () {
      expect(defaultTextEditingRoot.querySelectorAll('form'), isEmpty);

      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['username', 'password', 'newPassword'],
        <String>['field1', 'fields2', 'field3'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      final focusedAutofill = AutofillInfo.fromFrameworkMessage(focusedAutofillMap);
      autofillForm.wakeUp(testInputElement, focusedAutofill);

      // The focused element is appended to the form. The form also has the submit button
      // so in total it should have 4 elements.
      final DomHTMLFormElement form = autofillForm.formElement!;
      expect(form.childNodes, hasLength(4));

      final formOnDom = defaultTextEditingRoot.querySelector('form')! as DomHTMLFormElement;
      // Form is attached to the DOM.
      expect(form, formOnDom);

      autofillForm.goDormant();
      expect(defaultTextEditingRoot.querySelectorAll('form'), isNotEmpty);
      expect(dormantForms, hasLength(1));
      expect(dormantForms, {autofillForm.formIdentifier: autofillForm});

      final EngineAutofillForm autofillForm2 = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      expect(autofillForm2.formElement, isNull);
      expect(autofillForm2.elements, isEmpty);

      // The form identifier should be the same.
      expect(autofillForm2.formIdentifier, autofillForm.formIdentifier);

      // Waking up should reuse elements from the dormant form.
      autofillForm2.wakeUp(testInputElement, focusedAutofill);
      expect(autofillForm2.formElement, autofillForm.formElement);
      expect(autofillForm2.elements, autofillForm.elements);
    });

    test('Validate single element form', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['username'],
        <String>['field1'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;

      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      expect(autofillForm.elements, isEmpty);
      expect(autofillForm.items, hasLength(1));
      expect(autofillForm.items, contains('field1'));
      expect(autofillForm.items['field1']!.autofillInfo.autofillHint, 'username');
      expect(autofillForm.formElement, isNull);

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      final focusedAutofill = AutofillInfo.fromFrameworkMessage(focusedAutofillMap);
      autofillForm.wakeUp(testInputElement, focusedAutofill);

      // The focused element is the only field. Form should have a single element after
      // the initialization.
      expect(autofillForm.elements, hasLength(1));
      expect(autofillForm.elements, contains('field1'));
      expect(autofillForm.items, hasLength(1));
      expect(autofillForm.items, contains('field1'));
      expect(autofillForm.items['field1']!.autofillInfo.autofillHint, 'username');
      expect(autofillForm.formElement, isNotNull);

      final DomHTMLFormElement form = autofillForm.formElement!;
      // Submit button is added to the form.
      expect(form.childNodes, hasLength(2));
      final inputElement = form.childNodes.toList().last as DomHTMLInputElement;
      expect(inputElement.type, 'submit');
      expect(inputElement.tabIndex, -1, reason: 'The input should not be reachable by keyboard');

      // The submit button should have class `submitBtn`.
      expect(inputElement.className, 'submitBtn');
    });

    test('Return null if no focused element', () {
      final List<dynamic> fields = createFieldValues(<String>['username'], <String>['field1']);
      final EngineAutofillForm? autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        null,
        fields,
      );

      expect(autofillForm, isNull);
    });

    test('wakeUp() should place element in correct position', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['email', 'username', 'password'],
        <String>['field1', 'field2', 'field3'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      expect(autofillForm.formElement, isNull);
      expect(autofillForm.elements, isEmpty);

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      testInputElement.name = 'email';
      final focusedAutofill = AutofillInfo.fromFrameworkMessage(focusedAutofillMap);
      autofillForm.wakeUp(testInputElement, focusedAutofill);

      expect(autofillForm.elements['field1'], testInputElement);
      expect(autofillForm.items['field1']!.autofillInfo.autofillHint, focusedAutofill.autofillHint);
      expect(
        autofillForm.items['field1']!.autofillInfo.uniqueIdentifier,
        focusedAutofill.uniqueIdentifier,
      );

      final formChildNodes =
          autofillForm.formElement!.childNodes.toList() as List<DomHTMLInputElement>;

      // email node should be placed before username
      expect(formChildNodes, hasLength(4));
      expect(formChildNodes[0].name, 'email');
      expect(formChildNodes[0], testInputElement);
      expect(formChildNodes[1].name, 'username');
      expect(formChildNodes[2].name, 'current-password');
      expect(formChildNodes[3].type, 'submit');
    });

    test('multiple wakeUp() calls', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['email', 'password'],
        <String>['field1', 'field2'],
      );
      final emailAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final passwordAutofillMap = fields.last['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        emailAutofillMap,
        fields,
      )!;

      expect(autofillForm.formElement, isNull);
      expect(autofillForm.elements, isEmpty);

      final emailFocusedElement = createDomElement('input') as DomHTMLInputElement;
      final emailAutofill = AutofillInfo.fromFrameworkMessage(emailAutofillMap);
      autofillForm.wakeUp(emailFocusedElement, emailAutofill);

      expect(autofillForm.formElement, isNotNull);
      expect(autofillForm.elements, hasLength(2));

      expect(autofillForm.elements['field1'], emailFocusedElement);
      expect(autofillForm.items['field1']!.autofillInfo.autofillHint, emailAutofill.autofillHint);
      expect(
        autofillForm.items['field1']!.autofillInfo.uniqueIdentifier,
        emailAutofill.uniqueIdentifier,
      );

      final DomHTMLFormElement formElement = autofillForm.formElement!;

      final passwordFocusedElement = createDomElement('input') as DomHTMLInputElement;
      final passwordAutofill = AutofillInfo.fromFrameworkMessage(passwordAutofillMap);
      autofillForm.wakeUp(passwordFocusedElement, passwordAutofill);

      // The form element should be the same as before.
      expect(autofillForm.formElement, formElement);

      expect(autofillForm.elements, hasLength(2));
      expect(autofillForm.elements['field2'], passwordFocusedElement);
      expect(
        autofillForm.items['field2']!.autofillInfo.autofillHint,
        passwordAutofill.autofillHint,
      );
      expect(
        autofillForm.items['field2']!.autofillInfo.uniqueIdentifier,
        passwordAutofill.uniqueIdentifier,
      );
    });

    test('hidden autofill elements should have a width and height of 0 on non-Safari browsers', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['email', 'username', 'password'],
        <String>['field1', 'field2', 'field3'],
      );
      final emailAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        emailAutofillMap,
        fields,
      )!;

      final emailFocusedElement = createDomElement('input') as DomHTMLInputElement;
      final emailAutofill = AutofillInfo.fromFrameworkMessage(emailAutofillMap);
      autofillForm.wakeUp(emailFocusedElement, emailAutofill);

      final formChildNodes =
          autofillForm.formElement!.childNodes.toList() as List<DomHTMLInputElement>;
      final DomHTMLInputElement username = formChildNodes[1];
      final DomHTMLInputElement password = formChildNodes[2];

      expect(username.name, 'username');
      expect(password.name, 'current-password');
      expect(username.style.width, '0px');
      expect(username.style.height, '0px');
      expect(username.style.pointerEvents, isNot('none'));
      expect(password.style.width, '0px');
      expect(password.style.height, '0px');
      expect(password.style.pointerEvents, isNot('none'));
      expect(autofillForm.formElement!.style.pointerEvents, isNot('none'));
    }, skip: isSafari);

    test('hidden autofill elements should not have a width and height of 0 on Safari', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['email', 'username', 'password'],
        <String>['field1', 'field2', 'field3'],
      );
      final emailAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        emailAutofillMap,
        fields,
      )!;

      final emailFocusedElement = createDomElement('input') as DomHTMLInputElement;
      final emailAutofill = AutofillInfo.fromFrameworkMessage(emailAutofillMap);
      autofillForm.wakeUp(emailFocusedElement, emailAutofill);

      final formChildNodes =
          autofillForm.formElement!.childNodes.toList() as List<DomHTMLInputElement>;
      final DomHTMLInputElement username = formChildNodes[1];
      final DomHTMLInputElement password = formChildNodes[2];

      expect(username.name, 'username');
      expect(password.name, 'current-password');
      expect(username.style.width, isNot('0px'));
      expect(username.style.height, isNot('0px'));
      expect(username.style.pointerEvents, 'none');
      expect(password.style.width, isNot('0px'));
      expect(password.style.height, isNot('0px'));
      expect(password.style.pointerEvents, 'none');
      expect(autofillForm.formElement!.style.pointerEvents, 'none');
    }, skip: !isSafari);

    test('the focused element within a form should explicitly set pointer events on Safari', () {
      final List<Map<String, Object?>> fields = createFieldValues(
        <String>['email', 'username', 'password'],
        <String>['field1', 'field2', 'field3'],
      );
      final focusedAutofillMap = fields.first['autofill']! as Map<String, Object?>;
      final EngineAutofillForm autofillForm = EngineAutofillForm.fromFrameworkMessage(
        kImplicitViewId,
        focusedAutofillMap,
        fields,
      )!;

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      testInputElement.name = 'email';
      final focusedAutofill = AutofillInfo.fromFrameworkMessage(focusedAutofillMap);
      autofillForm.wakeUp(testInputElement, focusedAutofill);

      final formChildNodes =
          autofillForm.formElement!.childNodes.toList() as List<DomHTMLInputElement>;
      final DomHTMLInputElement email = formChildNodes[0];
      final DomHTMLInputElement username = formChildNodes[1];
      final DomHTMLInputElement password = formChildNodes[2];

      expect(email.name, 'email');
      expect(username.name, 'username');
      expect(password.name, 'current-password');

      // pointer events are none on the form and all non-focused elements
      expect(autofillForm.formElement!.style.pointerEvents, 'none');
      expect(username.style.pointerEvents, 'none');
      expect(password.style.pointerEvents, 'none');

      // pointer events are set to all on the activeDomElement
      expect(email.style.pointerEvents, 'all');
    }, skip: !isSafari);

    tearDown(() {
      clearForms();
    });
  });

  // Regression tests for https://github.com/flutter/flutter/issues/127694.
  group('autofill group without a focused field', () {
    late HybridTextEditing testTextEditing;
    late PlatformMessagesSpy spy;

    setUp(() {
      testTextEditing = HybridTextEditing();
      spy = PlatformMessagesSpy()..setUp();
    });

    tearDown(() {
      if (testTextEditing.isEditing) {
        testTextEditing.stopEditing();
      }
      spy.tearDown();
      unregisterAutofillGroups();
      clearForms();
    });

    void send(String method, [Object? arguments]) {
      testTextEditing.channel.handleTextInput(
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (ByteData? data) {},
      );
    }

    Map<String, Object?> geometryAt(double x, double y) => <String, Object?>{
      'width': 150,
      'height': 24,
      'transform': Matrix4.translationValues(x, y, 0).storage.toList(),
    };

    Map<String, Object?> field(
      String hint, {
      String text = '',
      String? id,
      int? viewId,
      Map<String, Object?>? geometry,
    }) {
      final Map<String, Object?> result = createOneFieldValue(hint, id ?? hint);
      final autofill = result['autofill']! as Map<String, dynamic>;
      (autofill['editingValue'] as Map<String, dynamic>)['text'] = text;
      return <String, Object?>{...result, 'viewId': ?viewId, 'geometry': ?geometry};
    }

    List<Map<String, Object?>> loginFields({String username = '', String password = ''}) =>
        <Map<String, Object?>>[
          field('username', text: username),
          field('password', text: password),
        ];

    /// A login form that the user can see.
    List<Map<String, Object?>> visibleLoginFields({
      String username = '',
      String password = '',
      double y = 20,
    }) => <Map<String, Object?>>[
      field('username', text: username, geometry: geometryAt(10, y)),
      field('password', text: password, geometry: geometryAt(10, y + 50)),
    ];

    /// Whether a password manager considers the [element] to be visible.
    bool isVisible(DomHTMLElement element) {
      final DomRect rect = element.getBoundingClientRect();
      return rect.left >= 0 &&
          rect.top >= 0 &&
          rect.width >= 30 &&
          rect.height >= 15 &&
          domDocument.elementFromPoint(
                (rect.left + rect.width / 2).toInt(),
                (rect.top + rect.height / 2).toInt(),
              ) ==
              element;
    }

    void register(List<Map<String, Object?>> fields, {String groupId = 'group'}) {
      send('TextInput.registerAutofillGroup', <String, Object?>{
        'groupId': groupId,
        'fields': fields,
      });
    }

    /// Does what the framework does when the first of the [fields] gains focus.
    void focusFirst(List<Map<String, Object?>> fields) {
      send('TextInput.setClient', <Object?>[
        123,
        <String, Object?>{...flutterSinglelineConfig, ...fields.first, 'fields': fields},
      ]);
      final autofill = fields.first['autofill']! as Map<String, dynamic>;
      send('TextInput.setEditingState', autofill['editingValue']);
      send('TextInput.show');
      final MethodCall geometry = configureSetSizeAndTransformMethodCall(
        150,
        50,
        Matrix4.identity().storage.toList(),
      );
      send(geometry.method, geometry.arguments);
    }

    List<DomElement> formsInDom() =>
        defaultTextEditingRoot.querySelectorAll('form').cast<DomElement>().toList();

    DomHTMLInputElement input(String name) =>
        defaultTextEditingRoot.querySelector('input[name="$name"]')! as DomHTMLInputElement;

    /// Fills [element] like the content script of a password manager.
    void autofill(DomHTMLInputElement element, String value) {
      element.focusWithoutScroll();
      element.value = value;
      element.dispatchEvent(createDomEvent('Event', 'input'));
    }

    Iterable<Object?> autofillsSentToFramework() => spy.messages
        .where((m) => m.methodName == 'TextInputClient.updateEditingStateWithTag')
        .map((m) {
          final values = (m.methodArguments as List<Object?>)[1]! as Map<String, Object?>;
          final MapEntry<String, Object?>(:String key, :Object? value) = values.entries.single;
          return '$key: ${(value! as Map<String, Object?>)['text']}';
        });

    test('is off screen without geometry, and is not reachable by the user', () {
      register(loginFields(username: 'remembered'));

      expect(formsInDom(), hasLength(1));
      expect(input('username').autocomplete, 'username');
      expect(input('username').type, 'text');
      expect(input('username').value, 'remembered');
      expect(input('current-password').autocomplete, 'current-password');
      expect(input('current-password').type, 'password');

      for (final element in <DomHTMLInputElement>[input('username'), input('current-password')]) {
        final DomRect rect = element.getBoundingClientRect();
        // Fields that are too small may not be autofilled.
        expect(rect.width, 200);
        expect(rect.height, 30);
        expect(rect.right, lessThan(0));
        expect(rect.bottom, lessThan(0));
        expect(element.tabIndex, -1);
        expect(domWindow.getComputedStyle(element).pointerEvents, 'none');
      }

      // Nothing must take the focus, or open the keyboard on mobile.
      expect(testTextEditing.isEditing, isFalse);
      expect(domDocument.activeElement, domDocument.body);
      expect(spy.messages, isEmpty);
    });

    test('sends autofilled values to the framework right away', () {
      register(loginFields());

      autofill(input('username'), 'dash');
      autofill(input('current-password'), 'secret');

      expect(autofillsSentToFramework(), <String>['username: dash', 'password: secret']);
    });

    test('does not accept user input', () {
      register(loginFields());

      bool isPrevented(String inputType) {
        final DomEvent event = createDomInputEvent('beforeinput', <Object?, Object?>{
          'inputType': inputType,
          'cancelable': true,
        });
        input('current-password').dispatchEvent(event);
        return event.defaultPrevented;
      }

      expect(isPrevented('insertText'), isTrue);
      expect(isPrevented('insertFromPaste'), isTrue);
      expect(isPrevented('deleteContentBackward'), isTrue);
      // WebKit autofills with this input type.
      expect(isPrevented('insertReplacementText'), isFalse);
    });

    test('is reused when a field gains focus', () {
      register(loginFields());
      final DomElement form = formsInDom().single;
      final DomHTMLInputElement username = input('username');
      final DomHTMLInputElement password = input('current-password');
      autofill(username, 'dash');
      autofill(password, 'secret');
      spy.messages.clear();

      focusFirst(loginFields(username: 'dash', password: 'secret'));

      expect(formsInDom().single, form);
      expect(prerenderedForms, isEmpty);
      // A password manager may have added listeners to the elements.
      expect(input('username'), username);
      expect(testTextEditing.strategy.domElement, username);
      expect(input('username').value, 'dash');
      expect(input('current-password'), password);
      expect(password.value, 'secret');
      // The framework already has these values.
      expect(autofillsSentToFramework(), isEmpty);

      // There must be a single listener per field.
      autofill(password, 'secret2');
      expect(autofillsSentToFramework(), <String>['password: secret2']);
    });

    test('looks like any other form after it was unregistered', () {
      Map<String, String?> styles() => <String, String?>{
        'form': formsInDom().single.getAttribute('style'),
        'password': input('current-password').getAttribute('style'),
      };

      focusFirst(loginFields());
      final Map<String, String?> expected = styles();
      send('TextInput.clearClient');
      send('TextInput.finishAutofillContext', false);
      expect(formsInDom(), isEmpty);

      register(visibleLoginFields());
      focusFirst(loginFields());
      send('TextInput.unregisterAutofillGroup', 'group');

      // The order in which the properties were set does not matter.
      Set<String>? declarations(String? style) =>
          style?.split(';').map((String s) => s.trim()).where((String s) => s.isNotEmpty).toSet();
      expect(declarations(styles()['form']), declarations(expected['form']));
      expect(declarations(styles()['password']), declarations(expected['password']));
    });

    test('does not restore an autofilled value that the app has cleared', () {
      register(loginFields());
      autofill(input('username'), 'dash');
      autofill(input('current-password'), 'wrong');
      spy.messages.clear();

      // The app clears the password after a failed login.
      focusFirst(loginFields(username: 'dash'));

      expect(input('current-password').value, isEmpty);
      expect(autofillsSentToFramework(), isEmpty);
    });

    test('is updated when the fields of the group change', () {
      register(loginFields());
      final DomElement form = formsInDom().single;

      // Registering the same fields must not discard elements that a password
      // manager may be about to fill.
      register(loginFields());
      expect(formsInDom().single, form);

      register(<Map<String, Object?>>[...loginFields(), field('oneTimeCode')]);
      expect(formsInDom().single, isNot(form));
      expect(input('one-time-code').isConnected, isTrue);

      send('TextInput.unregisterAutofillGroup', 'group');
      expect(formsInDom(), isEmpty);
      expect(prerenderedForms, isEmpty);
    });

    test('can be registered while one of its fields is focused', () {
      // For example, because the field has autofocus.
      focusFirst(visibleLoginFields());
      final DomHTMLElement focused = testTextEditing.strategy.activeDomElement;
      final DomHTMLInputElement password = input('current-password');
      expect(isVisible(password), isFalse);

      register(visibleLoginFields(password: 'secret'));

      expect(formsInDom(), hasLength(1));
      expect(testTextEditing.strategy.domElement, focused);
      expect(input('current-password'), password);
      expect(password.value, 'secret');
      expect(isVisible(password), isTrue);
    });

    test('is not added again once a field has been focused', () {
      register(loginFields());
      focusFirst(loginFields());
      final DomElement form = formsInDom().single;

      register(loginFields());
      expect(formsInDom().single, form);

      send('TextInput.clearClient');
      register(loginFields());
      expect(formsInDom().single, form);
      expect(prerenderedForms, isEmpty);

      // The dormant form is needed to save the credentials.
      send('TextInput.unregisterAutofillGroup', 'group');
      expect(formsInDom().single, form);
    });

    test('has its fields where the user sees them', () {
      register(visibleLoginFields());
      final DomHTMLInputElement username = input('username');
      final DomHTMLInputElement password = input('current-password');
      expect(isVisible(username), isTrue);
      expect(isVisible(password), isTrue);
      expect(username.getBoundingClientRect().top, 20);
      expect(password.getBoundingClientRect().top, 70);
      // The mouse cursor, and the text, are up to the app.
      expect(username.style.getPropertyValue('cursor'), 'inherit');
      expect(username.style.color, 'transparent');

      // The user scrolls.
      register(visibleLoginFields(y: 30));
      expect(input('username'), username);
      expect(username.getBoundingClientRect().top, 30);
      expect(password.getBoundingClientRect().top, 80);

      // While one field is focused, the other one stays where it is.
      focusFirst(visibleLoginFields(y: 30));
      expect(isVisible(password), isTrue);
      expect(password.getBoundingClientRect().top, 80);
      register(visibleLoginFields(y: 40));
      expect(password.getBoundingClientRect().top, 90);

      send('TextInput.clearClient');
      expect(isVisible(username), isTrue);
      expect(isVisible(password), isTrue);
      expect(username.getBoundingClientRect().top, 40);
    }, skip: isIosSafari);

    // Password managers must not be tricked into filling something that the user
    // does not see.
    test('does not present fields as visible that the user cannot see', () {
      register(visibleLoginFields());
      expect(isVisible(input('current-password')), isTrue);

      final List<Map<String, Object?>> fields = visibleLoginFields();
      fields.last.remove('geometry');
      register(fields);

      expect(isVisible(input('username')), isTrue);
      expect(isVisible(input('current-password')), isFalse);
      expect(input('current-password').getBoundingClientRect().right, lessThan(0));

      send('TextInput.unregisterAutofillGroup', 'group');
      expect(formsInDom(), isEmpty);
    }, skip: isIosSafari);

    test('does not expose obscured text, and protects read-only fields', () {
      final fields = <Map<String, Object?>>[
        <String, Object?>{...field('oneTimeCode', text: '1234'), 'obscureText': true},
        <String, Object?>{...field('username'), 'readOnly': true},
      ];
      register(fields);
      expect(input('one-time-code').type, 'password');
      expect(input('one-time-code').hasAttribute('readonly'), isFalse);
      expect(input('username').hasAttribute('readonly'), isTrue);

      // Revealing the text must not turn a secret into something that the browser
      // stores as a suggestion.
      final DomHTMLInputElement code = input('one-time-code');
      register(<Map<String, Object?>>[field('oneTimeCode', text: '1234'), field('username')]);
      expect(input('one-time-code'), code);
      expect(code.type, 'password');
      expect(input('username').hasAttribute('readonly'), isFalse);
    });

    test('does not let a click move the focus of the browser', () {
      register(visibleLoginFields());

      bool isPrevented() {
        final DomEvent event = createDomMouseEvent('mousedown', <Object?, Object?>{
          'bubbles': true,
          'cancelable': true,
        });
        var bubbled = false;
        final DomEventListener listener = createDomEventListener((DomEvent _) => bubbled = true);
        final DomElement root = dispatcher.implicitView!.dom.rootElement;
        root.addEventListener('mousedown', listener);
        input('current-password').dispatchEvent(event);
        root.removeEventListener('mousedown', listener);
        // The app still has to get the event.
        expect(bubbled, isTrue);
        return event.defaultPrevented;
      }

      expect(isPrevented(), isTrue);
      focusFirst(visibleLoginFields());
      expect(isPrevented(), isTrue);
    });

    test('can be autofilled after a field lost focus', () {
      register(visibleLoginFields());
      focusFirst(visibleLoginFields());
      final DomHTMLInputElement username = input('username');
      send('TextInput.clearClient');

      // This is what happens when the user opens the popup of a password manager.
      autofill(username, 'dash');
      autofill(input('current-password'), 'secret');
      expect(autofillsSentToFramework(), <String>['username: dash', 'password: secret']);
      spy.messages.clear();

      // The framework reports the new values.
      register(visibleLoginFields(username: 'dash', password: 'secret'));
      expect(autofillsSentToFramework(), isEmpty);

      focusFirst(visibleLoginFields(username: 'dash', password: 'secret'));
      expect(input('username'), username);
      expect(username.value, 'dash');
      expect(input('current-password').value, 'secret');
      expect(autofillsSentToFramework(), isEmpty);
    });

    test('tells the framework when a password manager leaves the focus in a field', () async {
      Iterable<Object?> focusReports() => spy.messages
          .where((m) => m.methodName == 'TextInputClient.onAutofillFocusReceived')
          .map((m) => (m.methodArguments as List<Object?>).single);
      Future<void> settle() => Future<void>.delayed(kTransientBlurSettleDelay * 2);

      register(visibleLoginFields());
      autofill(input('username'), 'dash');
      autofill(input('current-password'), 'secret');
      expect(focusReports(), isEmpty);
      await settle();
      // Only the field that has the focus in the end.
      expect(focusReports(), <String>['password']);
      spy.messages.clear();

      // The user must see where the text goes that they type.
      input('current-password').blur();
      register(loginFields(username: 'dash', password: 'secret'));
      input('current-password').focusWithoutScroll();
      await settle();
      expect(focusReports(), isEmpty);
      input('current-password').blur();
    });

    test('does not hand the focus to a read-only field', () async {
      final List<Map<String, Object?>> fields = visibleLoginFields();
      fields.first['readOnly'] = true;
      register(fields);
      input('username').focusWithoutScroll();
      await Future<void>.delayed(kTransientBlurSettleDelay * 2);
      expect(
        spy.messages.where((m) => m.methodName == 'TextInputClient.onAutofillFocusReceived'),
        isEmpty,
      );
      input('username').blur();
    });

    test('keeps a value that was autofilled without an event after a field lost focus', () {
      register(visibleLoginFields());
      focusFirst(visibleLoginFields());
      final DomHTMLInputElement username = input('username');
      username.value = 'typed';
      username.dispatchEvent(createDomEvent('Event', 'input'));
      register(visibleLoginFields(username: 'typed'));
      send('TextInput.clearClient');
      spy.messages.clear();

      username.value = 'dash';
      // The user focuses the password.
      focusFirst(visibleLoginFields(username: 'typed').reversed.toList());

      expect(username.value, 'dash');
      expect(autofillsSentToFramework(), <String>['username: dash']);
    });

    test('reveals the text of a field without hints when it gains focus', () {
      Map<String, Object?> pinField({required bool obscureText}) {
        final Map<String, Object?> result = field('pin', geometry: geometryAt(10, 120));
        (result['autofill']! as Map<String, dynamic>)['hints'] = <String>[];
        return <String, Object?>{...result, 'obscureText': obscureText};
      }

      register(<Map<String, Object?>>[pinField(obscureText: true), ...visibleLoginFields()]);
      final element =
          formsInDom().single.querySelector('input:not([name])')! as DomHTMLInputElement;
      expect(element.type, 'password');

      focusFirst(<Map<String, Object?>>[pinField(obscureText: false), ...visibleLoginFields()]);
      expect(testTextEditing.strategy.domElement, element);
      expect(element.type, 'text');
    });

    test('does not show placeholders', () {
      final Map<String, Object?> username = field('username', geometry: geometryAt(10, 20));
      (username['autofill']! as Map<String, dynamic>)['hintText'] = 'Your name';
      register(<Map<String, Object?>>[username]);

      expect(input('username').placeholder, 'Your name');
      // The app paints the hint text.
      expect(domWindow.getComputedStyle(input('username'), '::placeholder').opacity, '0');
    });

    group('on iOS', () {
      setUp(() {
        ui_web.browser.debugBrowserEngineOverride = ui_web.BrowserEngine.webkit;
        ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.iOs;
      });

      tearDown(() {
        ui_web.browser.debugBrowserEngineOverride = null;
        ui_web.browser.debugOperatingSystemOverride = null;
      });

      test('fields are visible to password managers', () {
        register(visibleLoginFields());
        expect(isVisible(input('username')), isTrue);
        expect(isVisible(input('current-password')), isTrue);
      });

      test('the focus is not handed to the app', () async {
        register(visibleLoginFields());
        input('username').focusWithoutScroll();
        await Future<void>.delayed(kTransientBlurSettleDelay * 2);
        expect(
          spy.messages.where((m) => m.methodName == 'TextInputClient.onAutofillFocusReceived'),
          isEmpty,
        );
        input('username').blur();
      });

      test('an element that already has the focus is not reused', () {
        // [IOSTextEditingStrategy] waits for the element to gain focus.
        register(visibleLoginFields());
        final DomHTMLInputElement username = input('username');
        username.focusWithoutScroll();
        focusFirst(visibleLoginFields());
        expect(testTextEditing.strategy.domElement, isNotNull);
        expect(testTextEditing.strategy.domElement, isNot(username));
        expect(formsInDom(), hasLength(1));
      });
    });

    test('follows the values of the app', () {
      register(visibleLoginFields(username: 'dash', password: 'wrong'));
      register(visibleLoginFields(username: 'dash'));
      expect(input('username').value, 'dash');
      expect(input('current-password').value, isEmpty);

      // Browsers may autofill without firing an event. Moving the fields must not
      // discard the value.
      input('current-password').value = 'secret';
      register(visibleLoginFields(username: 'dash', y: 30));
      expect(input('current-password').value, 'secret');

      expect(autofillsSentToFramework(), isEmpty);
    });

    test('updates the hints of a form that has been focused before', () {
      register(visibleLoginFields());
      focusFirst(visibleLoginFields());
      send('TextInput.clearClient');
      final DomHTMLInputElement password = input('current-password');

      // The user switches from logging in to signing up. The app keeps the text
      // field, but wants a new password now.
      register(<Map<String, Object?>>[
        field('username', geometry: geometryAt(10, 20)),
        field('newPassword', id: 'password', geometry: geometryAt(10, 70)),
      ]);

      expect(formsInDom(), hasLength(1));
      expect(input('new-password'), password);
      expect(password.autocomplete, 'new-password');
      expect(password.type, 'password');
    });

    test('is not added again after the autofill context was finalized', () {
      register(visibleLoginFields());
      focusFirst(visibleLoginFields());
      send('TextInput.finishAutofillContext', true);
      expect(formsInDom(), isEmpty);

      // A form that reappears looks like a failed login to browsers, and they do
      // not offer to save the credentials then.
      register(visibleLoginFields(y: 30));
      expect(formsInDom(), isEmpty);

      focusFirst(visibleLoginFields(y: 30));
      expect(isVisible(input('current-password')), isTrue);
    }, skip: isIosSafari);

    test('is not affected when the autofill context of another group is finalized', () {
      var submitCount = 0;
      register(loginFields());
      final DomElement form = formsInDom().single;
      form.addEventListener('submit', createDomEventListener((DomEvent event) => submitCount++));

      final otherFields = <Map<String, Object?>>[field('name'), field('telephoneNumber')];
      focusFirst(otherFields);
      send('TextInput.finishAutofillContext', true);

      expect(formsInDom().single, form);
      expect(submitCount, 0);
    });

    test('is added to the view that contains the fields', () {
      final DomElement host = createDomElement('div');
      domDocument.body!.append(host);
      final view = EngineFlutterView(dispatcher, host);
      dispatcher.viewManager.registerView(view);

      register(<Map<String, Object?>>[field('username', viewId: view.viewId)]);
      expect(formsInDom(), isEmpty);
      expect(view.dom.textEditingHost.querySelectorAll('form'), hasLength(1));

      final int viewId = view.viewId;
      send('TextInput.unregisterAutofillGroup', 'group');
      dispatcher.viewManager.unregisterView(viewId);
      view.dispose();
      host.remove();

      // The view may be gone by the time the message arrives.
      register(<Map<String, Object?>>[field('username', viewId: viewId)]);
      expect(prerenderedForms, isEmpty);
    });

    test('has no form while semantics is enabled', () {
      register(loginFields());
      expect(formsInDom(), hasLength(1));

      // The semantics tree has an element for each text field.
      EngineSemantics.instance.semanticsEnabled = true;
      addTearDown(() => EngineSemantics.instance.semanticsEnabled = false);
      expect(formsInDom(), isEmpty);
      expect(prerenderedForms, isEmpty);

      register(loginFields());
      expect(formsInDom(), isEmpty);
    });
  });

  group('AutofillInfo', () {
    const testHint = 'streetAddressLine2';
    const testId = 'EditableText-659836579';
    const testPasswordHint = 'password';

    test('autofill has correct value', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(createAutofillInfo(testHint, testId));

      // Hint sent from the framework is converted to the hint compatible with
      // browsers.
      expect(autofillInfo.autofillHint, BrowserAutofillHints.instance.flutterToEngine(testHint));
      expect(autofillInfo.uniqueIdentifier, testId);
    });

    test('input with autofill hint', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(createAutofillInfo(testHint, testId));

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      autofillInfo.applyToDomElement(testInputElement);

      // Hint sent from the framework is converted to the hint compatible with
      // browsers.
      expect(testInputElement.name, BrowserAutofillHints.instance.flutterToEngine(testHint));
      expect(testInputElement.id, BrowserAutofillHints.instance.flutterToEngine(testHint));
      expect(testInputElement.type, 'text');
      if (ui_web.browser.browserEngine == ui_web.BrowserEngine.firefox) {
        expect(testInputElement.name, BrowserAutofillHints.instance.flutterToEngine(testHint));
      } else {
        expect(
          testInputElement.autocomplete,
          BrowserAutofillHints.instance.flutterToEngine(testHint),
        );
      }
    });

    test('textarea with autofill hint', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(createAutofillInfo(testHint, testId));

      final DomHTMLTextAreaElement testInputElement = createDomHTMLTextAreaElement();
      autofillInfo.applyToDomElement(testInputElement);

      // Hint sent from the framework is converted to the hint compatible with
      // browsers.
      expect(testInputElement.name, BrowserAutofillHints.instance.flutterToEngine(testHint));
      expect(testInputElement.id, BrowserAutofillHints.instance.flutterToEngine(testHint));
      expect(
        testInputElement.getAttribute('autocomplete'),
        BrowserAutofillHints.instance.flutterToEngine(testHint),
      );
    });

    test('password autofill hint', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(
        createAutofillInfo(testPasswordHint, testId),
      );

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      autofillInfo.applyToDomElement(testInputElement);

      // Hint sent from the framework is converted to the hint compatible with
      // browsers.
      expect(
        testInputElement.name,
        BrowserAutofillHints.instance.flutterToEngine(testPasswordHint),
      );
      expect(testInputElement.id, BrowserAutofillHints.instance.flutterToEngine(testPasswordHint));
      expect(testInputElement.type, 'password');
      expect(
        testInputElement.getAttribute('autocomplete'),
        BrowserAutofillHints.instance.flutterToEngine(testPasswordHint),
      );
    });

    test('autofill with no hints', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(createAutofillInfo(null, testId));

      final DomHTMLInputElement testInputElement = createDomHTMLInputElement();
      autofillInfo.applyToDomElement(testInputElement);

      expect(testInputElement.autocomplete, 'on');
      expect(testInputElement.placeholder, isEmpty);
    });

    test('TextArea autofill with no hints', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(createAutofillInfo(null, testId));

      final DomHTMLTextAreaElement testInputElement = createDomHTMLTextAreaElement();
      autofillInfo.applyToDomElement(testInputElement);

      expect(testInputElement.getAttribute('autocomplete'), 'on');
      expect(testInputElement.placeholder, isEmpty);
    });

    test('autofill with only placeholder', () {
      final autofillInfo = AutofillInfo.fromFrameworkMessage(
        createAutofillInfo(null, testId, placeholder: 'enter your password'),
      );

      final DomHTMLTextAreaElement testInputElement = createDomHTMLTextAreaElement();
      autofillInfo.applyToDomElement(testInputElement);

      expect(testInputElement.getAttribute('autocomplete'), 'on');
      expect(testInputElement.placeholder, 'enter your password');
    });

    // Regression test for https://github.com/flutter/flutter/issues/135542
    test('autofill with middleName hint', () {
      expect(BrowserAutofillHints.instance.flutterToEngine('middleName'), 'additional-name');
    });
  });

  group('EditingState', () {
    EditingState editingState;

    setUp(() {
      editingStrategy = GloballyPositionedTextEditingStrategy(HybridTextEditing());
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
    });

    test('Fix flipped base and extent offsets', () {
      expect(
        EditingState(text: '', baseOffset: 10, extentOffset: 4),
        EditingState(text: '', baseOffset: 4, extentOffset: 10),
      );

      expect(
        EditingState.fromFrameworkMessage(<String, dynamic>{
          'text': '',
          'selectionBase': 10,
          'selectionExtent': 4,
          'composingBase': -1,
          'composingExtent': -1,
        }),
        EditingState.fromFrameworkMessage(<String, dynamic>{
          'text': '',
          'selectionBase': 4,
          'selectionExtent': 10,
          'composingBase': -1,
          'composingExtent': -1,
        }),
      );
    });

    test('Sets default composing offsets if none given', () {
      final editingState = EditingState(text: 'Test', baseOffset: 2, extentOffset: 4);
      final editingStateFromFrameworkMsg = EditingState.fromFrameworkMessage(<String, dynamic>{
        'text': '',
        'selectionBase': 10,
        'selectionExtent': 4,
        'composingBase': -1,
        'composingExtent': -1,
      });

      expect(editingState.composingBaseOffset, -1);
      expect(editingState.composingExtentOffset, -1);

      expect(editingStateFromFrameworkMsg.composingBaseOffset, -1);
      expect(editingStateFromFrameworkMsg.composingExtentOffset, -1);
    });

    test('Correctly identifies min and max offsets', () {
      final flippedEditingState = EditingState(text: '', baseOffset: 10, extentOffset: 4);
      final normalEditingState = EditingState(text: '', baseOffset: 2, extentOffset: 6);

      expect(flippedEditingState.minOffset, 4);
      expect(flippedEditingState.maxOffset, 10);
      expect(normalEditingState.minOffset, 2);
      expect(normalEditingState.maxOffset, 6);
    });

    test('Configure input element from the editing state', () {
      final input = defaultTextEditingRoot.querySelector('input')! as DomHTMLInputElement;
      editingState = EditingState(text: 'Test', baseOffset: 1, extentOffset: 2);

      editingState.applyToDomElement(input);

      expect(input.value, 'Test');
      expect(input.selectionStart, 1);
      expect(input.selectionEnd, 2);
    });

    test('Configure text area element from the editing state', () {
      cleanTextEditingStrategy();
      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      final textArea = defaultTextEditingRoot.querySelector('textarea')! as DomHTMLTextAreaElement;
      editingState = EditingState(text: 'Test', baseOffset: 1, extentOffset: 2);

      editingState.applyToDomElement(textArea);

      expect(textArea.value, 'Test');
      expect(textArea.selectionStart, 1);
      expect(textArea.selectionEnd, 2);
    });

    test('Configure input element editing state for a flipped base and extent', () {
      final input = defaultTextEditingRoot.querySelector('input')! as DomHTMLInputElement;
      editingState = EditingState(text: 'Hello World', baseOffset: 10, extentOffset: 2);

      editingState.applyToDomElement(input);

      expect(input.value, 'Hello World');
      expect(input.selectionStart, 2);
      expect(input.selectionEnd, 10);
    });

    test('Get Editing State from input element', () {
      final input = defaultTextEditingRoot.querySelector('input')! as DomHTMLInputElement;
      input.value = 'Test';

      input.setSelectionRange(1, 2);
      editingState = EditingState.fromDomElement(input);
      expect(editingState.text, 'Test');
      expect(editingState.baseOffset, 1);
      expect(editingState.extentOffset, 2);

      input.setSelectionRange(1, 2, 'backward');
      editingState = EditingState.fromDomElement(input);
      expect(editingState.baseOffset, 2);
      expect(editingState.extentOffset, 1);
    });

    test('Get Editing State from text area element', () {
      cleanTextEditingStrategy();
      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      final input = defaultTextEditingRoot.querySelector('textarea')! as DomHTMLTextAreaElement;
      input.value = 'Test';

      input.setSelectionRange(1, 2);
      editingState = EditingState.fromDomElement(input);
      expect(editingState.text, 'Test');
      expect(editingState.baseOffset, 1);
      expect(editingState.extentOffset, 2);

      input.setSelectionRange(1, 2, 'backward');
      editingState = EditingState.fromDomElement(input);
      expect(editingState.baseOffset, 2);
      expect(editingState.extentOffset, 1);
    });

    group('comparing editing states', () {
      test('From dom element', () {
        final input = defaultTextEditingRoot.querySelector('input')! as DomHTMLInputElement;
        input.value = 'Test';
        input.selectionStart = 1;
        input.selectionEnd = 2;

        final editingState1 = EditingState.fromDomElement(input);
        final editingState2 = EditingState.fromDomElement(input);

        input.setSelectionRange(1, 3);

        final editingState3 = EditingState.fromDomElement(input);

        expect(editingState1 == editingState2, isTrue);
        expect(editingState1 != editingState3, isTrue);
      });

      test('Takes flipped base and extent offsets into account', () {
        final flippedEditingState = EditingState(text: '', baseOffset: 10, extentOffset: 4);
        final normalEditingState = EditingState(text: '', baseOffset: 4, extentOffset: 10);

        expect(normalEditingState, flippedEditingState);

        expect(normalEditingState == flippedEditingState, isTrue);
      });

      test('takes composition range into account', () {
        final editingState1 = EditingState(
          text: '',
          baseOffset: 0,
          extentOffset: 0,
          composingBaseOffset: 1,
          composingExtentOffset: 2,
        );
        final editingState2 = EditingState(
          text: '',
          baseOffset: 0,
          extentOffset: 0,
          composingBaseOffset: 1,
          composingExtentOffset: 2,
        );
        final editingState3 = EditingState(
          text: '',
          baseOffset: 0,
          extentOffset: 0,
          composingBaseOffset: 4,
          composingExtentOffset: 8,
        );

        expect(editingState1, editingState2);
        expect(editingState1, isNot(editingState3));
      });
    });
  });

  group('TextEditingDeltaState', () {
    // The selection baseOffset and extentOffset are not inferred by
    // TextEditingDeltaState.inferDeltaState so we do not verify them here.
    test('Verify correct delta is inferred - insertion', () {
      final newEditState = EditingState(text: 'world', baseOffset: 5, extentOffset: 5);
      final lastEditState = EditingState(text: 'worl', baseOffset: 4, extentOffset: 4);
      final deltaState = TextEditingDeltaState(
        oldText: 'worl',
        deltaText: 'd',
        deltaStart: 4,
        deltaEnd: 4,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'worl');
      expect(textEditingDeltaState.deltaText, 'd');
      expect(textEditingDeltaState.deltaStart, 4);
      expect(textEditingDeltaState.deltaEnd, 4);
      expect(textEditingDeltaState.baseOffset, 5);
      expect(textEditingDeltaState.extentOffset, 5);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Verify correct delta is inferred - Backward deletion - Empty selection', () {
      final newEditState = EditingState(text: 'worl', baseOffset: 4, extentOffset: 4);
      final lastEditState = EditingState(text: 'world', baseOffset: 5, extentOffset: 5);
      // `deltaState.deltaEnd` is initialized accordingly to what is done in `DefaultTextEditingStrategy.handleBeforeInput`
      final deltaState = TextEditingDeltaState(
        oldText: 'world',
        deltaEnd: 5,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'world');
      expect(textEditingDeltaState.deltaText, '');
      expect(textEditingDeltaState.deltaStart, 4);
      expect(textEditingDeltaState.deltaEnd, 5);
      expect(textEditingDeltaState.baseOffset, 4);
      expect(textEditingDeltaState.extentOffset, 4);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Verify correct delta is inferred - Forward deletion - Empty selection', () {
      final newEditState = EditingState(text: 'worl', baseOffset: 4, extentOffset: 4);
      final lastEditState = EditingState(text: 'world', baseOffset: 4, extentOffset: 4);
      // `deltaState.deltaEnd` is initialized accordingly to what is done in `DefaultTextEditingStrategy.handleBeforeInput`
      final deltaState = TextEditingDeltaState(
        oldText: 'world',
        deltaEnd: 4,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'world');
      expect(textEditingDeltaState.deltaText, '');
      expect(textEditingDeltaState.deltaStart, 4);
      expect(textEditingDeltaState.deltaEnd, 5);
      expect(textEditingDeltaState.baseOffset, 4);
      expect(textEditingDeltaState.extentOffset, 4);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Verify correct delta is inferred - Deletion - Non-empty selection', () {
      final newEditState = EditingState(text: 'w', baseOffset: 1, extentOffset: 1);
      final lastEditState = EditingState(text: 'world', baseOffset: 1, extentOffset: 5);
      // `deltaState.deltaEnd` is initialized accordingly to what is done in `DefaultTextEditingStrategy.handleBeforeInput`
      final deltaState = TextEditingDeltaState(
        oldText: 'world',
        deltaEnd: 5,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'world');
      expect(textEditingDeltaState.deltaText, '');
      expect(textEditingDeltaState.deltaStart, 1);
      expect(textEditingDeltaState.deltaEnd, 5);
      expect(textEditingDeltaState.baseOffset, 1);
      expect(textEditingDeltaState.extentOffset, 1);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Verify correct delta is inferred - composing region replacement', () {
      final newEditState = EditingState(text: '你好吗', baseOffset: 3, extentOffset: 3);
      final lastEditState = EditingState(text: 'ni hao ma', baseOffset: 9, extentOffset: 9);
      final deltaState = TextEditingDeltaState(
        oldText: 'ni hao ma',
        deltaText: '你好吗',
        deltaStart: 9,
        deltaEnd: 9,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: 0,
        composingExtent: 9,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'ni hao ma');
      expect(textEditingDeltaState.deltaText, '你好吗');
      expect(textEditingDeltaState.deltaStart, 0);
      expect(textEditingDeltaState.deltaEnd, 9);
      expect(textEditingDeltaState.baseOffset, 3);
      expect(textEditingDeltaState.extentOffset, 3);
      expect(textEditingDeltaState.composingOffset, 0);
      expect(textEditingDeltaState.composingExtent, 9);
    });

    test('Verify correct delta is inferred for double space to insert a period', () {
      final newEditState = EditingState(text: 'hello. ', baseOffset: 7, extentOffset: 7);
      final lastEditState = EditingState(text: 'hello ', baseOffset: 6, extentOffset: 6);
      final deltaState = TextEditingDeltaState(
        oldText: 'hello ',
        deltaText: '. ',
        deltaStart: 6,
        deltaEnd: 6,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'hello ');
      expect(textEditingDeltaState.deltaText, '. ');
      expect(textEditingDeltaState.deltaStart, 5);
      expect(textEditingDeltaState.deltaEnd, 6);
      expect(textEditingDeltaState.baseOffset, 7);
      expect(textEditingDeltaState.extentOffset, 7);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Verify correct delta is inferred for accent menu', () {
      final newEditState = EditingState(text: 'à', baseOffset: 1, extentOffset: 1);
      final lastEditState = EditingState(text: 'a', baseOffset: 1, extentOffset: 1);
      final deltaState = TextEditingDeltaState(
        oldText: 'a',
        deltaText: 'à',
        deltaStart: 1,
        deltaEnd: 1,
        baseOffset: -1,
        extentOffset: -1,
        composingOffset: -1,
        composingExtent: -1,
      );

      final TextEditingDeltaState textEditingDeltaState = TextEditingDeltaState.inferDeltaState(
        newEditState,
        lastEditState,
        deltaState,
      );

      expect(textEditingDeltaState.oldText, 'a');
      expect(textEditingDeltaState.deltaText, 'à');
      expect(textEditingDeltaState.deltaStart, 0);
      expect(textEditingDeltaState.deltaEnd, 1);
      expect(textEditingDeltaState.baseOffset, 1);
      expect(textEditingDeltaState.extentOffset, 1);
      expect(textEditingDeltaState.composingOffset, -1);
      expect(textEditingDeltaState.composingExtent, -1);
    });

    test('Delta state is cleared after setting editing state', () {
      editingStrategy!.enable(
        multilineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );
      final input = editingStrategy!.domElement! as DomHTMLInputElement;
      input.value = 'foo bar';
      input.dispatchEvent(createDomEvent('Event', 'input'));
      expect(lastEditingState, EditingState(text: 'foo bar', baseOffset: 7, extentOffset: 7));
      expect(editingStrategy!.editingDeltaState.oldText, 'foo bar');

      editingStrategy!.setEditingState(
        EditingState(text: 'foo bar baz', baseOffset: 11, extentOffset: 11),
      );
      input.dispatchEvent(createDomEvent('Event', 'input'));
      expect(editingStrategy?.editingDeltaState.oldText, 'foo bar baz');
    });
  });

  group('text editing styles', () {
    test('invisible element', () {
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      final DomHTMLElement input = editingStrategy!.activeDomElement;
      expect(domDocument.activeElement, input, reason: 'the input element should be focused');

      expect(input.style.color, contains('transparent'));
      if (isSafari) {
        // macOS 13+ / 26 returns different values than macOS 12.
        expect(input.style.background, anyOf(contains('transparent'), contains('none')));
        expect(
          input.style.outline,
          anyOf(contains('none'), contains('currentcolor'), contains('medium')),
        );
        expect(input.style.border, anyOf(contains('none'), contains('medium')));
      } else {
        expect(input.style.background, contains('transparent'));
        expect(input.style.outline, contains('none'));
        expect(input.style.border, anyOf(contains('none'), contains('medium')));
      }
      expect(input.style.backgroundColor, contains('transparent'));
      expect(input.style.caretColor, contains('transparent'));
      expect(input.style.textShadow, contains('none'));
    });

    test('prevents effect of (forced-colors: active)', () {
      editingStrategy!.enable(
        singlelineConfig,
        onChange: trackEditingState,
        onAction: trackInputAction,
      );

      final DomHTMLElement input = editingStrategy!.activeDomElement;
      expect(input.style.getPropertyValue('forced-color-adjust'), 'none');
      // TODO(hterkelsen): Firefox does not support forced-color-adjust even
      // though it supports forced-colors. Safari doesn't support forced-colors
      // so this isn't a problem there.
    }, skip: isFirefox || isSafari);

    test('Multi-line text area scrollbars are zero-width', () {
      final allowedScrollbarWidthValues = <String>[
        'none',
        // Safari introduced scrollbarWidth support in 18.2. Older Safari versions
        // return empty string instead of 'none'.
        if (isSafari) '',
      ];
      expect(allowedScrollbarWidthValues, contains(createMultilineTextArea().style.scrollbarWidth));
    });
  });

  // Covers the non-semantics default text editing path on iOS, both before any
  // framework style arrives and after `setStyle` (in either order relative to
  // `show`). See: https://github.com/flutter/flutter/issues/196959
  group('$IOSTextEditingStrategy iOS minimum font size', () {
    late HybridTextEditing testTextEditing;
    late IOSTextEditingStrategy strategy;

    setUp(() {
      debugEmulateIosSafari = true;
      testTextEditing = HybridTextEditing();
      strategy = IOSTextEditingStrategy(testTextEditing);
      testTextEditing.debugTextEditingStrategyOverride = strategy;
      testTextEditing.configuration = singlelineConfig;
    });

    tearDown(() {
      if (strategy.isEnabled) {
        strategy.disable();
      }
      cleanForms();
      debugEmulateIosSafari = false;
    });

    EditableTextStyle styleWithFontSize(double? fontSize) => EditableTextStyle(
      textDirection: ui.TextDirection.ltr,
      fontSize: fontSize,
      textAlign: ui.TextAlign.left,
      fontFamily: 'Arial',
      fontWeight: 'normal',
      letterSpacing: null,
      wordSpacing: null,
      lineHeight: null,
    );

    test('seeds a newly created input with 16px before any style arrives', () {
      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      expect(strategy.activeDomElement.tagName.toLowerCase(), 'input');
      expect(strategy.activeDomElement.style.fontSize, '16px');
    });

    test('seeds a newly created textarea with 16px before any style arrives', () {
      testTextEditing.configuration = multilineConfig;
      strategy.enable(multilineConfig, onChange: trackEditingState, onAction: trackInputAction);

      expect(strategy.activeDomElement.tagName.toLowerCase(), 'textarea');
      expect(strategy.activeDomElement.style.fontSize, '16px');
    });

    test('raises a framework font below 16px sent after enable', () {
      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      strategy.updateElementStyle(styleWithFontSize(14.0));

      expect(strategy.activeDomElement.style.fontSize, '16px');
      expect(strategy.activeDomElement.style.fontFamily, contains('Arial'));
    });

    test('raises a framework font below 16px sent before enable', () {
      strategy.updateElementStyle(styleWithFontSize(14.0));

      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      expect(strategy.activeDomElement.style.fontSize, '16px');
      expect(strategy.activeDomElement.style.fontFamily, contains('Arial'));
    });

    test('preserves a framework font above 16px', () {
      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      strategy.updateElementStyle(styleWithFontSize(24.0));

      expect(strategy.activeDomElement.style.fontSize, '24px');
      expect(strategy.activeDomElement.style.fontFamily, contains('Arial'));
      expect(strategy.activeDomElement.style.fontWeight, 'normal');
    });

    test('preserves a framework font above 16px sent before enable', () {
      strategy.updateElementStyle(styleWithFontSize(24.0));

      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      expect(strategy.activeDomElement.style.fontSize, '24px');
      expect(strategy.activeDomElement.style.fontFamily, contains('Arial'));
      expect(strategy.activeDomElement.style.fontWeight, 'normal');
    });
  });

  group('$DefaultTextEditingStrategy non-iOS font size', () {
    test('does not seed 16px before a framework style arrives', () {
      final testTextEditing = HybridTextEditing();
      final strategy = GloballyPositionedTextEditingStrategy(testTextEditing);
      testTextEditing.debugTextEditingStrategyOverride = strategy;
      addTearDown(() {
        if (strategy.isEnabled) {
          strategy.disable();
        }
      });

      strategy.enable(singlelineConfig, onChange: trackEditingState, onAction: trackInputAction);

      expect(strategy.activeDomElement.style.fontSize, isEmpty);
    });
  }, skip: isIosSafari);
}

DomKeyboardEvent dispatchKeyboardEvent(DomEventTarget target, String type, {required int keyCode}) {
  final DomKeyboardEvent event = createDomKeyboardEvent(type, <String, Object>{
    'keyCode': keyCode,
    'cancelable': true,
  });
  target.dispatchEvent(event);

  return event;
}

MethodCall configureSetStyleMethodCall(
  int fontSize,
  String fontFamily,
  int textAlignIndex,
  int? fontWeightIndex,
  int textDirectionIndex,
) {
  return MethodCall('TextInput.setStyle', <String, dynamic>{
    'fontSize': fontSize,
    'fontFamily': fontFamily,
    'textAlignIndex': textAlignIndex,
    'fontWeightIndex': fontWeightIndex,
    'textDirectionIndex': textDirectionIndex,
  });
}

MethodCall configureSetSizeAndTransformMethodCall(int width, int height, List<double> transform) {
  return MethodCall('TextInput.setEditableSizeAndTransform', <String, dynamic>{
    'width': width,
    'height': height,
    'transform': transform,
  });
}

/// Will disable editing element which will also clean the backup DOM
/// element from the page.
void cleanTextEditingStrategy() {
  if (editingStrategy != null && editingStrategy!.isEnabled) {
    // Clean up all the DOM elements and event listeners.
    editingStrategy!.disable();
  }
}

void cleanTestFlags() {
  ui_web.browser.debugBrowserEngineOverride = null;
  ui_web.browser.debugOperatingSystemOverride = null;
  debugEmulateIosSafari = false;
  textEditing.strategy.debugDocumentHasFocusOverride = null;
  textEditing.strategy.debugDocumentVisibilityStateOverride = null;
}

void checkInputEditingState(DomElement? element, String text, int start, int end) {
  expect(element, isNotNull);
  expect(element!.isA<DomHTMLInputElement>(), true);
  final input = element as DomHTMLInputElement;
  expect(defaultTextEditingRoot.ownerDocument?.activeElement, input);
  expect(input.value, text);
  expect(input.selectionStart, start);
  expect(input.selectionEnd, end);
}

/// In case of an exception backup DOM element(s) can still stay on the DOM.
void clearBackUpDomElementIfExists() {
  final domElementsToRemove = <DomElement>[];
  if (defaultTextEditingRoot.querySelectorAll('input').isNotEmpty) {
    domElementsToRemove.addAll(defaultTextEditingRoot.querySelectorAll('input').cast<DomElement>());
  }
  if (defaultTextEditingRoot.querySelectorAll('textarea').isNotEmpty) {
    domElementsToRemove.addAll(
      defaultTextEditingRoot.querySelectorAll('textarea').cast<DomElement>(),
    );
  }
  domElementsToRemove.forEach(_removeNode);
}

void _removeNode(DomElement n) => n.remove();

void checkTextAreaEditingState(DomHTMLTextAreaElement textarea, String text, int start, int end) {
  expect(defaultTextEditingRoot.ownerDocument?.activeElement, textarea);
  expect(textarea.value, text);
  expect(textarea.selectionStart, start);
  expect(textarea.selectionEnd, end);
}

/// Creates an [InputConfiguration] for using in the tests.
///
/// For simplicity this method is using `autofillHint` as the `uniqueId` for
/// simplicity.
Map<String, dynamic> createFlutterConfig(
  String inputType, {
  int? viewId,
  bool readOnly = false,
  bool obscureText = false,
  bool autocorrect = true,
  String textCapitalization = 'TextCapitalization.none',
  String? inputAction,
  bool autofillEnabled = true,
  String? autofillHint,
  String? placeholderText,
  List<String>? autofillHintsForFields,
  bool decimal = false,
  bool enableDeltaModel = false,
  bool isMultiline = false,
  bool enableInteractiveSelection = true,
}) {
  return <String, dynamic>{
    'inputType': <String, dynamic>{
      'name': 'TextInputType.$inputType',
      if (decimal) 'decimal': true,
      if (isMultiline) 'isMultiline': true,
    },
    'viewId': ?viewId,
    'readOnly': readOnly,
    'obscureText': obscureText,
    'autocorrect': autocorrect,
    'inputAction': inputAction ?? 'TextInputAction.done',
    'textCapitalization': textCapitalization,
    if (autofillEnabled)
      'autofill': createAutofillInfo(
        autofillHint,
        autofillHint ?? 'bogusId',
        placeholder: placeholderText,
      ),
    if (autofillEnabled && autofillHintsForFields != null)
      'fields': createFieldValues(autofillHintsForFields, autofillHintsForFields),
    'enableDeltaModel': enableDeltaModel,
    'enableInteractiveSelection': enableInteractiveSelection,
  };
}

Map<String, dynamic> createAutofillInfo(String? hint, String uniqueId, {String? placeholder}) =>
    <String, dynamic>{
      'uniqueIdentifier': uniqueId,
      if (hint != null) 'hints': <String>[hint],
      'hintText': ?placeholder,
      'editingValue': <String, dynamic>{
        'text': 'Test',
        'selectionBase': 0,
        'selectionExtent': 0,
        'selectionAffinity': 'TextAffinity.downstream',
        'selectionIsDirectional': false,
        'composingBase': -1,
        'composingExtent': -1,
      },
    };

List<Map<String, Object?>> createFieldValues(List<String> hints, List<String> uniqueIds) {
  final testFields = <Map<String, Object?>>[];

  expect(hints.length, equals(uniqueIds.length));

  for (var i = 0; i < hints.length; i++) {
    testFields.add(createOneFieldValue(hints[i], uniqueIds[i]));
  }

  return testFields;
}

Map<String, Object?> createOneFieldValue(String hint, String uniqueId) => <String, Object?>{
  'inputType': <String, Object?>{'name': 'TextInputType.text', 'signed': null, 'decimal': null},
  'textCapitalization': 'TextCapitalization.none',
  'autofill': createAutofillInfo(hint, uniqueId),
};

/// In order to not leak test state, clean up the forms from dom if any remains.
void clearForms() {
  while (defaultTextEditingRoot.querySelectorAll('form').isNotEmpty) {
    defaultTextEditingRoot.querySelectorAll('form').last.remove();
  }
  dormantForms.clear();
}

/// Waits until the text strategy closes and moves the focus accordingly.
Future<void> waitForTextStrategyStopPropagation() async {
  await Future<void>.delayed(Duration.zero);
}

/// Simulates `placeForm()` tearing the strategy down before it returns.
///
/// Appending a focused element to a detached form fires a synchronous `blur`
/// with a null `relatedTarget`, which reaches `strategy.disable()` without
/// yielding to the event loop. `placeElement()` then resumes on a strategy
/// whose `domElement` is already null.
mixin _DisableInsidePlaceFormMixin on DefaultTextEditingStrategy {
  /// Set after `enable()`, so that only the next `placeForm()` disables.
  bool disableOnNextPlaceForm = false;

  @override
  void placeForm() {
    super.placeForm();
    if (disableOnNextPlaceForm) {
      disableOnNextPlaceForm = false;
      disable();
    }
  }
}

class GlobalStrategyRecordingFocus extends GloballyPositionedTextEditingStrategy {
  GlobalStrategyRecordingFocus(super.owner);

  /// Whether the element got the focus before [isEnabled] was set, which only
  /// placeElement() does while the strategy initializes.
  bool focusedBeforeEnabled = false;

  @override
  void moveFocusToActiveDomElement() {
    focusedBeforeEnabled |= !isEnabled;
    super.moveFocusToActiveDomElement();
  }
}

class GlobalStrategyDisablingInPlaceForm extends GloballyPositionedTextEditingStrategy
    with _DisableInsidePlaceFormMixin {
  GlobalStrategyDisablingInPlaceForm(super.owner);
}

class SafariDesktopStrategyDisablingInPlaceForm extends SafariDesktopTextEditingStrategy
    with _DisableInsidePlaceFormMixin {
  SafariDesktopStrategyDisablingInPlaceForm(super.owner);
}

class GlobalTextEditingStrategySpy extends GloballyPositionedTextEditingStrategy {
  GlobalTextEditingStrategySpy(super.owner);

  int placeElementCount = 0;

  @override
  void placeElement() {
    placeElementCount++;
    super.placeElement();
  }
}

/// Spy class for testing IOSTextEditingStrategy iframe scrollIntoView behavior.
class IOSTextEditingStrategySpy extends IOSTextEditingStrategy {
  IOSTextEditingStrategySpy(super.owner);

  /// Set this to simulate iframe context for testing.
  /// Uses the shared debugSetIframeEmbeddingForTests() from dom.dart.
  set debugIsInIframeOverride(bool? value) {
    debugSetIframeEmbeddingForTests(value);
  }

  /// Count of how many times scrollIntoView was called.
  int scrollIntoViewCallCount = 0;

  @override
  void scrollIntoViewIfEmbedded() {
    if (isEmbeddedInIframe() || configuration.multiViewEnabled) {
      activeDomElement.scrollIntoView(<String, dynamic>{'block': 'center', 'inline': 'nearest'});
      scrollIntoViewCallCount++;
    }
  }
}
